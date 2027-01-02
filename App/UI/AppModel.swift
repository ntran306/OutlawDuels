import ARKit
import AVFoundation
import Core
import CoreSockets
import SwiftUI
import UIKit

/// Owns the screen flow (`Core.AppFlow`) and runs the transitions of docs/GUI.md §6.
/// Views read the published values; every change of screen goes through `send(_:)`.
@MainActor
final class AppModel: ObservableObject {
    let dev: DevServerClient
    let audio: AudioPlayer
    let fps = FpsMeter()
    /// Hand tracking, trigger and magazine; also the people the camera sees.
    let gun: FingerGunModel
    let haptics: HapticsPlayer
    /// The local player's health and hit-taken effects.
    let vitals: PlayerVitals
    /// Hand-tracker recordings for offline tuning (PLAN.md §1B.6).
    let recorder: RecorderModel
    /// The live AR view, for rays and entities.
    let arHolder = ARViewHolder()
    /// The Practice Range round (PLAN.md §13.1).
    let range: PracticeRangeMode
    /// The duel against the bot (PLAN.md §1B.4) or another phone (§10.7).
    let duel: DuelMode
    /// Tries the wall check with one phone (PLAN.md §8.1).
    let coverTest: CoverTest
    let depthTest: DepthTest
    /// AIM CHECK of docs/AIM_AND_VISUALS.md §2.7.
    let aimCheck: AimCheckRun

    // What is on screen.
    @Published private(set) var screen: Screen = .launch
    @Published private(set) var previousScreen: Screen = .launch
    @Published private(set) var inTransition = false
    @Published private(set) var cameraActive = false {
        // Nobody touches the screen while playing.
        didSet { UIApplication.shared.isIdleTimerDisabled = cameraActive || duel.isOnline }
    }

    // Sky layer.
    @Published private(set) var sun = SunPose(x: 0.50, y: 0.38, diameterPt: 200)
    @Published private(set) var launchRise: CGFloat = 0.45      // added to sun y, fraction of screen height
    @Published private(set) var skylineRisePt: CGFloat = 48
    @Published private(set) var skylineOpacity: Double = 1
    @Published private(set) var gunOpacity: Double = 1
    @Published private(set) var sunSet = false
    @Published private(set) var skyOpacity: Double = 1

    // Content layer.
    @Published private(set) var contentOpacity: Double = 1
    @Published private(set) var contentOffset: CGFloat = 0
    @Published private(set) var revealed = true
    @Published private(set) var revealDirection: CGFloat = 1

    // Launch screen.
    @Published private(set) var wordmarkShown = false
    @Published private(set) var captionShown = false

    // Joining (PLAN.md §6).
    @Published private(set) var isHost = false
    /// Empty until the player has chosen one (PLAN.md §10.8).
    @Published private(set) var playerName: String
    /// What goes on once the player has a name; nil = the name is not being asked for.
    @Published private(set) var nameIsFor: PhoneGame?
    /// The code this phone shows when hosting; nil when it has no usable Wi-Fi address.
    @Published private(set) var hostCode: JoinCode?
    /// There is an address, but the match could not be opened.
    @Published private(set) var hostFailed = false
    /// The code this phone scanned when joining.
    @Published private(set) var joinedCode: JoinCode?
    /// One line under the scanner frame for a code that is not ours; nil when none.
    @Published private(set) var scanMessage: String?
    /// On the menu: why the last match between phones ended.
    @Published private(set) var notice: Notice?

    enum PhoneGame { case host, join }

    // Settings.
    @Published var showLog = false
    @Published var debugOverlay: Bool {
        didSet {
            UserDefaults.standard.set(debugOverlay, forKey: Self.debugKey)
            gun.wantsDetails = debugOverlay
        }
    }
    /// Digital camera zoom (docs/AIM_AND_VISUALS.md §6), one of `ViewportZoom.steps`.
    @Published var cameraZoom: Float {
        didSet {
            UserDefaults.standard.set(Double(cameraZoom), forKey: Self.zoomKey)
            gun.zoom = cameraZoom
        }
    }
    /// The Practice Range's "3-2-1 count" toggle; it is the whole vote there (GUI.md §7.1).
    @Published var practiceCount: Bool {
        didSet {
            UserDefaults.standard.set(practiceCount, forKey: Self.practiceCountKey)
            _ = flow.handle(.setUseCount(practiceCount))
        }
    }

    var useCount: Bool { flow.useCount }
    var game: GameKind { flow.game }

    private static let debugKey = "debugOverlay"
    private static let zoomKey = "cameraZoom"
    private static let practiceCountKey = "practiceCount"
    private static let nameKey = "playerName"

    private var flow = AppFlow()
    private var queued: FlowEvent?
    private var launchStarted = false
    private var launchTask: Task<Void, Never>?
    private var stingPlayed = false
    private var scanMessageTask: Task<Void, Never>?
    private var lastRejectedCode = ""
    /// Of the match this phone has open.
    private var hosting: (port: UInt16, matchId: UInt32)?

    init() {
        let defaults = UserDefaults.standard
        let devClient = DevServerClient()
        let audioPlayer = AudioPlayer()
        let useCount = defaults.object(forKey: Self.practiceCountKey) as? Bool ?? true
        dev = devClient
        audio = audioPlayer
        let hapticsPlayer = HapticsPlayer()
        haptics = hapticsPlayer
        gun = FingerGunModel(audio: audioPlayer, haptics: hapticsPlayer, tuning: { devClient.tuning })
        vitals = PlayerVitals(audio: audioPlayer, haptics: hapticsPlayer, tuning: { devClient.tuning })
        recorder = RecorderModel(pipeline: gun.pipeline, dev: devClient, audio: audioPlayer, tuning: { devClient.tuning })
        range = PracticeRangeMode(holder: arHolder, audio: audioPlayer, tuning: { devClient.tuning })
        duel = DuelMode(
            holder: arHolder, audio: audioPlayer, gun: gun, vitals: vitals, tuning: { devClient.tuning })
        coverTest = CoverTest(holder: arHolder, gun: gun, tuning: { devClient.tuning })
        depthTest = DepthTest(holder: arHolder, gun: gun, fps: fps)
        aimCheck = AimCheckRun(holder: arHolder, gun: gun)
        debugOverlay = defaults.object(forKey: Self.debugKey) as? Bool ?? true
        cameraZoom = ViewportZoom.step(nearest: Float(defaults.object(forKey: Self.zoomKey) as? Double ?? 1))
        practiceCount = useCount
        playerName = PlayerName.clean(defaults.string(forKey: Self.nameKey) ?? "")
        gun.wantsDetails = debugOverlay
        gun.zoom = cameraZoom
        _ = flow.handle(.setUseCount(useCount))

        var fonts: [String: Double] = [:]
        for name in Theme.fontNames {
            fonts[name] = UIFont(name: name, size: 12) == nil ? 0 : 1
        }
        Log.event("fonts_loaded", fonts)

        depthTest.onStart = { [weak self] in self?.coverTest.stop() }
        coverTest.onStart = { [weak self] in self?.depthTest.stop() }
        range.onRoundOver = { [weak self] in self?.send(.roundEnded) }
        gun.onShotFired = { [weak self] aim, ray, aimedAt in
            guard let self else { return }
            // AIM CHECK takes the shots while it runs (docs/AIM_AND_VISUALS.md §2.7).
            if self.aimCheck.isRunning {
                self.aimCheck.shot(ray: ray, aim: aim)
                return
            }
            switch self.game {
            case .practiceRange:
                self.range.handleShot(aim: aim, ray: ray)
                self.coverTest.pulled(aimedAtSec: aimedAt)
            case .botDuel, .friendDuel: self.duel.handleShot(aim: aim, ray: ray, aimedAtSec: aimedAt)
            }
        }
        // docs/AIM_AND_VISUALS.md §2.4: what the finger ray's crosshair can land on.
        gun.aimTargets = { [weak self] in
            guard let self, self.game == .practiceRange else { return (discs: [], spheres: []) }
            return (discs: self.range.liveDiscs, spheres: [])
        }
        gun.surfaceCast = { [weak self] ray in
            guard let view = self?.arHolder.view else { return nil }
            let query = ARRaycastQuery(
                origin: CoreBridging.simd(ray.origin), direction: CoreBridging.simd(ray.direction),
                allowing: .estimatedPlane, alignment: .any)
            guard let hit = view.session.raycast(query).first else { return nil }
            let m = hit.worldTransform
            let point = Vec3(m.columns.3.x, m.columns.3.y, m.columns.3.z)
            return SurfaceHit(
                point: point, normal: Vec3(m.columns.1.x, m.columns.1.y, m.columns.1.z),
                rangeM: (point - ray.origin).length)
        }
        duel.currentScreen = { [weak self] in
            guard let self, !self.inTransition else { return nil }
            return self.screen
        }
        duel.onFlowEvent = { [weak self] event in
            guard let self else { return }
            if event == .allSynced { _ = self.flow.handle(.setUseCount(self.duel.startsWithCount)) }
            if event == .hostLost { self.notice = self.duel.closeNotice }
            self.send(event)
        }
        gun.pipeline.setInterruptionHandler { [weak self] in
            Task { @MainActor in self?.duel.cameraWasInterrupted() }
        }

        gun.pipeline.setBarcodeHandler { [weak self] payloads in
            Task { @MainActor in self?.handleScanned(payloads) }
        }
        fps.start()
    }

    private var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }

    // MARK: Events

    func send(_ event: FlowEvent) {
        if inTransition {
            queued = event   // at most one, newest wins (GUI.md §7)
            return
        }
        let from = flow.screen
        guard let step = flow.handle(event) else { return }
        playSound(for: event)

        if step.kind == .none {
            startCameraIfAllowed()
            return
        }
        inTransition = true
        Task { [weak self] in
            guard let self else { return }
            await self.run(step, from: from)
            self.inTransition = false
            if let next = self.queued {
                self.queued = nil
                self.send(next)
            }
        }
    }

    private func playSound(for event: FlowEvent) {
        switch event {
        case .launchFinished:
            audio.play(.uiWhoosh)
        case .tapPractice, .tapBotDuel, .tapSettings, .tapHost, .tapJoin, .tapRejoin:
            audio.play(.uiTap)
            audio.play(.uiWhoosh)
        case .tapBack, .tapResume, .tapLeave, .tapMenu, .hostLost, .backToLobby:
            audio.play(.uiBack)
        case .tapStart, .tapAgain, .matchStarted, .codeScanned, .tapReady:
            audio.play(.uiConfirm)
        case .tapPause:
            audio.play(.uiTap)
        case .died:
            audio.play(.stingDown)
        case .respawned, .allSynced:
            audio.play(.cock)
        default:
            break
        }
    }

    // MARK: The game on the match screen

    private func updateGame(from: Screen, to: Screen) {
        switch game {
        case .practiceRange: updateRange(from: from, to: to)
        case .botDuel: updateDuel(from: from, to: to)
        case .friendDuel: if to == .menu { leaveMatch() }
        }
    }

    /// Between phones the session runs by itself, from the lobby on (PLAN.md §10.7).
    private func leaveMatch() {
        duel.end()
        // The votes of that match are not this player's setting.
        _ = flow.handle(.setUseCount(practiceCount))
    }

    /// Again on the results screen: between phones only the host has it.
    func again() {
        if game == .friendDuel {
            audio.play(.uiConfirm)
            duel.startMatch()
        } else {
            send(.tapAgain)
        }
    }

    /// The host's Start in the lobby.
    func startMatch() { duel.startMatch() }

    func dismissNotice() { notice = nil }

    /// | From | To | Duel |
    /// |---|---|---|
    /// | any | countdown | a new duel with the count |
    /// | briefing or results | match | a new duel; the first shot starts it |
    /// | match | pause | stop its clock |
    /// | pause | match | go on |
    /// | any | menu | end it |
    private func updateDuel(from: Screen, to: Screen) {
        switch (from, to) {
        case (_, .countdown): duel.begin(useCount: true)
        case (.practiceBriefing, .match), (.safety, .match), (.results, .match): duel.begin(useCount: false)
        case (.match, .pause): duel.pause()
        case (.pause, .match): duel.resume()
        case (_, .menu): duel.end()
        default: break
        }
    }

    /// The app is leaving the screen: nobody should be shot meanwhile.
    func appWentToBackground() {
        if game == .friendDuel {
            duel.appWentToBackground()
        } else if screen == .match {
            send(.tapPause)
        }
    }

    // MARK: Practice Range round (PLAN.md §13.1)

    /// | From | To | Range |
    /// |---|---|---|
    /// | any but pause | countdown | place new targets; clock waits for DRAW |
    /// | countdown | match | start the clock |
    /// | pause | match | resume the clock |
    /// | briefing or results | match | place new targets; the first shot starts the clock |
    /// | match | pause | pause the clock |
    /// | any | menu | remove the targets |
    private func updateRange(from: Screen, to: Screen) {
        switch (from, to) {
        case (_, .countdown): range.beginRound()
        case (.countdown, .match): range.startClock()
        case (.pause, .match): range.resume()
        case (_, .match): range.beginRound()
        case (.match, .pause): range.pause()
        case (_, .menu):
            range.endRound()
            coverTest.stop()
            depthTest.stop()
        default: break
        }
    }

    // MARK: Joining (PLAN.md §6)

    /// Host or Join on the menu. The very first time the name comes first.
    func open(_ game: PhoneGame) {
        guard !playerName.isEmpty else {
            audio.play(.uiTap)
            nameIsFor = game
            return
        }
        switch game {
        case .host:
            prepareHost()
            send(.tapHost)
        case .join:
            prepareJoin()
            send(.tapJoin)
        }
    }

    static func suggestedName() -> String {
        var random = SystemRandomNumberGenerator()
        return PlayerName.suggestion(using: &random)
    }

    /// Ignores a name without anything to see in it.
    func setName(_ text: String) {
        let name = PlayerName.clean(text)
        guard !name.isEmpty, name != playerName else { return }
        playerName = name
        UserDefaults.standard.set(name, forKey: Self.nameKey)
    }

    func confirmName(_ text: String) {
        setName(text)
        guard !playerName.isEmpty, let game = nameIsFor else { return }
        nameIsFor = nil
        open(game)
    }

    func cancelName() { nameIsFor = nil }

    private static var address: IPv4? { LocalAddress.wifiIPv4().flatMap { IPv4($0) } }

    /// Opens a match with a new number, with or without Wi-Fi: that may come later.
    private func prepareHost() {
        isHost = true
        joinedCode = nil
        notice = nil
        hostCode = nil
        let matchId = JoinCode.randomMatchId()
        hosting = duel.host(matchId: matchId, name: playerName).map { (port: $0, matchId: matchId) }
        hostFailed = hosting == nil
        refreshHostCode()
    }

    /// Every 2 s in the lobby: the phone may have changed networks (PLAN.md §10.8).
    func refreshHostCode() {
        guard isHost, let hosting else { return }
        let address = Self.address
        let code = address.flatMap { JoinCode(host: $0, port: hosting.port, matchId: hosting.matchId) }
        guard code != hostCode else { return }
        if let address { LocalNetwork.ask(from: address) }
        hostCode = code
        Log.message("host_code", code?.text ?? "no address")
    }

    private func prepareJoin() {
        isHost = false
        hosting = nil
        hostCode = nil
        joinedCode = nil
        scanMessage = nil
        notice = nil
        lastRejectedCode = ""
        // iOS asks now, and not in the middle of joining.
        if let address = Self.address { LocalNetwork.ask(from: address) }
    }

    /// Back into the match the connection was lost to, without scanning.
    func rejoin() {
        guard screen == .menu, !inTransition, let code = joinedCode else { return }
        notice = nil
        duel.join(code, name: playerName)
        send(.tapRejoin)
    }

    private func handleScanned(_ payloads: [String]) {
        guard screen == .join, !inTransition, joinedCode == nil else { return }
        var rejection: (text: String, message: String)?
        for payload in payloads {
            do throws(JoinCodeError) {
                let code = try JoinCode.parse(payload)
                joinedCode = code
                Log.message("join_code_scanned", code.text)
                duel.join(code, name: playerName)
                send(.codeScanned)
                return
            } catch {
                switch error {
                case .notOurs:
                    rejection = rejection ?? (payload, "NOT AN OUTLAW DUELS CODE")
                case .unsupportedVersion:
                    rejection = (payload, "MADE BY A NEWER VERSION — UPDATE THE APP")
                case .malformed:
                    rejection = (payload, "THAT CODE IS DAMAGED — TRY AGAIN")
                }
            }
        }
        guard let rejection, rejection.text != lastRejectedCode || scanMessage == nil else { return }
        lastRejectedCode = rejection.text
        scanMessage = rejection.message
        Log.message("join_code_rejected", String(rejection.text.prefix(60)))
        scanMessageTask?.cancel()
        scanMessageTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            self?.scanMessage = nil
        }
    }

    // MARK: Camera start (GUI.md §6 dusk: first frame or 1500 ms)

    /// Asks for the camera the first time; a refusal, now or earlier, shows `cameraDenied`
    /// instead of a black picture (PLAN.md §1B.9).
    private func startCameraIfAllowed() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            startCamera()
        case .notDetermined:
            Task { [weak self] in
                let allowed = await AVCaptureDevice.requestAccess(for: .video)
                guard let self else { return }
                if allowed {
                    self.startCamera()
                } else {
                    Log.message("camera_refused", "asked")
                    self.send(.cameraRefused)
                }
            }
        default:
            Log.message("camera_refused", "settings")
            send(.cameraRefused)
        }
    }

    /// Open Settings on the camera-refused screen: the app's own page there.
    func openAppSettings() {
        audio.play(.uiTap)
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    private func startCamera() {
        gun.reset()
        gun.refill()
        vitals.restore()
        cameraActive = true
        Log.event("camera_start")
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            self?.send(.cameraReady)
        }
    }

    func cameraFrameArrived() {
        Log.event("camera_first_frame")
        send(.cameraReady)
    }

    // MARK: Launch (GUI.md §6)

    func startLaunch() {
        guard !launchStarted else { return }
        launchStarted = true
        Log.event("launch_start")
        let scale = max(0.1, dev.tuning.uiLaunchMs / 1600)

        if reduceMotion {
            instantly {
                launchRise = 0
                skylineRisePt = 0
                wordmarkShown = true
                captionShown = true
                contentOpacity = 0
            }
            withAnimation(.linear(duration: 0.3)) { contentOpacity = 1 }
        } else {
            let rise = Animation.timingCurve(0.16, 1, 0.3, 1, duration: 1.0 * scale)
            withAnimation(rise) {
                launchRise = 0
                skylineRisePt = 0
            }
            withAnimation(.timingCurve(0.16, 1, 0.3, 1, duration: 0.7 * scale).delay(0.6 * scale)) {
                wordmarkShown = true
            }
            withAnimation(.easeOut(duration: 0.4 * scale).delay(1.2 * scale)) {
                captionShown = true
            }
        }

        launchTask = Task { [weak self] in
            await AppModel.pause(100 * scale)
            guard let self, !Task.isCancelled else { return }
            self.playSting()
            await AppModel.pause(1500 * scale + 400)
            guard !Task.isCancelled else { return }
            self.send(.launchFinished)
        }
    }

    /// A tap on the launch screen: jump to the end state and go to the menu.
    func skipLaunch() {
        guard screen == .launch, !inTransition else { return }
        launchTask?.cancel()
        playSting()
        instantly {
            launchRise = 0
            skylineRisePt = 0
            wordmarkShown = true
            captionShown = true
        }
        send(.launchFinished)
    }

    private func playSting() {
        guard !stingPlayed else { return }
        stingPlayed = true
        audio.play(.stingLaunch)
    }

    // MARK: Transitions

    private func run(_ step: FlowStep, from: Screen) async {
        let fields = ["from": Double(from.rawValue), "to": Double(step.to.rawValue), "kind": Double(step.kind.rawValue)]
        Log.event("transition_start", fields)
        switch step.kind {
        case .sunSlide: await slide(to: step.to, back: false)
        case .sunSlideBack: await slide(to: step.to, back: true)
        case .dusk: await dusk(to: step.to)
        case .dawn: await dawn(to: step.to)
        case .scrimIn: await crossfade(to: step.to, outMs: 100, inMs: 200)
        case .scrimOut: await crossfade(to: step.to, outMs: 150, inMs: 150)
        case .cut, .none: instantly { setScreen(step.to) }
        }
        Log.event("transition_end", fields)
        if step.to == .menu { Log.event("menu_shown") }
    }

    private func setScreen(_ to: Screen) {
        previousScreen = screen
        screen = to
        if previousScreen == .menu { notice = nil }
        gun.weaponsLive = (to == .match)
        updateGame(from: previousScreen, to: to)
        switch to {
        case .join: gun.pipeline.setMode(.scan)
        case .sync, .pause, .settings, .dead, .results, .cameraDenied, .safety:
            // Nobody can shoot here (PLAN.md §10.8).
            gun.pipeline.setMode(.idle)
            gun.reset()
        default: gun.pipeline.setMode(.play)
        }
    }

    private func applySky(for s: Screen) {
        if let pose = sunPose(for: s) { sun = pose }
        gunOpacity = (s == .launch || s == .menu) ? 1 : 0
        skylineOpacity = hasSkyline(s) ? 1 : 0
        launchRise = 0
        skylineRisePt = 0
    }

    /// Menu-to-menu: old content fades up and out, the sun slides, new content fades in.
    private func slide(to: Screen, back: Bool) async {
        let t = dev.tuning
        if !to.isCameraScreen, cameraActive { cameraActive = false }   // Back while the camera was starting

        if reduceMotion {
            withAnimation(.linear(duration: 0.1)) { contentOpacity = 0 }
            await Self.pause(100)
            instantly {
                setScreen(to)
                applySky(for: to)
                revealed = true
                contentOffset = 0
            }
            withAnimation(.linear(duration: 0.1)) { contentOpacity = 1 }
            await Self.pause(100)
            return
        }

        let direction: CGFloat = back ? 1 : -1
        withAnimation(.timingCurve(0.4, 0, 1, 1, duration: t.uiFadeOutMs / 1000)) {
            contentOpacity = 0
            contentOffset = 8 * direction
        }
        withAnimation(.spring(response: t.uiTransitionMs / 1000, dampingFraction: 0.86)) {
            applySky(for: to)
        }
        await Self.pause(t.uiFadeOutMs)
        instantly {
            setScreen(to)
            revealDirection = -direction
            revealed = false
            contentOpacity = 1
            contentOffset = 0
        }
        await Self.pause(20)
        revealed = true   // each piece animates itself (`Reveal`)
        await Self.pause(max(0, t.uiTransitionMs - t.uiFadeOutMs - 20))
    }

    /// Sky to camera: the sun sets behind the skyline, the skyline drops, the sky fades.
    private func dusk(to: Screen) async {
        let ms = reduceMotion ? 300 : dev.tuning.uiDuskMs
        withAnimation(.easeInOut(duration: ms / 1000)) {
            if !reduceMotion { sunSet = true }
            skyOpacity = 0
            contentOpacity = 0
        }
        await Self.pause(ms)
        instantly {
            setScreen(to)
            revealed = true
            contentOffset = 0
            sunSet = true
        }
        withAnimation(.easeOut(duration: 0.15)) { contentOpacity = 1 }
    }

    /// Camera to sky: the reverse of dusk; the camera stops when it ends.
    private func dawn(to: Screen) async {
        let ms = reduceMotion ? 300 : dev.tuning.uiDuskMs
        withAnimation(.easeOut(duration: 0.15)) { contentOpacity = 0 }
        instantly {
            applySky(for: to)
            if reduceMotion { sunSet = false }
        }
        await Self.pause(20)
        withAnimation(.easeInOut(duration: ms / 1000)) {
            sunSet = false
            skyOpacity = 1
        }
        await Self.pause(150)
        instantly {
            setScreen(to)
            revealDirection = 1
            revealed = false
            contentOpacity = 1
            contentOffset = 0
        }
        await Self.pause(20)
        revealed = true
        await Self.pause(max(0, ms - 190))
        cameraActive = false
        gun.reset()
    }

    /// Scrims and other content-only changes over the camera.
    private func crossfade(to: Screen, outMs: Double, inMs: Double) async {
        withAnimation(.easeIn(duration: outMs / 1000)) { contentOpacity = 0 }
        await Self.pause(outMs)
        instantly {
            setScreen(to)
            revealed = true
        }
        withAnimation(.easeOut(duration: inMs / 1000)) { contentOpacity = 1 }
        await Self.pause(inMs)
    }

    // MARK: Helpers

    private func instantly(_ body: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, body)
    }

    private static func pause(_ ms: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(max(0, ms) * 1_000_000))
    }
}
