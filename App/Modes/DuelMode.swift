import ARKit
import Core
import CoreSockets
import RealityKit
import SwiftUI

/// Why a match between phones is over, for the menu.
struct Notice: Equatable {
    var title: String
    var text: String
    /// The same code may well work now.
    var canRejoin = false
}

/// Runs a duel on the device, against the bot (PLAN.md §1B.4) or another phone (§10.7).
/// `Core` has the rules and the network, behind `DuelRun`; this passes the phone's pose and
/// shots in, draws what comes out and plays the sounds.
@MainActor
final class DuelMode: NSObject, ObservableObject {
    enum Side { case left, right }

    struct Scan: Equatable {
        /// 0...1, in steps of 0.05.
        var progress = 0.0
        var problem = AlignmentProblem.notSeen
    }

    /// True until the first shot of a standoff, or until the count is over.
    @Published private(set) var waiting = true
    @Published private(set) var secondsLeft = 180
    @Published private(set) var myKills = 0
    @Published private(set) var theirKills = 0
    @Published private(set) var theirHp = 100
    /// The opponent is out of the picture on this side.
    @Published private(set) var turnSide: Side?
    /// Tracking is lost, so this player is out until it is back.
    @Published private(set) var isUntracked = false
    @Published private(set) var respawnIn = 0
    // Running numbers; a change draws the hit marker or the stamp. Never set back.
    @Published private(set) var hitCount = 0
    @Published private(set) var killCount = 0
    /// Shots a wall stopped (§8.1).
    @Published private(set) var coverCount = 0
    /// What the camera says about the opponent now, for the debug readout; nil = not checked.
    @Published private(set) var cover: Cover?
    // For the results screen.
    @Published private(set) var won = false
    @Published private(set) var isDraw = false
    @Published private(set) var shots = 0
    @Published private(set) var hits = 0
    @Published private(set) var level = 1
    // Who is who.
    @Published private(set) var myColor = 0
    @Published private(set) var theirColor = 1
    @Published private(set) var opponentIsBot = true
    @Published private(set) var opponentName = ""
    // Between phones (§10.7).
    @Published private(set) var players: [RosterEntry] = []
    @Published private(set) var myId: UInt8?
    @Published private(set) var isReconnecting = false
    @Published private(set) var health = LinkHealth.connecting(isSlow: false)
    /// This phone knows where it is in the shared frame.
    @Published private(set) var isAligned = false
    @Published private(set) var scan = Scan()
    /// The other phone has been without the shared frame for a while: it must scan again.
    @Published private(set) var markerIsWanted = false

    /// The screen, or nil while one is changing to another.
    var currentScreen: () -> Screen? = { nil }
    var onFlowEvent: ((FlowEvent) -> Void)?
    /// Why the match ended, until the next one begins.
    private(set) var closeNotice: Notice?

    private static let skillKey = "botSkill"
    private static let guidKey = "playerGuid"
    /// Half of what the portrait picture shows, less a margin (T).
    private static let inViewRad: Float = 16 * .pi / 180
    /// Tracking that is lost for a moment comes back by itself.
    private static let markerCallAfterSec = 3.0

    private let holder: ARViewHolder
    private let audio: AudioPlayer
    private let gun: FingerGunModel
    private let vitals: PlayerVitals
    private let tuning: @MainActor () -> Tuning
    private let marker = MarkerTracker()
    private let people = PeopleMask()
    private var run: (any DuelRun)?
    private var link: CADisplayLink?
    private var theyWereAiming = false

    // The bot duel.
    private var bot: BotDuel?
    private var wantsCount: Bool?

    // Between phones.
    private var session: MatchSession?
    private var network: SocketTransport?
    /// The last match's sockets, which still have something to say.
    private var closing: SocketTransport?
    private var lastLookSec = 0.0
    private var lastPeopleSec = 0.0
    private var lastPeopleLogSec = 0.0
    /// 30 Hz of a 60 fps camera (PLAN.md §10.8).
    private static let peopleIntervalSec = 1.0 / 30 - 0.004
    /// The port in the join code, and what to try when another program has it.
    private static let ports: [UInt16] = [JoinCode.defaultPort, 7787, 7797, 7807]
    private var markerWantedSec: Double?

    // The opponent in the room.
    private var scene: (any OpponentScene)?
    private var sceneIsBot = false
    private weak var sceneView: ARView?

    init(holder: ARViewHolder, audio: AudioPlayer, gun: FingerGunModel, vitals: PlayerVitals, tuning: @escaping @MainActor () -> Tuning) {
        self.holder = holder
        self.audio = audio
        self.gun = gun
        self.vitals = vitals
        self.tuning = tuning
        super.init()
    }

    private var savedSkill: Double? { UserDefaults.standard.object(forKey: Self.skillKey) as? Double }
    /// The level the next bot duel starts at, 1–10.
    var savedLevel: Int { BotDirector(skill: savedSkill, tuning: tuning()).level }

    // MARK: Beginning and ending

    /// A new duel with the bot in front of wherever the phone points. Starts with the first
    /// camera frame.
    func begin(useCount: Bool) {
        end()
        wantsCount = useCount
        waiting = true
        vitals.restore()
        gun.refill()
        startLink()
    }

    /// Opens a match for another phone, on every network this phone is in. Returns its port, or
    /// nil when all are taken.
    func host(matchId: UInt32, name: String) -> UInt16? {
        end()
        closing?.shutDown()
        closing = nil
        for port in Self.ports {
            do {
                let network = try SocketTransport(hostingOn: port)
                begin(
                    MatchSession(
                        hostingOn: network, matchId: matchId, playerGuid: Self.playerGuid, name: name,
                        appBuild: Self.appBuild, tuning: tuning()),
                    over: network)
                return port
            } catch {
                Log.message("host_failed", "port \(port): \(error)")
            }
        }
        return nil
    }

    func join(_ code: JoinCode, name: String) {
        end()
        let network = SocketTransport(joining: code.host, port: code.port)
        begin(
            MatchSession(
                joiningOver: network, matchId: code.matchId, playerGuid: Self.playerGuid, name: name,
                appBuild: Self.appBuild, tuning: tuning()),
            over: network)
    }

    private func begin(_ session: MatchSession, over network: SocketTransport) {
        self.session = session
        self.network = network
        run = session
        closeNotice = nil
        session.onEvent = { [weak self] event in self?.handle(event) }
        // Nobody touches the screen while playing.
        UIApplication.shared.isIdleTimerDisabled = true
        startLink()
    }

    /// The same phone gets its slot back after a relaunch (§10.4).
    private static var playerGuid: UUID {
        let defaults = UserDefaults.standard
        if let saved = defaults.string(forKey: guidKey).flatMap(UUID.init(uuidString:)) { return saved }
        let new = UUID()
        defaults.set(new.uuidString, forKey: guidKey)
        return new
    }

    private static var appBuild: UInt32 {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap(UInt32.init) ?? 0
    }

    private func startLink() {
        let link = CADisplayLink(target: self, selector: #selector(frame(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func pause() { run?.pause() }
    func resume() { run?.resume() }

    func end() {
        link?.invalidate()
        link = nil
        if let session, let network { close(session, network) }
        session = nil
        network = nil
        bot = nil
        run = nil
        wantsCount = nil
        turnSide = nil
        isUntracked = false
        theyWereAiming = false
        players = []
        myId = nil
        isReconnecting = false
        health = .connecting(isSlow: false)
        isAligned = false
        markerIsWanted = false
        markerWantedSec = nil
        cover = nil
        if let view = holder.view { people.set(false, in: view.session) }
        scan = Scan()
        clearScene()
    }

    private func close(_ session: MatchSession, _ network: SocketTransport) {
        session.leave()
        UIApplication.shared.isIdleTimerDisabled = holder.view != nil
        closing = network
        // The last message needs a moment to leave.
        Task { [weak self] in
            for _ in 0..<30 {
                try? await Task.sleep(nanoseconds: 40_000_000)
                network.poll()
            }
            network.shutDown()
            if self?.closing === network { self?.closing = nil }
        }
    }

    private func startBotDuel(pose: Pose, useCount: Bool) {
        let duel = BotDuel(
            uptime: SystemTime(), player: pose, useCount: useCount, skill: savedSkill, tuning: tuning(),
            seed: UInt64.random(in: 1...UInt64.max))
        duel.onEvent = { [weak self] event in self?.handle(event) }
        level = duel.director.level
        bot = duel
        run = duel
        Log.event("duel_begin", ["skill": duel.director.skill, "count": useCount ? 1 : 0])
    }

    // MARK: Between phones (§10.7)

    var isOnline: Bool { session != nil }
    var canStart: Bool { session?.host != nil && players.filter { $0.lifeState != .disconnected }.count >= 2 }

    /// The host's Start and Again.
    func startMatch() {
        guard let started = session?.host?.start() else { return }
        Log.event("match_start", ["ok": started ? 1 : 0])
    }

    var wantsCountVote: Bool { players.first { $0.playerId == myId }?.wantsCount ?? false }
    func vote(wantsCount: Bool) { session?.me.vote(wantsCount: wantsCount) }

    /// The round that is starting has the count; the flow must know before `allSynced`.
    var startsWithCount: Bool { session?.startsWithCount ?? false }

    /// How much of the count is over already: the host began it, a little while ago.
    var countElapsedSec: Double {
        guard let me = session?.me, let state = me.matchState else { return 0 }
        if state.phase == .live { return .infinity }
        guard state.phase == .countdown, let now = me.serverTimeMs(SystemTime().nowSec) else { return 0 }
        return max(0, Double(ServerTime.difference(now, state.phaseStartMs)) / 1000)
    }

    /// Whether this phone may scan the marker once more, when positions seem off.
    var canRescan: Bool { session.map { $0.host == nil && $0.me.matchState?.freeFrame != true } ?? false }
    func rescan() { session?.loseFrame() }

    /// The camera stopped, and its AR frame with it. On the host's phone that was everyone's.
    func cameraWasInterrupted() {
        guard let session, session.me.phase != .lobby else { return }
        if session.host == nil { session.loseFrame() } else { hostLeaves() }
    }

    /// iOS stops the network of an app that is not on the screen.
    func appWentToBackground() {
        guard let session else { return }
        if session.host == nil { cameraWasInterrupted() } else { hostLeaves() }
    }

    private func hostLeaves() {
        closeNotice = Notice(title: "THE DUEL IS OVER", text: "The host's phone must stay in the app: it runs the match.")
        // The session closes with it; the next frame reports `hostLost`.
        session?.leave()
    }

    private func look(for session: MatchSession, _ view: ARView, _ frame: ARFrame, _ pose: Pose) {
        let isLooking = session.needsMarker && currentScreen() == .sync
        marker.set(isLooking, in: view.session)
        guard isLooking, frame.timestamp != lastLookSec else { return }
        lastLookSec = frame.timestamp
        session.markerSeen(marker.find(in: frame, eye: pose.position), eye: pose.position, atUptimeSec: frame.timestamp)
        if let found = session.toShared {
            audio.play(.uiConfirm)
            Log.event("room_sync", [
                "yawDeg": Double(found.yawRad) * 180 / .pi, "x": Double(found.translationM.x),
                "y": Double(found.translationM.y), "z": Double(found.translationM.z),
            ])
        }
    }

    /// Who can be seen, for the wall check (§8.1). After the session has heard this frame's news.
    private func lookForPeople(_ session: MatchSession, _ view: ARView, _ frame: ARFrame) {
        let wanted = session.wantsPeople
        people.set(wanted, in: view.session)
        // Without a hand there is no shot to judge.
        guard wanted, gun.isHandVisible, frame.timestamp - lastPeopleSec >= Self.peopleIntervalSec else { return }
        lastPeopleSec = frame.timestamp
        people.read(frame) { session.look(at: $0) }
        guard frame.timestamp - lastPeopleLogSec >= 5 else { return }
        lastPeopleLogSec = frame.timestamp
        Log.event("perf_people", ["ms": people.averageMs])
    }

    // MARK: Every frame

    @objc private func frame(_ sender: CADisplayLink) {
        let view = holder.view
        let frame = view?.session.currentFrame
        let pose = frame.map { CoreBridging.pose($0.camera.transform) }
        if run == nil, let wantsCount, let pose { startBotDuel(pose: pose, useCount: wantsCount) }
        guard let run, !run.isPaused, pose != nil || session != nil else { return }

        if let view, let frame, let pose {
            if let session { look(for: session, view, frame, pose) }
            run.tick(pose: pose, tracking: Self.quality(frame.camera.trackingState), isAiming: gun.gunState == .cocked)
            if let session { lookForPeople(session, view, frame) }
            draw(run, in: view, from: pose)
        } else {
            session?.tick()
        }
        publish(run, from: pose)
        if let screen = currentScreen(), let event = run.flowEvent(on: screen) {
            if event == .respawned {
                vitals.restore()
                gun.refill()
            }
            onFlowEvent?(event)
        }
    }

    /// ARKit is `limited` for its first second or two, when its pose is already usable: that
    /// must not take the player out of a duel that has just begun.
    private static func quality(_ state: ARCamera.TrackingState) -> TrackingQuality {
        switch state {
        case .normal, .limited(.initializing): return .normal
        case .limited: return .limited
        case .notAvailable: return .none
        }
    }

    private static func isRound(_ phase: MatchPhase) -> Bool {
        phase == .countdown || phase == .standoff || phase == .live
    }

    // MARK: Drawing

    private func draw(_ run: any DuelRun, in view: ARView, from pose: Pose) {
        guard Self.isRound(run.me.phase) || run.me.phase == .end, let opponent = run.opponent, let there = run.opponentPose
        else {
            scene?.hide()
            return
        }
        let isBot = bot != nil || opponent.isBot
        if scene == nil || sceneView !== view || sceneIsBot != isBot {
            clearScene()
            let t = tuning()
            scene = isBot
                ? DuelScene(
                    in: view, phone: pose.position, eyeHeightM: Float(t.rangeEyeHeightM),
                    headBackM: Float(t.headBackOffsetM), headRadiusM: Float(t.hitSphereRadiusM))
                : PersonScene(in: view, color: UIColor(Self.color(Int(opponent.colorIndex))))
            sceneView = view
            sceneIsBot = isBot
        }
        let aiming = run.opponentIsAiming
        if isBot, aiming, !theyWereAiming { audio.play(.cock, semitones: -4, gain: 0.8) }
        theyWereAiming = aiming
        scene?.update(
            pose: there, life: opponent.lifeState, aiming: aiming, eye: pose.position, nowSec: run.clock.nowSec)
    }

    static func color(_ index: Int) -> Color { Theme.playerColors[index % Theme.playerColors.count] }

    private func clearScene() {
        scene?.clear()
        scene = nil
        sceneView = nil
    }

    private func publish(_ run: any DuelRun, from pose: Pose?) {
        change(waiting, to: !run.isRunning && run.result == nil) { waiting = $0 }
        change(secondsLeft, to: Int(run.secondsLeft.rounded(.up))) { secondsLeft = $0 }
        change(myKills, to: run.myKills) { myKills = $0 }
        change(theirKills, to: run.opponentKills) { theirKills = $0 }
        change(shots, to: run.shots) { shots = $0 }
        change(hits, to: run.hits) { hits = $0 }
        change(respawnIn, to: Int(run.respawnInSec.rounded(.up))) { respawnIn = $0 }
        change(isUntracked, to: run.me.me?.lifeState == .untracked) { isUntracked = $0 }
        change(myColor, to: Int(run.me.me?.colorIndex ?? 0)) { myColor = $0 }
        if let opponent = run.opponent {
            change(theirHp, to: Int(opponent.hp)) { theirHp = $0 }
            change(theirColor, to: Int(opponent.colorIndex)) { theirColor = $0 }
            change(opponentIsBot, to: bot != nil || opponent.isBot) { opponentIsBot = $0 }
            change(opponentName, to: opponent.name) { opponentName = $0 }
        }
        let turn = pose.flatMap { run.turnToOpponentRad(from: $0) } ?? 0
        let side: Side? = abs(turn) <= Self.inViewRad ? nil : (turn > 0 ? Side.left : Side.right)
        change(turnSide, to: side) { turnSide = $0 }
        if let result = run.result {
            change(won, to: result.won) { won = $0 }
            change(isDraw, to: result.isDraw) { isDraw = $0 }
        }
        if let bot { change(level, to: bot.director.level) { level = $0 } }
        if let session { publish(session) }
    }

    private func publish(_ session: MatchSession) {
        let me = session.me
        change(players, to: me.players) { players = $0 }
        change(myId, to: me.playerId) { myId = $0 }
        change(isReconnecting, to: me.isReconnecting) { isReconnecting = $0 }
        change(health, to: me.health) { health = $0 }
        change(cover, to: session.opponentCover?.cover) { cover = $0 }
        change(isAligned, to: session.toShared != nil) { isAligned = $0 }
        let progress = (session.solver.progress * 20).rounded() / 20
        change(scan, to: Scan(progress: progress, problem: session.solver.problem)) { scan = $0 }

        let now = session.clock.nowSec
        if session.othersNeedMarker, me.phase != .lobby {
            markerWantedSec = markerWantedSec ?? now
        } else {
            markerWantedSec = nil
        }
        change(markerIsWanted, to: markerWantedSec.map { now - $0 >= Self.markerCallAfterSec } ?? false) { markerIsWanted = $0 }

        // Also after coming back into a match that went on.
        if Self.isRound(me.phase), !me.isReconnecting, let mine = me.me { vitals.show(hp: Int(mine.hp)) }
    }

    /// Publishes only real changes: this runs 60 times a second and each one redraws the HUD.
    private func change<Value: Equatable>(_ old: Value, to new: Value, _ apply: (Value) -> Void) {
        if old != new { apply(new) }
    }

    // MARK: Shots

    /// A shot of the player's, aimed at `aimedAtSec` (`ARFrame.timestamp`, seconds of uptime).
    /// The marker and the sound do not wait for the host.
    func handleShot(aim: Vec2, ray roomRay: Ray?, aimedAtSec: Double) {
        guard let run, let ray = roomRay ?? holder.view?.ray(throughViewport: aim),
              let result = run.shoot(ray, atUptimeSec: aimedAtSec, surface: wall(along: ray))
        else { return }
        if result.kind == .player {
            hitCount += 1
            audio.play(.hit)
        } else {
            audio.play(.ricochet)
        }
        let isCovered = result.coveredId != 255
        if isCovered { coverCount += 1 }
        let reading = session?.opponentCover
        Log.event("duel_shot", [
            "hit": result.kind == .player ? 1 : 0, "range": Double(result.rangeM),
            "ageMs": (ProcessInfo.processInfo.systemUptime - aimedAtSec) * 1000,
            "covered": isCovered ? 1 : 0, "cover": reading.map { Double($0.cover.rawValue) } ?? -1,
            "area": reading?.seenAreaM2 ?? -1, "personM": reading?.personDepthM ?? -1,
        ])
    }

    /// The real surface along the shot, asked for only when a wall may stop it: that is where
    /// the tracer ends. ARKit guesses it without LiDAR, so it never decides a hit.
    private func wall(along ray: Ray) -> SurfaceHit? {
        guard let cover = session?.opponentCover?.cover, cover != .seen, let view = holder.view else { return nil }
        let query = ARRaycastQuery(
            origin: CoreBridging.simd(ray.origin), direction: CoreBridging.simd(ray.direction),
            allowing: .estimatedPlane, alignment: .any)
        guard let hit = view.session.raycast(query).first else { return nil }
        let m = hit.worldTransform
        let point = Vec3(m.columns.3.x, m.columns.3.y, m.columns.3.z)
        return SurfaceHit(
            point: point, normal: Vec3(m.columns.1.x, m.columns.1.y, m.columns.1.z), rangeM: (point - ray.origin).length)
    }

    private func handle(_ event: ClientEvent) {
        guard let run else { return }
        let myId = run.me.playerId
        switch event {
        case .hit(let hit) where hit.targetId == myId:
            vitals.takeHit(damage: Int(hit.damage), hpAfter: Int(hit.targetHpAfter))
        case .hit(let hit) where hit.shooterId == myId:
            scene?.flash()
            if hit.killed {
                killCount += 1
                audio.play(.bull)
            }
            Log.event("duel_hit", ["damage": Double(hit.damage), "hp": Double(hit.targetHpAfter)])
        case .shotFx(let fx):
            audio.play(.shot, gain: 0.55)
            guard let from = run.local(fx.origin), let to = run.local(fx.end) else { return }
            scene?.tracer(from: from, to: to, speedMs: Float(tuning().tracerSpeedMs))
            if let pose = holder.view?.session.currentFrame.map({ CoreBridging.pose($0.camera.transform) }),
               !Self.hitsHead(Ray(origin: from, direction: to - from), of: pose, run.me.config) {
                audio.play(.ricochet)
            }
        case .phase(let state):
            handle(state, run)
        case .life(let life) where life.playerId == myId:
            Log.event("duel_life", ["state": Double(life.state.rawValue)])
        case .joined(let welcome):
            Log.event("net_joined", ["id": Double(welcome.playerId), "phase": Double(welcome.phase.rawValue)])
        case .reconnecting(let attempt):
            Log.event("net_reconnecting", ["attempt": Double(attempt)])
        case .rejected(let reason):
            Log.event("net_rejected", ["reason": Double(reason.rawValue)])
            closeNotice = Self.notice(for: reason)
        case .unreachable:
            Log.event("net_unreachable")
            closeNotice = Notice(
                title: "CANNOT REACH THE HOST",
                text: "Both devices must be on the same Wi-Fi, or on the host's hotspot. In the iOS settings, OutlawDuels needs Local Network.",
                canRejoin: true)
        case .closed:
            Log.event("net_closed")
            closeNotice = Notice(title: "LOST THE HOST", text: "The connection broke and did not come back.", canRejoin: true)
        case .hit, .life:
            break
        }
    }

    private func handle(_ state: MatchStateMsg, _ run: any DuelRun) {
        Log.event("duel_phase", ["phase": Double(state.phase.rawValue)])
        switch state.phase {
        case .countdown, .standoff:
            vitals.restore()
            gun.refill()
        case .end:
            if let bot { UserDefaults.standard.set(bot.director.skill, forKey: Self.skillKey) }
            Log.event("duel_over", [
                "mine": Double(run.myKills), "theirs": Double(run.opponentKills), "skill": bot?.director.skill ?? -1,
                "shots": Double(run.shots), "hits": Double(run.hits),
            ])
        default:
            break
        }
    }

    private static func notice(for reason: JoinRejectReason) -> Notice {
        switch reason {
        case .versionMismatch: Notice(title: "DIFFERENT VERSIONS", text: "Both phones need the same version of OutlawDuels.")
        case .wrongMatch: Notice(title: "THAT CODE IS OLD", text: "Scan the code the host shows now.")
        case .full: Notice(title: "THE DUEL IS FULL", text: "Two players are in already.")
        case .matchInProgress: Notice(title: "ALREADY STARTED", text: "Ask the host to finish this duel, then scan again.")
        case .hostLeft: Notice(title: "THE HOST LEFT", text: "The duel is over.")
        }
    }

    private static func hitsHead(_ ray: Ray, of pose: Pose, _ config: NetConfig) -> Bool {
        HitMath.raySphere(
            ray, centre: config.headCentre(pose), radius: config.hitSphereRadiusM, minT: 0,
            maxT: config.shotLimits.maxRangeM) != nil
    }
}
