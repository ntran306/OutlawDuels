import Foundation

/// A match between phones, as one of them sees it (PLAN.md §10.7): the client, on the host's
/// phone also the host, and the way from this phone's AR frame to the shared one, which is the
/// host's. Runs on the system's clock and cannot be paused.
public final class MatchSession: DuelRun {
    public let me: MatchClient
    public let clock: any TimeSource
    /// nil on every phone but the host's.
    public let host: MatchHost?
    public private(set) var toShared: FrameAlignment?
    public private(set) var solver: AlignmentSolver
    public private(set) var shots = 0
    public private(set) var hits = 0
    public var onEvent: ((ClientEvent) -> Void)?

    private let tuning: Tuning
    private let network: any PolledTransport
    private let localNet: LoopbackNetwork?
    private var epoch: UInt8 = 0
    private let coverCheck: CoverCheck
    private var coverLog = CoverLog()

    /// Player 0 is whoever hosts: it joins before the network is first asked.
    private static let markerHolder: UInt8 = 0

    /// Hosts a duel for the phones that reach `network`.
    public init(hostingOn network: any PolledTransport, matchId: UInt32, playerGuid: UUID, name: String, appBuild: UInt32 = 0, time: any TimeSource = SystemTime(), tuning t: Tuning = Tuning()) {
        clock = time
        tuning = t
        self.network = network
        let local = LoopbackNetwork(config: LoopbackConfig(delaySec: 0), time: time, seed: 1)
        localNet = local
        host = MatchHost(
            matchId: matchId, transport: MergedTransport(remote: network, local: local.host), time: time,
            config: Self.config(t), rules: Self.rules(t), poseConfig: PoseHistoryConfig(tuning: t))
        me = MatchClient(
            transport: local.connect(), time: time, matchId: matchId, playerGuid: playerGuid, name: name,
            appBuild: appBuild, sharesHostClock: true, tuning: t)
        solver = AlignmentSolver(config: AlignmentConfig(tuning: t))
        coverCheck = CoverCheck(tuning: t)
        toShared = .identity
        listen()
        me.join()
        local.poll()
        local.poll()
    }

    /// Joins the host that `network` is connecting to.
    public init(joiningOver network: any DialingTransport, matchId: UInt32, playerGuid: UUID, name: String, appBuild: UInt32 = 0, time: any TimeSource = SystemTime(), tuning t: Tuning = Tuning()) {
        clock = time
        tuning = t
        self.network = network
        localNet = nil
        host = nil
        me = MatchClient(
            transport: network, time: time, matchId: matchId, playerGuid: playerGuid, name: name, appBuild: appBuild, tuning: t)
        solver = AlignmentSolver(config: AlignmentConfig(tuning: t))
        coverCheck = CoverCheck(tuning: t)
        listen()
        me.join()
    }

    private func listen() {
        me.onEvent = { [weak self] event in self?.handle(event) }
    }

    /// The settings of a duel, here and in `odhost`.
    public static func config(_ t: Tuning) -> NetConfig {
        var config = NetConfig(tuning: t)
        config.maxPlayers = 2
        config.killcamSec = t.botKillcamS       // nothing to watch before Phase 5
        return config
    }

    public static func rules(_ t: Tuning) -> MatchRules {
        var rules = MatchRules.duel(tuning: t)
        rules.scoreboardSec = 0                 // until the host taps Again
        return rules
    }

    // MARK: Every frame

    /// Networking alone, for the screens without a camera. Call every frame.
    public func tick() {
        network.poll()
        localNet?.poll()
        if toShared == nil, me.matchState?.freeFrame == true { accept(.identity) }
        me.tick()
        host?.tick()
        // What the host has just sent to its own player need not wait for the next frame.
        localNet?.poll()
    }

    public func tick(pose: Pose, tracking: TrackingQuality, isAiming: Bool) {
        if let toShared, me.phase != .lobby { me.setPose(toShared.apply(pose), tracking: tracking, isAiming: isAiming, epoch: epoch) }
        tick()
    }

    /// Leaves the match; on the host's phone that ends it for everyone.
    public func leave() {
        me.onEvent = nil
        if let host { host.endMatch() } else { me.leave() }
        network.poll()
    }

    // MARK: Alignment (§6)

    /// Whether this phone has to look for the marker now.
    public var needsMarker: Bool { host == nil && toShared == nil && me.matchState?.freeFrame != true }

    /// Someone else has to look at this phone's marker.
    public var othersNeedMarker: Bool {
        guard host != nil else { return false }
        return me.players.contains { $0.playerId != me.playerId && !$0.isBot && $0.lifeState != .disconnected
            && (!$0.isSynced || $0.lifeState == .untracked) }
    }

    /// The marker in this phone's frame at a time of the system's uptime, or nil when this
    /// camera frame does not show it. `eye`: this phone's position.
    public func markerSeen(_ marker: MarkerPose?, eye: Vec3, atUptimeSec sec: Double) {
        guard needsMarker else { return }
        guard let marker, let phone = me.pose(of: Self.markerHolder, atSec: sec), let speed = me.speed(of: Self.markerHolder)
        else { return solver.notSeen(atSec: sec) }
        solver.add(
            inLocal: marker,
            inHost: MarkerPose(onScreenOf: phone, rightM: Float(tuning.markerRightM), upM: Float(tuning.markerUpM)),
            eye: eye, hostSpeedMs: Double(speed), atSec: sec)
        if let result = solver.result { accept(result) }
    }

    private func accept(_ alignment: FrameAlignment) {
        toShared = alignment
        coverLog.reset()
        epoch = (epoch + 1) & 0b111
        solver.reset()
    }

    /// This phone's AR frame is gone: its camera was off or interrupted. On the host's phone
    /// that would be the shared frame, so there it is only right between matches.
    public func loseFrame() {
        solver.reset()
        if host != nil {
            epoch = (epoch + 1) & 0b111
        } else {
            toShared = nil
        }
        me.losePose(keepLast: host == nil && me.phase != .lobby)
    }

    // MARK: Cover (§8.1)

    /// The enemies the camera can see: people, not bots.
    private var people: [RosterEntry] {
        guard let mine = me.me else { return [] }
        return me.players.filter { !$0.isBot && $0.playerId != mine.playerId && $0.team != mine.team && $0.lifeState != .disconnected }
    }

    /// Whether `look(at:)` should be fed now. Finding people is the camera's costliest job.
    public var wantsPeople: Bool {
        let isRound = me.phase == .countdown || me.phase == .standoff || me.phase == .live
        return tuning.coverCheck && isRound && toShared != nil && !people.isEmpty
    }

    /// The people of one camera frame. Call for each while `wantsPeople`.
    public func look(at view: PeopleView) {
        guard let back = toShared?.inverse else { return }
        for enemy in people {
            guard let head = me.headCentre(of: enemy.playerId, atSec: view.timeSec) else { continue }
            coverLog.add(coverCheck.read(head: back.apply(head), in: view), for: enemy.playerId, atSec: view.timeSec)
        }
    }

    /// The camera's word on the opponent over the last 150 ms; nil = unknown.
    public var opponentCover: CoverReading? {
        guard wantsPeople, let id = opponentId else { return nil }
        return coverLog.best(for: id, sinceSec: clock.nowSec - tuning.coverWindowMs / 1000)
    }

    // MARK: `DuelRun`

    public var opponentId: UInt8? { me.players.first { $0.playerId != me.playerId }?.playerId }
    public var opponentIsAiming: Bool { opponentId.map(me.isAiming) ?? false }
    public var timeLimitSec: Double { tuning.duelTimeLimitS }
    public var isPaused: Bool { false }
    public func pause() {}
    public func resume() {}

    public func shoot(_ ray: Ray, atUptimeSec sec: Double, surface: SurfaceHit? = nil) -> ShotResult? {
        guard let toShared else { return nil }
        let shared = surface.map { SurfaceHit(point: toShared.apply($0.point), normal: toShared.apply(direction: $0.normal), rangeM: $0.rangeM) }
        let since = sec - tuning.coverWindowMs / 1000
        guard let result = me.shoot(
            toShared.apply(ray), atSec: sec, surface: shared,
            cover: { [coverLog, tuning] id in tuning.coverCheck ? coverLog.best(for: id, sinceSec: since) : nil })
        else { return nil }
        shots += 1
        if result.kind == .player { hits += 1 }
        return result
    }

    /// The table of PLAN.md §10.7. A round that starts with the count is told apart by
    /// `startsWithCount`, which the app gives the flow first.
    public func flowEvent(on screen: Screen) -> FlowEvent? {
        if me.isClosed { return .hostLost }
        let phase = me.phase
        let isOn = phase == .countdown || phase == .standoff || phase == .live
        switch screen {
        case .lobby:
            return phase == .sync || isOn ? .matchStarted : nil
        case .sync:
            if phase == .lobby { return .backToLobby }
            if phase == .end { return toShared == nil ? nil : .allSynced }
            return isOn && toShared != nil ? .allSynced : nil
        case .results:
            if phase == .lobby { return .backToLobby }
            return isOn ? .allSynced : nil
        case .match, .dead, .pause:
            if toShared == nil { return .realign }
            if screen == .pause {
                // The match goes on behind the menu.
                return phase == .end ? .roundEnded : roundEvent(on: .match)
            }
            return roundEvent(on: screen)
        default:
            return nil
        }
    }

    public var startsWithCount: Bool { me.phase == .countdown }

    private func handle(_ event: ClientEvent) {
        if case .phase(let state) = event {
            switch state.phase {
            case .countdown, .standoff:
                shots = 0
                hits = 0
            case .lobby:
                loseFrame()
            default:
                break
            }
        }
        onEvent?(event)
    }
}
