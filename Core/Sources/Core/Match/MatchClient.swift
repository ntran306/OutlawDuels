import Foundation

/// What a phone hears about its match, as it happens. State is read from the client itself.
public enum ClientEvent: Sendable, Equatable {
    case joined(WelcomeMsg)
    case rejected(JoinRejectReason)
    /// The match is over for this phone: every attempt to reach the host again failed (§10.4).
    case closed
    /// No welcome within 20 s of `join` (§1B.9 "Cannot reach host").
    case unreachable
    /// Attempt 1, 2...; `joined` follows when one works.
    case reconnecting(Int)
    /// The first copy of each hit, on anyone.
    case hit(HitMsg)
    /// Someone else fired.
    case shotFx(ShotFxMsg)
    case life(LifeStateMsg)
    /// The phase changed.
    case phase(MatchStateMsg)
}

/// How the connection to the host is, for the lobby (§10.8).
public enum LinkHealth: Sendable, Equatable {
    /// `isSlow`: for longer than it should take.
    case connecting(isSlow: Bool)
    /// In, and measuring the host's clock.
    case checking
    case ready(pingMs: Int)
    case lost
}

/// A player's side of a match (PLAN.md §10.6): every phone and every bot runs one. It knows
/// only a `Transport` and a clock, like `MatchHost`. Not thread-safe: use it from one actor.
public final class MatchClient {
    public let link: MessageLink
    public let config: NetConfig
    public var onEvent: ((ClientEvent) -> Void)?

    public private(set) var playerId: UInt8?
    public private(set) var matchState: MatchStateMsg?
    public private(set) var players: [RosterEntry] = []
    public private(set) var isClosed = false
    public private(set) var lastHeardSec: Double?
    /// When this player is back in the fight, on this device's clock; nil while it is not down.
    public private(set) var respawnAtSec: Double?

    /// The table of PLAN.md §10.7.
    private enum Connection: Equatable {
        case idle
        case joining(sinceSec: Double, redialSec: Double)
        case joined
        case reconnecting(attempt: Int, nextSec: Double)
        case closed
    }
    private var connection = Connection.idle
    public var isReconnecting: Bool { if case .reconnecting = connection { true } else { false } }

    private struct Hold {
        var untilSec: Double
        var hp: UInt8
        var killed: Bool
    }

    private let time: any TimeSource
    private let hello: HelloMsg
    private let sharesHostClock: Bool
    private let poseConfig: PoseHistoryConfig
    private var clock: ServerClock
    private var dedupe: ReliableDedupe
    private var histories: [UInt8: PoseHistory] = [:]
    private var holds: [UInt8: Hold] = [:]
    private var aiming: Set<UInt8> = []
    private var pose: (pose: Pose, tracking: TrackingQuality, isAiming: Bool, epoch: UInt8)?
    private var nextPoseSec = -Double.infinity
    private var nextShotId: UInt16 = 0
    /// Since when datagrams have had no answer; nil once one has, or TCP is used instead.
    private var datagramTrialSec: Double?

    /// `sharesHostClock`: this player runs on the host's own device, so its clock offset is 0 (§5).
    public init(
        transport: any Transport, time: any TimeSource, matchId: UInt32, playerGuid: UUID, name: String,
        appBuild: UInt32 = 0, sharesHostClock: Bool = false, tuning: Tuning = Tuning()
    ) {
        self.time = time
        self.sharesHostClock = sharesHostClock
        config = NetConfig(tuning: tuning)
        poseConfig = PoseHistoryConfig(tuning: tuning)
        clock = ServerClock(config: config)
        dedupe = ReliableDedupe(depth: config.dedupeDepth)
        hello = HelloMsg(matchId: matchId, playerGuid: playerGuid, appBuild: appBuild, name: name)
        link = MessageLink(transport: transport)
        link.onMessage = { [weak self] _, message in self?.receive(message) }
        link.onPeerClosed = { [weak self] _ in self?.hostClosed() }
    }

    public func join() {
        connection = .joining(sinceSec: time.nowSec, redialSec: time.nowSec + config.joinAttemptSec)
        link.send(.hello(hello), to: [hostPeer])
    }

    /// Leaves for good.
    public func leave() {
        connection = .closed
        isClosed = true
        link.disconnect(hostPeer)
    }

    // MARK: Connection (§10.7)

    private func hostClosed() {
        let now = time.nowSec
        guard link.transport is any DialingTransport else { return close(.closed) }
        switch connection {
        case .joining(let since, _): connection = .joining(sinceSec: since, redialSec: now + config.joinRedialSec)
        case .joined: reconnect(attempt: 1, now)
        case .idle, .reconnecting, .closed: break
        }
    }

    private func close(_ event: ClientEvent) {
        guard connection != .closed else { return }
        connection = .closed
        isClosed = true
        onEvent?(event)
    }

    private func reconnect(attempt: Int, _ now: Double) {
        guard attempt <= config.reconnectAttempts else {
            link.disconnect(hostPeer)
            return close(.closed)
        }
        connection = .reconnecting(attempt: attempt, nextSec: now + config.reconnectIntervalSec)
        // The device may have slept, and so may the host's have.
        clock.reset()
        histories.removeAll()
        dial()
        onEvent?(.reconnecting(attempt))
    }

    private func dial() {
        link.redial()
        link.send(.hello(hello), to: [hostPeer])
    }

    private func updateConnection(_ now: Double) {
        guard link.transport is any DialingTransport else { return }
        switch connection {
        case .joining(let since, let redial):
            if now - since >= config.joinTimeoutSec {
                link.disconnect(hostPeer)
                close(.unreachable)
            } else if now >= redial {
                connection = .joining(sinceSec: since, redialSec: now + config.joinAttemptSec)
                dial()
            }
        case .joined:
            if let heard = lastHeardSec, now - heard > config.hostSilentSec { reconnect(attempt: 1, now) }
        case .reconnecting(let attempt, let next):
            if now >= next { reconnect(attempt: attempt + 1, now) }
        case .idle, .closed: break
        }
    }

    /// Some networks drop datagrams, and iOS stops the host's until its player has allowed the
    /// local network. TCP reaches it all the same, a little later per message.
    private func updateDatagramTrial(_ now: Double) {
        guard !sharesHostClock, let since = datagramTrialSec else { return }
        if clock.roundTripSec != nil {
            datagramTrialSec = nil
        } else if now - since >= config.datagramTrialSec {
            datagramTrialSec = nil
            link.useStreamOnly(for: hostPeer)
            clock.reset()
        }
    }

    // MARK: State

    public var health: LinkHealth {
        switch connection {
        case .idle: return .connecting(isSlow: false)
        case .joining(let since, _): return .connecting(isSlow: time.nowSec - since >= config.joinSlowSec)
        case .reconnecting, .closed: return .lost
        case .joined:
            if sharesHostClock { return .ready(pingMs: 0) }
            guard clock.isSynced, let trip = clock.roundTripSec else { return .checking }
            return .ready(pingMs: Int((trip * 1000).rounded()))
        }
    }

    public var phase: MatchPhase { matchState?.phase ?? .lobby }
    public var me: RosterEntry? { playerId.flatMap(player) }
    public func player(_ id: UInt8) -> RosterEntry? { players.first { $0.playerId == id } }

    /// ALIVE or PROTECTED in STANDOFF or LIVE.
    public var mayShoot: Bool {
        guard phase == .live || phase == .standoff, !isClosed, !isReconnecting, let me, me.team != .none else { return false }
        return me.lifeState == .alive || me.lifeState == .protected
    }

    /// Whoever this player can hit now.
    public var livingEnemies: [RosterEntry] {
        guard let me else { return [] }
        return players.filter { $0.team != me.team && $0.team != .none && $0.lifeState == .alive }
    }

    /// Server time of a moment on this device's clock; nil until the clock is synced.
    public func serverTimeMs(_ localSec: Double) -> UInt32? {
        sharesHostClock ? ServerTime.ms(fromSec: localSec) : clock.serverTimeMs(localSec: localSec)
    }

    /// Where another player's phone is (§5.1); nil before its first pose.
    public func pose(of id: UInt8, atSec: Double) -> Pose? {
        guard let ms = serverTimeMs(atSec) else { return nil }
        return histories[id]?.pose(atMs: ms)
    }

    public func headCentre(of id: UInt8, atSec: Double) -> Vec3? {
        pose(of: id, atSec: atSec).map(config.headCentre)
    }

    /// Their gun is up, by their newest pose.
    public func isAiming(_ id: UInt8) -> Bool { aiming.contains(id) }

    /// How fast another player's phone moves, m/s.
    public func speed(of id: UInt8) -> Float? { histories[id]?.speedMs }

    // MARK: Sending

    /// Call every frame.
    public func tick() {
        let now = time.nowSec
        updateConnection(now)
        guard let playerId, !isClosed, !isReconnecting else { return }
        updateDatagramTrial(now)
        if !sharesHostClock, let t0 = clock.poll(nowSec: now) {
            link.send(.clockPing(ClockPingMsg(playerId: playerId, t0: t0)), to: [hostPeer])
        }
        guard now >= nextPoseSec, phase != .menu, phase != .lobby, let pose, let ms = serverTimeMs(now) else { return }
        nextPoseSec = max(nextPoseSec + config.poseIntervalSec, now)
        link.send(.devicePose(DevicePoseMsg(
            playerId: playerId, serverTimeMs: ms, pose: pose.pose, tracking: pose.tracking, weapon: .fingerGun,
            isAiming: pose.isAiming, alignmentEpoch: pose.epoch)), to: [hostPeer])
    }

    /// The lobby's vote for the 3-2-1 count (§10.2).
    public func vote(wantsCount: Bool) {
        guard let playerId else { return }
        link.send(.lobbyVote(LobbyVoteMsg(playerId: playerId, wantsCount: wantsCount)), to: [hostPeer])
    }

    /// This phone's pose in the shared frame, as of now. The first one means "aligned" to the
    /// host. Keep calling it while tracking is lost, with that tracking quality.
    /// `epoch`: +1 on each accepted alignment (§1B.9).
    public func setPose(_ pose: Pose, tracking: TrackingQuality = .normal, isAiming: Bool = false, epoch: UInt8 = 0) {
        self.pose = (pose, tracking, isAiming, epoch)
    }

    /// The shared frame is lost. With `keepLast` the host still hears from this player, at the
    /// last place it was, as untracked; without, it is not aligned at all any more.
    public func losePose(keepLast: Bool) {
        if keepLast { pose?.tracking = .none } else { pose = nil }
        pose?.isAiming = false
    }

    /// One shot along `ray` (shared frame) as of `atSec` on this device's clock: tests every
    /// living enemy's head sphere where it was then (§8 condition 1) and tells the host.
    /// Returns nil, and sends nothing, when this player may not shoot.
    /// `cover`: what the camera says about an enemy (§8.1); nil = nothing is known.
    @discardableResult
    public func shoot(_ ray: Ray, atSec: Double, surface: SurfaceHit? = nil, cover: (UInt8) -> CoverReading? = { _ in nil }) -> ShotResult? {
        guard mayShoot, let playerId, let ms = serverTimeMs(atSec) else { return nil }
        let spheres = livingEnemies.compactMap { enemy in
            headCentre(of: enemy.playerId, atSec: atSec).map {
                TargetSphere(id: enemy.playerId, centre: $0, radius: config.hitSphereRadiusM)
            }
        }
        var readings: [UInt8: CoverReading] = [:]
        for sphere in spheres { readings[sphere.id] = cover(sphere.id) }
        let covered = Set(readings.filter { $0.value.cover != .seen }.keys)
        let result = resolveShot(ray: ray, spheres: spheres, surface: surface, covered: covered, limits: config.shotLimits)
        let target = result.kind == .player ? result.targetId : noPlayer
        let miss = spheres.first { $0.id == target }.map { ($0.centre - result.impact).length } ?? 0
        let share = readings[target == noPlayer ? result.coveredId : target]?.fraction
        link.send(.shot(ShotMsg(
            shotId: nextShotId, shooterId: playerId, weapon: .fingerGun, serverTimeMs: ms,
            origin: ray.origin, direction: ray.direction, power: 1, claimedTargetId: target,
            rangeM: result.rangeM, missDistanceM: miss, maskFraction: share.map { UInt8(min(254, max(0, $0 * 254))) } ?? 255)), to: [hostPeer])
        nextShotId &+= 1
        return result
    }

    // MARK: Receiving

    private func receive(_ message: NetMessage) {
        lastHeardSec = time.nowSec
        switch message {
        case .welcome(let m):
            playerId = m.playerId
            connection = .joined
            datagramTrialSec = time.nowSec
            onEvent?(.joined(m))
        case .joinReject(let m):
            close(.rejected(m.reason))
        case .roster(let m):
            players = m.players.map(held)
            let present = Set(players.map(\.playerId))
            histories = histories.filter { present.contains($0.key) }
        case .matchState(let m):
            let isNew = m.phase != matchState?.phase || m.phaseStartMs != matchState?.phaseStartMs
            matchState = m
            guard isNew else { return }
            if m.phase == .countdown || m.phase == .standoff {
                holds.removeAll()
                respawnAtSec = nil
            }
            onEvent?(.phase(m))
        case .lifeState(let m):
            if m.state == .protected { holds[m.playerId] = nil }
            if m.state == .disconnected { histories[m.playerId] = nil }
            if m.playerId == playerId {
                let left = Double(m.durationMs) / 1000
                switch m.state {
                case .deadKillcam: respawnAtSec = time.nowSec + left + config.respawnWaitSec
                case .respawning: respawnAtSec = time.nowSec + left
                case .alive, .protected: respawnAtSec = nil
                case .untracked, .disconnected: break
                }
            }
            update(m.playerId) {
                $0.lifeState = m.state
                $0.hp = m.hp
            }
            onEvent?(.life(m))
        case .hit(let m):
            guard dedupe.isFirst(shooterId: m.shooterId, shotId: m.shotId) else { return }
            // Two hits can arrive in the wrong order; the lower health is the later one.
            let hp = min(m.targetHpAfter, player(m.targetId)?.hp ?? 100)
            holds[m.targetId] = Hold(untilSec: time.nowSec + config.healthHoldSec, hp: hp, killed: m.killed)
            update(m.targetId) { _ in }
            onEvent?(.hit(m))
        case .shotFx(let m):
            onEvent?(.shotFx(m))
        case .poseBatch(let m):
            for pose in m.poses where pose.playerId != playerId {
                histories[pose.playerId, default: PoseHistory(config: poseConfig)].add(pose)
                if pose.isAiming { aiming.insert(pose.playerId) } else { aiming.remove(pose.playerId) }
            }
        case .clockPong(let m):
            clock.receive(m, nowSec: time.nowSec)
        case .hello, .devicePose, .shot, .clockPing, .killcamClipHeader, .lobbyVote:
            break
        }
    }

    private func update(_ id: UInt8, _ change: (inout RosterEntry) -> Void) {
        guard let index = players.firstIndex(where: { $0.playerId == id }) else { return }
        change(&players[index])
        players[index] = held(players[index])
    }

    /// The health flicker rule of §1B.9: for 300 ms a hit outranks an older roster.
    private func held(_ entry: RosterEntry) -> RosterEntry {
        guard let hold = holds[entry.playerId], time.nowSec < hold.untilSec else { return entry }
        var entry = entry
        entry.hp = min(entry.hp, hold.hp)
        if hold.killed, entry.lifeState == .alive { entry.lifeState = .deadKillcam }
        return entry
    }
}
