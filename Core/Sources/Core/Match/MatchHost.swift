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
    /// The host's own repeat of §8 condition 1 says the ray passes too far from the target,
    /// or the host has no pose of it.
    case rayMissesTarget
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
    /// A pose more than `NetConfig.poseMaxRadiusM` from the shared frame's origin: that phone
    /// is not aligned with the room (§10.4 pose sanity check). Non-numbers never get this far;
    /// the codec refuses them.
    case poseOutOfRoom
}

/// The host's side of a match (PLAN.md §10.5): the only authority on who plays, health and
/// score. It talks only through a `Transport` and a clock, so the same code runs on a phone and
/// on a laptop. Not thread-safe: call it from the transport's thread or actor.
///
/// The rules of time are in two state machines, `MatchStateMachine` (§10.2) and
/// `LifeStateMachine` (§10.3); this class feeds them and tells everyone what changed.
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
        var life: LifeStateMachine
        /// What everyone saw when. Newest last, never empty; times in host milliseconds.
        var seen: [(sinceMs: Int64, state: LifeState)]
        var lastShotMs: Int64?
        var latestPose: DevicePoseMsg?
        var poses: PoseHistory
        /// Has sent a pose, so it has an accepted alignment (§10.2).
        var isSynced = false
        var wantsCount = false
        var isBot = false
        var lastPoseSec: Double
        var lastHeardSec: Double

        var state: LifeState { life.state }
        /// Team `none` is a spectator.
        var isConnected: Bool { peer != nil && team != .none }

        func state(atMs t: Int64) -> LifeState {
            (seen.last { $0.sinceMs <= t } ?? seen[0]).state
        }
    }

    public let matchId: UInt32
    public let config: NetConfig
    public var phase: MatchPhase { flow.phase }
    public var winner: Team { flow.winner }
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
    /// There is no marker; every phone's own frame is the shared one (§10.7).
    private let freeFrame: Bool
    private let poseConfig: PoseHistoryConfig
    private var flow: MatchStateMachine
    /// Index = player id = colour index (§1B.8).
    private var slots: [Player?]
    private var dedupe: ReliableDedupe
    private var lastRosterSec: Double
    private var lastMatchStateSec: Double
    private var nextPoseBatchSec: Double

    public init(
        matchId: UInt32, transport: any Transport, time: any TimeSource, config: NetConfig = NetConfig(),
        rules: MatchRules = MatchRules(), poseConfig: PoseHistoryConfig = PoseHistoryConfig(), tuningRevision: UInt32 = 0,
        freeFrame: Bool = false
    ) {
        self.matchId = matchId
        self.time = time
        self.config = config
        self.tuningRevision = tuningRevision
        self.freeFrame = freeFrame
        slots = Array(repeating: nil, count: min(max(config.maxPlayers, 1), RosterMsg.maxPlayers))
        dedupe = ReliableDedupe(depth: config.dedupeDepth)
        self.poseConfig = poseConfig
        flow = MatchStateMachine(rules: rules, atMs: Self.milliseconds(time.nowSec))
        lastRosterSec = time.nowSec
        lastMatchStateSec = time.nowSec
        nextPoseBatchSec = time.nowSec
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
                kills: UInt8(clamping: p.kills), deaths: UInt8(clamping: p.deaths), weapon: p.weapon, name: p.name,
                wantsCount: p.wantsCount, isSynced: p.isSynced, isBot: p.isBot)
        })
    }

    public var matchState: MatchStateMsg {
        MatchStateMsg(
            phase: phase, matchId: matchId, serverTimeMs: wire(nowMs), phaseStartMs: wire(flow.phaseStartMs),
            phaseDurationMs: UInt32(clamping: flow.phaseDurationMs), scoreRed: UInt16(clamping: scoreRed),
            scoreBlue: UInt16(clamping: scoreBlue), killTarget: UInt8(clamping: flow.killTarget),
            winner: flow.winner, endReason: flow.endReason, useCount: flow.useCount,
            freeFrame: freeFrame)
    }

    public func lifeState(of playerId: UInt8) -> LifeState? { player(playerId)?.state }

    /// The newest pose a player sent, or nil.
    public func latestPose(of playerId: UInt8) -> DevicePoseMsg? { player(playerId)?.latestPose }

    /// The host's owner taps Start, in the lobby or, for another round, on the scoreboard.
    /// Everyone keeps their alignment for another round. False when a team has no player.
    @discardableResult
    public func start() -> Bool {
        guard flow.start(census, atMs: nowMs) else { return false }
        phaseChanged()
        return true
    }

    /// The host's owner taps Continue on the scoreboard.
    public func continueToLobby() {
        guard phase == .end else { return }
        flow.leaveScoreboard(atMs: nowMs)
        phaseChanged()
    }

    /// The host's owner leaves: everyone is told and disconnected.
    public func endMatch() {
        for peer in peers {
            link.send(.joinReject(JoinRejectMsg(reason: .hostLeft)), to: [peer])
            link.disconnect(peer)
        }
        for index in slots.indices { slots[index] = nil }
    }

    /// The lobby's vote for the 3-2-1 count (§10.2).
    public func setVote(wantsCount: Bool, for playerId: UInt8) {
        guard let p = player(playerId), p.wantsCount != wantsCount else { return }
        slots[Int(playerId)]?.wantsCount = wantsCount
        broadcastRoster()
    }

    /// For the players' screens: this one is not a person.
    public func setBot(_ playerId: UInt8) {
        guard player(playerId) != nil else { return }
        slots[Int(playerId)]?.isBot = true
        broadcastRoster()
    }

    /// Any phase at once; for tests and debugging.
    func setPhase(_ phase: MatchPhase) {
        flow.force(phase, atMs: nowMs)
        broadcastMatchState()
    }

    /// Any life state at once; for tests and debugging.
    func setLifeState(_ state: LifeState, for playerId: UInt8) {
        let now = nowMs
        if changeLife(playerId, { $0.force(state, atMs: now) }) { broadcastRoster() }
    }

    /// Call at least every 100 ms; every 50 ms or faster keeps the pose stream at 20 Hz.
    public func tick() {
        let now = time.nowSec
        let ms = nowMs
        var rosterChanged = false
        for index in slots.indices {
            guard let p = slots[index] else { continue }
            if let since = p.disconnectedAtSec, now - since > config.slotKeepSec {
                slots[index] = nil
                rosterChanged = true
            } else if let peer = p.peer, isSilent(p, now) {
                link.disconnect(peer)
                peerClosed(peer)
            }
            if changeLife(UInt8(index), { $0.update(atMs: ms) }) { rosterChanged = true }
        }
        if flow.update(census, atMs: ms) { phaseChanged() }
        sendPoses(now)
        if rosterChanged || (phase == .live && now - lastRosterSec >= config.rosterResendSec) { broadcastRoster() }
        if now - lastMatchStateSec >= config.matchStateResendSec { broadcastMatchState() }
    }

    /// §10.4 "client silent". A phase that has just begun gives everyone the full time.
    private func isSilent(_ p: Player, _ now: Double) -> Bool {
        let phaseStartSec = Double(flow.phaseStartMs) / 1000
        switch phase {
        case .countdown, .standoff, .live:
            // Someone who has come back and is still scanning has no pose to send yet.
            guard p.isSynced else { return now - max(p.lastHeardSec, phaseStartSec) > config.lobbySilentSec }
            return p.team != .none && now - max(p.lastPoseSec, phaseStartSec) > config.poseSilentSec
        case .menu, .lobby, .sync, .end:
            return now - max(p.lastHeardSec, phaseStartSec) > config.lobbySilentSec
        }
    }

    private var census: MatchCensus {
        var census = MatchCensus()
        for case let p? in slots where p.isConnected {
            let path = p.team == .red ? \MatchCensus.red : \MatchCensus.blue
            census[keyPath: path].connected += 1
            if p.isSynced { census[keyPath: path].synced += 1 }
            if p.wantsCount { census.countVotes += 1 }
        }
        census.red.score = scoreRed
        census.blue.score = scoreBlue
        return census
    }

    /// What a new phase means for the players, then everyone is told.
    private func phaseChanged() {
        switch phase {
        case .countdown, .standoff:
            scoreRed = 0
            scoreBlue = 0
            let now = nowMs
            for index in slots.indices {
                // Whoever has no alignment after the 60 s only watches.
                if slots[index]?.isSynced == false { slots[index]?.team = .none }
                slots[index]?.kills = 0
                slots[index]?.deaths = 0
                slots[index]?.health.restore()
                slots[index]?.lastShotMs = nil
                changeLife(UInt8(index), { $0.newRound(atMs: now) })
            }
        case .lobby:
            // The phones turn their cameras off, and with them their frames.
            for index in slots.indices { forgetPoses(UInt8(index)) }
            seatSpectators()
        case .sync:
            seatSpectators()
        case .menu, .live, .end:
            break
        }
        broadcastRoster()
        broadcastMatchState()
    }

    private func seatSpectators() {
        for index in slots.indices where slots[index]?.team == Team.none { slots[index]?.team = smallerTeam() }
    }

    /// Everybody's newest pose to everybody, 20 times a second (§10.1). In SYNC too: player 0's
    /// is where the marker is (§10.7).
    private func sendPoses(_ now: Double) {
        guard now >= nextPoseBatchSec else { return }
        nextPoseBatchSec = max(nextPoseBatchSec + config.poseIntervalSec, now)
        switch phase {
        case .menu, .lobby: return
        case .sync, .countdown, .standoff, .live, .end: break
        }
        let poses = slots.compactMap { $0?.isConnected == true ? $0?.latestPose : nil }
        if !poses.isEmpty { link.send(.poseBatch(PoseBatchMsg(poses: poses)), to: peers) }
    }

    // MARK: Receiving

    private func receive(_ message: NetMessage, from peer: PeerId) {
        if case .hello(let hello) = message {
            if slot(of: peer) != nil { count(.unexpected) } else { join(hello, peer: peer) }
            return
        }
        guard let id = slot(of: peer) else { return count(.notJoined) }
        slots[Int(id)]?.lastHeardSec = time.nowSec
        switch message {
        case .shot(let shot):
            // Before the dedupe, so nobody can use up another player's shot ids.
            guard shot.shooterId == id else { return count(.wrongSender) }
            let verdict = judge(shot)
            if case .rejected(let reason) = verdict { shotRejects[reason, default: 0] += 1 }
            onShot?(shot, verdict)
        case .devicePose(let pose):
            guard pose.playerId == id else { return count(.wrongSender) }
            // Sent before its phone heard that the round is over.
            guard phase != .lobby else { return }
            // §10.4: a phone whose pose lies outside the room is not aligned. Its poses are
            // not kept, so it is not synced, not hittable, and after `poseSilentSec` in a
            // round it is dropped and comes back through a reconnect and a new scan.
            guard pose.position.length <= config.poseMaxRadiusM else {
                return count(.poseOutOfRoom)
            }
            let isNews = slots[Int(id)]?.isSynced == false
            slots[Int(id)]?.latestPose = pose
            slots[Int(id)]?.poses.add(pose)
            slots[Int(id)]?.isSynced = true
            slots[Int(id)]?.lastPoseSec = time.nowSec
            let now = nowMs
            if changeLife(id, { $0.tracking(pose.tracking, atMs: now) }) || isNews { broadcastRoster() }
            if slots[Int(id)]?.weapon != pose.weapon {
                slots[Int(id)]?.weapon = pose.weapon
                broadcastRoster()
            }
        case .lobbyVote(let vote):
            guard vote.playerId == id else { return count(.wrongSender) }
            setVote(wantsCount: vote.wantsCount, for: id)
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
            reconnect(id, peer: peer, name: rosterName(hello.name, slot: id))
        } else {
            guard phase == .lobby else { return reject(peer, .matchInProgress) }
            guard let index = slots.firstIndex(where: { $0 == nil }) else { return reject(peer, .full) }
            id = UInt8(index)
            dedupe.reset(shooterId: id)
            slots[index] = Player(
                guid: hello.playerGuid, name: rosterName(hello.name, slot: id), team: smallerTeam(), peer: peer,
                health: Health(maxHp: config.maxHp),
                life: LifeStateMachine(timings: .init(config: config), atMs: nowMs), seen: [(nowMs, .alive)],
                poses: PoseHistory(config: poseConfig), lastPoseSec: time.nowSec, lastHeardSec: time.nowSec)
        }
        guard let joined = player(id) else { return }
        link.send(.welcome(WelcomeMsg(
            playerId: id, team: joined.team, colorIndex: id, phase: phase,
            serverTimeMs: wire(nowMs), tuningRevision: tuningRevision)), to: [peer])
        broadcastRoster()
        link.send(.matchState(matchState), to: [peer])
    }

    private func rosterName(_ name: String, slot: UInt8) -> String {
        PlayerName.forRoster(
            name, slot: slot, others: slots.indices.compactMap { $0 == Int(slot) ? nil : slots[$0]?.name })
    }

    /// The slot, team and score are kept. The old connection may still look open, e.g. when
    /// the app was force-quit; the new one replaces it.
    private func reconnect(_ id: UInt8, peer: PeerId, name: String) {
        if let old = slots[Int(id)]?.peer { link.disconnect(old) }
        // It may be a relaunched app, which has to scan again; one that is still aligned says
        // so with its next pose.
        forgetPoses(id)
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
        let now = nowMs
        slots[Int(id)]?.lastPoseSec = time.nowSec
        slots[Int(id)]?.lastHeardSec = time.nowSec
        changeLife(id, { $0.reconnect(inRound: playing, atMs: now) })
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
        forgetPoses(id)
        let now = nowMs
        if changeLife(id, { $0.disconnect(atMs: now) }) { broadcastRoster() }
    }

    private func forgetPoses(_ id: UInt8) {
        slots[Int(id)]?.isSynced = false
        slots[Int(id)]?.latestPose = nil
        slots[Int(id)]?.poses.reset()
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
        guard shooter.team != .none, shooterState == .alive || shooterState == .protected else { return .rejected(.shooterNotAlive) }
        // Either order: UDP can deliver two shots swapped.
        if let last = shooter.lastShotMs, abs(firedMs - last) < Int64(config.minRefireMs) {
            return .rejected(.tooFast)
        }

        if shot.claimedTargetId != noPlayer {
            guard let target = player(shot.claimedTargetId) else { return .rejected(.unknownTarget) }
            guard target.team != shooter.team, target.team != .none, shot.claimedTargetId != shot.shooterId else { return .rejected(.friendlyFire) }
            // Alive when shot at, and not killed since by someone else: nobody dies twice.
            guard target.state(atMs: firedMs) == .alive, !target.health.isDead else { return .rejected(.targetNotAlive) }
            guard rayReaches(target, shot) else { return .rejected(.rayMissesTarget) }
        }

        // Accepted. The hit goes out before every other consequence.
        slots[Int(shot.shooterId)]?.lastShotMs = firedMs
        let opensRound = phase == .standoff
        if opensRound { flow.firstShot(atMs: firedMs) }
        let verdict: ShotVerdict = shot.claimedTargetId == noPlayer ? .miss : .hit(applyHit(shot))
        link.send(.shotFx(ShotFxMsg(
            shotId: shot.shotId, shooterId: shot.shooterId, weapon: shot.weapon, serverTimeMs: shot.serverTimeMs,
            origin: shot.origin, end: shot.origin + shot.direction * shot.rangeM)),
            to: peers.filter { $0 != shooter.peer })
        if changeLife(shot.shooterId, { $0.fired(atMs: now) }) { broadcastRoster() }
        if opensRound { broadcastMatchState() }
        // The last kill ends the round at once.
        if flow.update(census, atMs: now) { phaseChanged() }
        return verdict
    }

    /// §8 condition 1 again, from the host's own poses. It allows for alignment error: a
    /// sphere of 1.25 m, and a range as much wider as that sphere is.
    private func rayReaches(_ target: Player, _ shot: ShotMsg) -> Bool {
        guard let pose = target.poses.pose(atMs: shot.serverTimeMs) else { return false }
        let slack = max(0, config.hostCheckRadiusM - config.hitSphereRadiusM)
        return HitMath.raySphere(
            Ray(origin: shot.origin, direction: shot.direction), centre: config.headCentre(pose),
            radius: config.hostCheckRadiusM, minT: max(0, config.shotLimits.minRangeM - slack),
            maxT: config.shotLimits.maxRangeM + slack) != nil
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
            let now = nowMs
            changeLife(target, killer: shot.shooterId, { $0.kill(atMs: now) })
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

    /// Changes a player's life state, restores the health of someone who has just respawned,
    /// and tells everyone. False when nobody sees a difference.
    @discardableResult
    private func changeLife(_ id: UInt8, killer: UInt8 = noPlayer, _ change: (inout LifeStateMachine) -> Void) -> Bool {
        guard var p = player(id) else { return false }
        let before = p.life
        change(&p.life)
        guard p.life != before else { return false }
        let respawned = p.life.life == .protected || p.life.life == .alive
        if respawned, before.life == .deadKillcam || before.life == .respawning { p.health.restore() }
        let isNews = p.state != before.state
        if isNews {
            let now = nowMs
            p.seen.append((now, p.state))
            // Keep the state that held at the start of the history window, drop older ones.
            while p.seen.count > 1, p.seen[1].sinceMs <= now - Int64(config.lifeHistoryMs) { p.seen.removeFirst() }
        }
        slots[Int(id)] = p
        guard isNews else { return false }
        link.send(.lifeState(LifeStateMsg(
            playerId: id, state: p.state, hp: UInt8(clamping: p.health.hp), killerId: killer,
            serverTimeMs: wire(p.life.stateSinceMs), durationMs: UInt32(clamping: p.life.stateDurationMs))), to: peers)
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
