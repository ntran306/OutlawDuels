import Foundation

/// What a phone hears about its match, as it happens. State is read from the client itself.
public enum ClientEvent: Sendable, Equatable {
    case joined(WelcomeMsg)
    case rejected(JoinRejectReason)
    /// The host closed the connection.
    case closed
    /// The first copy of each hit, on anyone.
    case hit(HitMsg)
    /// Someone else fired.
    case shotFx(ShotFxMsg)
    case life(LifeStateMsg)
    /// The phase changed.
    case phase(MatchStateMsg)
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
    private var pose: (pose: Pose, tracking: TrackingQuality, isAiming: Bool)?
    private var nextPoseSec = -Double.infinity
    private var nextShotId: UInt16 = 0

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
        link.onPeerClosed = { [weak self] _ in
            self?.isClosed = true
            self?.onEvent?(.closed)
        }
    }

    public func join() { link.send(.hello(hello), to: [hostPeer]) }

    // MARK: State

    public var phase: MatchPhase { matchState?.phase ?? .lobby }
    public var me: RosterEntry? { playerId.flatMap(player) }
    public func player(_ id: UInt8) -> RosterEntry? { players.first { $0.playerId == id } }

    /// ALIVE or PROTECTED in STANDOFF or LIVE.
    public var mayShoot: Bool {
        guard phase == .live || phase == .standoff, let me, me.team != .none else { return false }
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

    // MARK: Sending

    /// Call every frame.
    public func tick() {
        guard let playerId else { return }
        let now = time.nowSec
        if !sharesHostClock, let t0 = clock.poll(nowSec: now) {
            link.send(.clockPing(ClockPingMsg(playerId: playerId, t0: t0)), to: [hostPeer])
        }
        guard now >= nextPoseSec, phase != .menu, phase != .lobby, let pose, let ms = serverTimeMs(now) else { return }
        nextPoseSec = max(nextPoseSec + config.poseIntervalSec, now)
        link.send(.devicePose(DevicePoseMsg(
            playerId: playerId, serverTimeMs: ms, pose: pose.pose, tracking: pose.tracking, weapon: .fingerGun,
            isAiming: pose.isAiming, alignmentEpoch: 0)), to: [hostPeer])
    }

    /// This phone's pose in the shared frame, as of now. The first one means "aligned" to the
    /// host. Keep calling it while tracking is lost, with that tracking quality.
    public func setPose(_ pose: Pose, tracking: TrackingQuality = .normal, isAiming: Bool = false) {
        self.pose = (pose, tracking, isAiming)
    }

    /// One shot along `ray` (shared frame) as of `atSec` on this device's clock: tests every
    /// living enemy's head sphere where it was then (§8 condition 1) and tells the host.
    /// Returns nil, and sends nothing, when this player may not shoot.
    @discardableResult
    public func shoot(_ ray: Ray, atSec: Double, surface: SurfaceHit? = nil) -> ShotResult? {
        guard mayShoot, let playerId, let ms = serverTimeMs(atSec) else { return nil }
        let spheres = livingEnemies.compactMap { enemy in
            headCentre(of: enemy.playerId, atSec: atSec).map {
                TargetSphere(id: enemy.playerId, centre: $0, radius: config.hitSphereRadiusM)
            }
        }
        let result = resolveShot(ray: ray, spheres: spheres, surface: surface, limits: config.shotLimits)
        let target = result.kind == .player ? result.targetId : noPlayer
        let miss = spheres.first { $0.id == target }.map { ($0.centre - result.impact).length } ?? 0
        link.send(.shot(ShotMsg(
            shotId: nextShotId, shooterId: playerId, weapon: .fingerGun, serverTimeMs: ms,
            origin: ray.origin, direction: ray.direction, power: 1, claimedTargetId: target,
            rangeM: result.rangeM, missDistanceM: miss, maskFraction: 255)), to: [hostPeer])
        nextShotId &+= 1
        return result
    }

    // MARK: Receiving

    private func receive(_ message: NetMessage) {
        lastHeardSec = time.nowSec
        switch message {
        case .welcome(let m):
            playerId = m.playerId
            onEvent?(.joined(m))
        case .joinReject(let m):
            onEvent?(.rejected(m.reason))
        case .roster(let m):
            players = m.players.map(held)
            let present = Set(players.map(\.playerId))
            histories = histories.filter { present.contains($0.key) }
        case .matchState(let m):
            let isNew = m.phase != matchState?.phase || m.phaseStartMs != matchState?.phaseStartMs
            matchState = m
            guard isNew else { return }
            if m.phase == .countdown || m.phase == .standoff { holds.removeAll() }
            onEvent?(.phase(m))
        case .lifeState(let m):
            if m.state == .protected { holds[m.playerId] = nil }
            if m.state == .disconnected { histories[m.playerId] = nil }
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
            }
        case .clockPong(let m):
            clock.receive(m, nowSec: time.nowSec)
        case .hello, .devicePose, .shot, .clockPing, .killcamClipHeader:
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
