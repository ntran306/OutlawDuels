import Foundation

/// Why the host refused a shot (§1B.9, §8).
public enum ShotReject: String, Sendable, CaseIterable {
    /// The second copy of a shot sent over UDP and TCP. Expected once per shot.
    case duplicate
    /// Not LIVE, and not STANDOFF, whose first accepted shot opens the round (§10.2).
    case notLive
    case tooOld
    case fromTheFuture
    case shooterNotAlive
    /// Under 150 ms after the shooter's previous accepted shot.
    case tooFast
    case unknownTarget
    /// The shooter's own team, or the shooter.
    case friendlyFire
    case targetNotAlive
}

public enum ShotVerdict: Sendable, Equatable {
    case hit(HitMsg)
    /// Accepted; the shooter claimed no target.
    case miss
    case rejected(ShotReject)
}

/// Why the host ignored a decoded message.
public enum HostDrop: String, Sendable, CaseIterable {
    /// Something other than a hello from a connection without a slot.
    case notJoined
    /// The player id in the message is not the connection's slot (§1B.9).
    case wrongSender
    /// A type only a host sends, or a second hello on one connection.
    case unexpected
}

/// The host's side of a match (PLAN.md §10.5): the only authority on who plays, health and
/// score. It talks only through a `Transport` and a clock, so the same code runs on a phone and
/// on a laptop. Not thread-safe: call it from the transport's thread or actor.
///
/// Built here: the handshake, the roster, clock pongs and shot validity with damage. Phase and
/// life state **timers** are not: `setPhase` and `setLifeState` are where the state machines of
/// §10.2 and §10.3 will plug in.
public final class MatchHost {
    private struct Player {
        var guid: UUID
        var name: String
        var team: Team
        var weapon = WeaponKind.fingerGun
        /// nil while disconnected.
        var peer: PeerId?
        var disconnectedAtSec: Double?
        var health: Health
        var kills = 0
        var deaths = 0
        /// Newest last, never empty; times in host milliseconds.
        var life: [(sinceMs: Int64, state: LifeState)]
        var lastShotMs: Int64?
        var latestPose: DevicePoseMsg?

        var state: LifeState { life[life.count - 1].state }

        func state(atMs t: Int64) -> LifeState {
            (life.last { $0.sinceMs <= t } ?? life[0]).state
        }
    }

    public let matchId: UInt32
    public let config: NetConfig
    public private(set) var phase = MatchPhase.lobby
    public private(set) var scoreRed = 0
    public private(set) var scoreBlue = 0

    // Counters for the debug overlay (§1B.9). `link.drops` has those of undecodable frames.
    public private(set) var drops: [HostDrop: Int] = [:]
    public private(set) var joinRejects: [JoinRejectReason: Int] = [:]
    public private(set) var shotRejects: [ShotReject: Int] = [:]
    public let link: MessageLink
    /// Every shot from a joined player, after it was judged and applied.
    public var onShot: ((ShotMsg, ShotVerdict) -> Void)?

    private let time: any TimeSource
    private let tuningRevision: UInt32
    /// Index = player id = colour index (§1B.8).
    private var slots: [Player?]
    private var dedupe: ReliableDedupe
    private var phaseStartMs: Int64
    private var phaseDurationMs: Int64 = 0
    private var useCount = false
    private var killTarget: UInt8 = 0
    private var winner = Team.none
    private var endReason = MatchEndReason.none
    private var lastRosterSec: Double
    private var lastMatchStateSec: Double

    public init(matchId: UInt32, transport: any Transport, time: any TimeSource, config: NetConfig = NetConfig(), tuningRevision: UInt32 = 0) {
        self.matchId = matchId
        self.time = time
        self.config = config
        self.tuningRevision = tuningRevision
        slots = Array(repeating: nil, count: min(max(config.maxPlayers, 1), RosterMsg.maxPlayers))
        dedupe = ReliableDedupe(depth: config.dedupeDepth)
        phaseStartMs = Self.milliseconds(time.nowSec)
        lastRosterSec = time.nowSec
        lastMatchStateSec = time.nowSec
        link = MessageLink(transport: transport)
        link.onMessage = { [weak self] peer, message in self?.receive(message, from: peer) }
        link.onUnreadableHello = { [weak self] peer, version in
            // Another version may lay the hello out differently; it must still be told why.
            guard let self, version != PROTOCOL_VERSION, self.slot(of: peer) == nil else { return }
            self.reject(peer, .versionMismatch)
        }
        link.onPeerClosed = { [weak self] peer in self?.peerClosed(peer) }
    }

    // MARK: State for the owner

    public var roster: RosterMsg {
        RosterMsg(players: slots.indices.compactMap { index in
            guard let p = slots[index] else { return nil }
            let id = UInt8(index)
            return RosterEntry(
                playerId: id, team: p.team, colorIndex: id, lifeState: p.state, hp: UInt8(clamping: p.health.hp),
                kills: UInt8(clamping: p.kills), deaths: UInt8(clamping: p.deaths), weapon: p.weapon, name: p.name)
        })
    }

    public var matchState: MatchStateMsg {
        MatchStateMsg(
            phase: phase, matchId: matchId, serverTimeMs: wire(nowMs), phaseStartMs: wire(phaseStartMs),
            phaseDurationMs: UInt32(clamping: phaseDurationMs), scoreRed: UInt16(clamping: scoreRed),
            scoreBlue: UInt16(clamping: scoreBlue), killTarget: killTarget, winner: winner,
            endReason: endReason, useCount: useCount)
    }

    /// The newest pose a player sent, or nil.
    public func latestPose(of playerId: UInt8) -> DevicePoseMsg? { player(playerId)?.latestPose }

    /// Starts a phase and tells everyone. `durationSec` 0 = no timer.
    public func setPhase(_ phase: MatchPhase, durationSec: Double = 0) {
        beginPhase(phase, startMs: nowMs, durationSec: durationSec)
        broadcastMatchState()
    }

    /// The vote's result and the kills needed, sent with every `MatchStateMsg` (§10.2).
    public func setRules(useCount: Bool, killTarget: UInt8) {
        self.useCount = useCount
        self.killTarget = killTarget
    }

    /// The match result, for the END phase.
    public func end(winner: Team, reason: MatchEndReason) {
        self.winner = winner
        endReason = reason
        setPhase(.end)
    }

    /// Moves a player to a life state now and tells everyone. PROTECTED restores full
    /// health (§10.3). Does nothing for an empty slot or an unchanged state.
    public func setLifeState(_ state: LifeState, for playerId: UInt8, durationSec: Double = 0) {
        guard changeLife(playerId, to: state, durationSec: durationSec) else { return }
        broadcastRoster()
    }

    /// Call at least every 100 ms: frees slots of players gone for 30 s and repeats the
    /// roster and match state every second (§1B.9, §10.1).
    public func tick() {
        let now = time.nowSec
        var freed = false
        for index in slots.indices {
            if let since = slots[index]?.disconnectedAtSec, now - since > config.slotKeepSec {
                slots[index] = nil
                freed = true
            }
        }
        if freed || (phase == .live && now - lastRosterSec >= config.rosterResendSec) { broadcastRoster() }
        if now - lastMatchStateSec >= config.matchStateResendSec { broadcastMatchState() }
    }

    // MARK: Receiving

    private func receive(_ message: NetMessage, from peer: PeerId) {
        if case .hello(let hello) = message {
            if slot(of: peer) != nil { count(.unexpected) } else { join(hello, peer: peer) }
            return
        }
        guard let id = slot(of: peer) else { return count(.notJoined) }
        switch message {
        case .shot(let shot):
            // Before the dedupe, so nobody can use up another player's shot ids.
            guard shot.shooterId == id else { return count(.wrongSender) }
            let verdict = judge(shot)
            if case .rejected(let reason) = verdict { shotRejects[reason, default: 0] += 1 }
            onShot?(shot, verdict)
        case .devicePose(let pose):
            guard pose.playerId == id else { return count(.wrongSender) }
            slots[Int(id)]?.latestPose = pose
            if slots[Int(id)]?.weapon != pose.weapon {
                slots[Int(id)]?.weapon = pose.weapon
                broadcastRoster()
            }
        case .clockPing(let ping):
            guard ping.playerId == id else { return count(.wrongSender) }
            link.send(.clockPong(ClockPongMsg(t0: ping.t0, serverTimeSec: time.nowSec)), to: [peer])
        default:
            count(.unexpected)
        }
    }

    // MARK: Handshake (§1B.9, §10.4)

    private func join(_ hello: HelloMsg, peer: PeerId) {
        guard hello.protocolVersion == PROTOCOL_VERSION else { return reject(peer, .versionMismatch) }
        guard hello.matchId == matchId else { return reject(peer, .wrongMatch) }

        let id: UInt8
        if let index = slots.firstIndex(where: { $0?.guid == hello.playerGuid }) {
            id = UInt8(index)
            reconnect(id, peer: peer, name: hello.name)
        } else {
            guard phase == .lobby else { return reject(peer, .matchInProgress) }
            guard let index = slots.firstIndex(where: { $0 == nil }) else { return reject(peer, .full) }
            id = UInt8(index)
            dedupe.reset(shooterId: id)
            slots[index] = Player(
                guid: hello.playerGuid, name: hello.name, team: smallerTeam(), peer: peer,
                health: Health(maxHp: config.maxHp), life: [(nowMs, .alive)])
        }
        guard let joined = player(id) else { return }
        link.send(.welcome(WelcomeMsg(
            playerId: id, team: joined.team, colorIndex: id, phase: phase,
            serverTimeMs: wire(nowMs), tuningRevision: tuningRevision)), to: [peer])
        broadcastRoster()
        link.send(.matchState(matchState), to: [peer])
    }

    /// The slot, team and score are kept. The old connection may still look open, e.g. when
    /// the app was force-quit; the new one replaces it.
    private func reconnect(_ id: UInt8, peer: PeerId, name: String) {
        if let old = slots[Int(id)]?.peer { link.disconnect(old) }
        slots[Int(id)]?.peer = peer
        slots[Int(id)]?.disconnectedAtSec = nil
        slots[Int(id)]?.name = name
        // A relaunched app counts its shots from 0 again.
        dedupe.reset(shooterId: id)
        // §10.4 says RESPAWNING, which makes no sense before the match has begun.
        let playing = switch phase {
        case .countdown, .standoff, .live, .end: true
        case .menu, .lobby, .sync: false
        }
        changeLife(id, to: playing ? .respawning : .alive, durationSec: 0)
    }

    private func reject(_ peer: PeerId, _ reason: JoinRejectReason) {
        joinRejects[reason, default: 0] += 1
        link.send(.joinReject(JoinRejectMsg(reason: reason)), to: [peer])
        link.disconnect(peer)
    }

    private func peerClosed(_ peer: PeerId) {
        guard let id = slot(of: peer) else { return }
        slots[Int(id)]?.peer = nil
        slots[Int(id)]?.disconnectedAtSec = time.nowSec
        setLifeState(.disconnected, for: id)
    }

    /// Fewer players wins; red on a tie.
    private func smallerTeam() -> Team {
        let red = slots.count { $0?.team == .red }
        let blue = slots.count { $0?.team == .blue }
        return blue < red ? .blue : .red
    }

    // MARK: Shots (§1B.9, §8)

    private func judge(_ shot: ShotMsg) -> ShotVerdict {
        let now = nowMs
        guard dedupe.isFirst(shooterId: shot.shooterId, shotId: shot.shotId) else { return .rejected(.duplicate) }
        guard phase == .live || phase == .standoff else { return .rejected(.notLive) }

        let age = ServerTime.difference(wire(now), shot.serverTimeMs)
        guard age <= config.shotMaxAgeMs else { return .rejected(.tooOld) }
        guard age >= config.shotMinAgeMs else { return .rejected(.fromTheFuture) }
        let firedMs = now - Int64(age)

        // PROTECTED counts too: firing is what ends the protection (§10.3).
        guard let shooter = player(shot.shooterId) else { return .rejected(.shooterNotAlive) }
        let shooterState = shooter.state(atMs: firedMs)
        guard shooterState == .alive || shooterState == .protected else { return .rejected(.shooterNotAlive) }
        // Either order: UDP can deliver two shots swapped.
        if let last = shooter.lastShotMs, abs(firedMs - last) < Int64(config.minRefireMs) {
            return .rejected(.tooFast)
        }

        if shot.claimedTargetId != noPlayer {
            guard let target = player(shot.claimedTargetId) else { return .rejected(.unknownTarget) }
            guard target.team != shooter.team, shot.claimedTargetId != shot.shooterId else { return .rejected(.friendlyFire) }
            // Alive when shot at, and not killed since by someone else: nobody dies twice.
            guard target.state(atMs: firedMs) == .alive, !target.health.isDead else { return .rejected(.targetNotAlive) }
        }

        // Accepted. The hit goes out before every other consequence.
        slots[Int(shot.shooterId)]?.lastShotMs = firedMs
        let opensRound = phase == .standoff
        if opensRound { beginPhase(.live, startMs: firedMs, durationSec: 0) }
        let verdict: ShotVerdict = shot.claimedTargetId == noPlayer ? .miss : .hit(applyHit(shot))
        if player(shot.shooterId)?.state == .protected { setLifeState(.alive, for: shot.shooterId) }
        if opensRound { broadcastMatchState() }
        return verdict
    }

    private func applyHit(_ shot: ShotMsg) -> HitMsg {
        let target = shot.claimedTargetId
        let base = config.baseDamage(weapon: shot.weapon, power: shot.power)
        let dealt = slots[Int(target)]?.health.takeHit(base: base, resistFloor: config.resistFloor) ?? 0
        let hp = player(target)?.health.hp ?? 0
        let hit = HitMsg(
            shotId: shot.shotId, shooterId: shot.shooterId, targetId: target, damage: UInt8(clamping: dealt),
            targetHpAfter: UInt8(clamping: hp), killed: hp == 0, serverTimeMs: shot.serverTimeMs,
            hitPoint: shot.origin + shot.direction * shot.rangeM)
        // First of all, so the victim feels it as early as possible (docs/FEEL.md §2.2 #7).
        link.send(.hit(hit), to: peers)

        if hit.killed {
            slots[Int(shot.shooterId)]?.kills += 1
            slots[Int(target)]?.deaths += 1
            switch player(shot.shooterId)?.team {
            case .red: scoreRed += 1
            case .blue: scoreBlue += 1
            default: break
            }
            // The death counts from now, not from the shot's own time, so a shot the victim
            // fired before hearing of it still counts and two players can kill each other.
            if player(target)?.state != .disconnected {
                changeLife(target, to: .deadKillcam, durationSec: config.killcamSec, killer: shot.shooterId)
            }
            broadcastMatchState()
        }
        broadcastRoster()
        return hit
    }

    // MARK: Helpers

    private static func milliseconds(_ seconds: Double) -> Int64 { Int64((seconds * 1000).rounded()) }
    private var nowMs: Int64 { Self.milliseconds(time.nowSec) }
    private func wire(_ ms: Int64) -> UInt32 { UInt32(truncatingIfNeeded: ms) }

    private func count(_ drop: HostDrop) { drops[drop, default: 0] += 1 }

    private func player(_ id: UInt8) -> Player? {
        slots.indices.contains(Int(id)) ? slots[Int(id)] : nil
    }

    private func slot(of peer: PeerId) -> UInt8? {
        slots.firstIndex { $0?.peer == peer }.map { UInt8($0) }
    }

    /// Connections that hold a slot. A phone still in its handshake gets nothing.
    private var peers: [PeerId] { slots.compactMap { $0?.peer } }

    private func beginPhase(_ phase: MatchPhase, startMs: Int64, durationSec: Double) {
        self.phase = phase
        phaseStartMs = startMs
        phaseDurationMs = Self.milliseconds(durationSec)
    }

    /// False when nothing changed.
    @discardableResult
    private func changeLife(_ id: UInt8, to state: LifeState, durationSec: Double, killer: UInt8 = noPlayer) -> Bool {
        guard var p = player(id), p.state != state else { return false }
        let now = nowMs
        p.life.append((now, state))
        // Keep the state that held at the start of the history window, drop older ones.
        while p.life.count > 1, p.life[1].sinceMs <= now - Int64(config.lifeHistoryMs) { p.life.removeFirst() }
        if state == .protected { p.health.restore() }
        slots[Int(id)] = p
        link.send(.lifeState(LifeStateMsg(
            playerId: id, state: state, hp: UInt8(clamping: p.health.hp), killerId: killer,
            serverTimeMs: wire(now), durationMs: UInt32(clamping: Self.milliseconds(durationSec)))), to: peers)
        return true
    }

    private func broadcastRoster() {
        lastRosterSec = time.nowSec
        link.send(.roster(roster), to: peers)
    }

    private func broadcastMatchState() {
        lastMatchStateSec = time.nowSec
        link.send(.matchState(matchState), to: peers)
    }
}
