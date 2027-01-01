import Core
import SwiftUI

/// What changes with every hand result, up to 60 times a second. Apart from the rest, so only
/// the few small views that show it are redrawn that often (PLAN.md §10.8).
@MainActor
final class GunLive: ObservableObject {
    struct Frame: Equatable {
        /// Smoothed index fingertip, viewport units (origin bottom-left), or nil when no hand.
        var aim: Vec2?
        var triggerTravel: Float = 0
        /// Only while details are wanted: the 21 hand points and the shape measures of
        /// PLAN.md §7.2, for tuning on the device.
        var hand: [Vec2] = []
        var measures: GunMeasures?
        /// docs/AIM_AND_VISUALS.md §2: the filtered fingertip, for the aim line (finger aim only).
        var fingertip: Vec2?
        /// The crosshair's landing point is off screen: `aim` is clamped to the edge.
        var aimOffscreen = false
        /// Which ray the crosshair follows.
        var source: AimSource = .sight
        /// AIM CHECK runs: no crosshair, so the player points by feel (§2.7).
        var hideCrosshair = false
        /// The hand dropped out for a moment: `aim` is held from the last hand frame (§4.4).
        var coasting = false
    }

    @Published fileprivate(set) var frame = Frame()
    /// Tracker results per second and what each cost, over the last second.
    @Published fileprivate(set) var rateHz = 0.0
    @Published fileprivate(set) var costMs = 0.0
    /// The last hand result came from MediaPipe (3D), not Vision (2D).
    @Published fileprivate(set) var isMediaPipe = false
    /// MediaPipe was wanted but could not start (the log says why: `mp_start_failed`).
    @Published fileprivate(set) var mediaPipeFailed = false
    /// Hand dropouts (80 ms to 1 s without a hand) in the last 5 s (§4.4).
    @Published fileprivate(set) var dropouts = 0
}

/// The finger gun on the device: takes hand samples from a `HandTracker`, smooths the
/// fingertip (PLAN.md §5.1), runs the trigger state machine (§7.3) and the magazine
/// (§1A.3), and publishes what the HUD draws. Also holds the people the camera sees.
@MainActor
final class FingerGunModel: ObservableObject {
    let live = GunLive()
    /// The debug readout is on.
    var wantsDetails = false
    private(set) var isHandVisible = false
    @Published private(set) var gunState: GunState = .none
    @Published private(set) var rounds: Int
    /// Where the last shot was aimed (lookback point) and its running number; drives the effects.
    @Published private(set) var lastShotAim = Vec2(0.5, 0.5)
    /// Where the index fingertip was when the last shot left (the raw point, not the aim):
    /// the muzzle flash is drawn here (docs/AIM_AND_VISUALS.md §5).
    @Published private(set) var lastShotMuzzle = Vec2(0.5, 0.5)
    /// The index finger's direction on screen at that shot (knuckle to tip, viewport units,
    /// not normalised; zero when unknown). The flash points along it.
    @Published private(set) var lastShotMuzzleDir = Vec2(0, 0)
    /// Running number of dry fires; a change shakes the pip row.
    @Published private(set) var dryCount = 0
    @Published private(set) var shotCount = 0
    /// People seen by the body detector, anchors in viewport units.
    @Published private(set) var sightings: [PlayerSighting] = []
    /// What to tell a stuck player, or nil (docs/FEEL.md §5).
    @Published private(set) var hint: GunHint?
    /// From the first pulled camera frame to the shot leaving, ms (docs/FEEL.md §2.1).
    @Published private(set) var lastLatencyMs = 0.0

    /// Called with the aimed point (viewport units) of every shot that leaves, and, when
    /// `Tuning.aimRoomSpace` is on, the room-space shot ray of PLAN.md §1B.2 (local frame).
    /// Last, when it was aimed (`ARFrame.timestamp`): a moving target counts where it was then.
    var onShotFired: ((_ aim: Vec2, _ ray: Ray?, _ aimedAtSec: Double) -> Void)?

    /// Shots count only while this is true (the match screen; not the countdown or pause).
    var weaponsLive = false {
        didSet {
            guard weaponsLive != oldValue else { return }
            hints.restart(shots: shotCount)
            hint = nil
        }
    }

    let pipeline = VisionPipeline()
    let magazineSize: Int

    private let audio: AudioPlayer
    private let haptics: HapticsPlayer
    private let currentTuning: @MainActor () -> Tuning
    private var appliedTuning: Tuning
    private var trigger: GunTrigger
    private var magazine: Magazine
    private var hints = HintEngine()
    private var handHz = 30.0
    private var lastPerfLog = 0.0
    private var filter: KalmanCv2D
    /// Room-space aim (PLAN.md §1B.2); used when `Tuning.aimRoomSpace` is on, and always for
    /// the finger ray (docs/AIM_AND_VISUALS.md §2).
    private var roomAim: RoomAimFilter
    private var aimSelector = AimSourceSelector()
    private var landing = LandingTracker()
    /// §4.4: the crosshair stays up through short dropouts; the dropouts are counted.
    private var coast = AimCoast()
    private var gapMeter = HandGapMeter()

    /// The game objects the crosshair can land on (§2.4), from the mode that is running.
    var aimTargets: (@MainActor () -> (discs: [TargetDisc], spheres: [TargetSphere]))?
    /// An ARKit raycast against real surfaces along a ray (§2.4); nil when it found none.
    var surfaceCast: (@MainActor (Ray) -> SurfaceHit?)?
    /// The camera zoom of docs/AIM_AND_VISUALS.md §6, for keeping the crosshair on screen.
    var zoom: Float = 1

    // MARK: Aim correction (docs/AIM_AND_VISUALS.md §2.7)

    static let aimCalibrationKey = "aimCalibration"
    /// The player's AIM CHECK result, applied to every aim direction; nil for none.
    @Published private(set) var aimCalibration: AimCalibration? = FingerGunModel.loadAimCalibration()
    /// While AIM CHECK runs the correction is off and the crosshair hidden.
    var aimCheckActive = false

    private static func loadAimCalibration() -> AimCalibration? {
        guard let data = UserDefaults.standard.data(forKey: aimCalibrationKey) else { return nil }
        return try? JSONDecoder().decode(AimCalibration.self, from: data)
    }

    func setAimCalibration(_ calibration: AimCalibration?) {
        aimCalibration = calibration
        if let calibration, let data = try? JSONEncoder().encode(calibration) {
            UserDefaults.standard.set(data, forKey: Self.aimCalibrationKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.aimCalibrationKey)
        }
    }
    private var lastHandTime: Double?
    private var lastSightingTime = 0.0
    private var lastReloadTime = -Double.infinity
    /// The reload sound ends with the hammer; a cock within its 0.5 s would double it.
    private static let reloadSoundSec = 0.5
    private var rateWindowStart = 0.0
    private var rateCount = 0

    /// `tuning` is read on every hand result, so a change in `tools/tuning.json` takes
    /// effect without a rebuild.
    init(audio: AudioPlayer, haptics: HapticsPlayer, tuning currentTuning: @escaping @MainActor () -> Tuning) {
        self.audio = audio
        self.haptics = haptics
        self.currentTuning = currentTuning
        let tuning = currentTuning()
        appliedTuning = tuning
        triggerCalibration = Self.loadTriggerCalibration()
        trigger = GunTrigger(config: GunTriggerConfig(tuning: tuning))
        magazineSize = tuning.gunMagSize
        magazine = Magazine(size: tuning.gunMagSize)
        rounds = magazine.rounds
        filter = KalmanCv2D(
            sigmaZ: tuning.fingertipSigmaZ, sigmaA: tuning.fingertipSigmaA, v0: 1,
            gateSigma: tuning.gateSigma, gateMaxSkips: tuning.gateMaxSkips)
        roomAim = RoomAimFilter(config: Self.roomAimConfig(tuning))
        landing = LandingTracker(tuning: tuning)

        trigger.config = triggerConfig(for: tuning)
        applyPipelineTuning(tuning)
        let hands: any HandTracker = pipeline
        hands.setHandHandler { [weak self] sample, time in
            Task { @MainActor in self?.handleHand(sample, time: time) }
        }
        pipeline.setBodyHandler { [weak self] sightings, time in
            Task { @MainActor in self?.handleBodies(sightings, time: time) }
        }
    }

    /// Called when the camera stops: forget the hand, keep the magazine.
    func reset() {
        live.frame = GunLive.Frame()
        isHandVisible = false
        gunState = .none
        sightings = []
        trigger = GunTrigger(config: GunTriggerConfig(tuning: appliedTuning))
        filter.reset()
        roomAim.reset()
        coast.reset()
        lastHandTime = nil
        updateHandRate(at: nil)
    }

    private static var heat: Heat {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: .nominal
        case .fair: .fair
        case .serious: .serious
        case .critical: .critical
        @unknown default: .serious
        }
    }

    /// `at`: the time of the newest camera frame looked at; nil = just started.
    private func updateHandRate(at time: Double?) {
        let since = time.map { now in lastHandTime.map { now - $0 } ?? .infinity } ?? 0
        let wanted = HandRate.hz(
            gunIsUp: gunState != .none, sinceHandSec: since, heat: Self.heat, full: appliedTuning.handFullRateWhenArmed)
        guard wanted != handHz else { return }
        handHz = wanted
        pipeline.setHandRate(wanted)
    }

    private func updateReadings(at time: Double) {
        guard time - rateWindowStart >= 1 else { return }
        live.rateHz = Double(rateCount) / (time - rateWindowStart)
        live.costMs = pipeline.takeHandCostMs() ?? 0
        let mediaPipe = pipeline.handTrackerIsMediaPipe()
        if live.isMediaPipe != mediaPipe { live.isMediaPipe = mediaPipe }
        let failed = pipeline.mediaPipeFailed()
        if live.mediaPipeFailed != failed { live.mediaPipeFailed = failed }
        rateWindowStart = time
        rateCount = 0
        guard time - lastPerfLog >= 5 else { return }
        lastPerfLog = time
        let dropouts = gapMeter.takeCount()
        if live.dropouts != dropouts { live.dropouts = dropouts }
        Log.event("perf", [
            "handHz": live.rateHz, "handMs": live.costMs, "wantedHz": handHz, "heat": Double(Self.heat.rawValue),
            "mp": live.isMediaPipe ? 1 : 0, "gaps": Double(dropouts),
        ])
    }

    func refill() {
        _ = magazine.reload()
        rounds = magazine.rounds
    }

    private func applyPipelineTuning(_ tuning: Tuning) {
        pipeline.setHandMinConfidence(Float(tuning.handJointMinConf))
        pipeline.setBodyEnabled(tuning.bodyPoseInPractice)
        pipeline.setHandTracker(
            mediaPipe: tuning.handTracker == 1,
            settings: MediaPipeHands.Settings(
                gpu: tuning.handMpGpu, minDetect: Float(tuning.handMpMinDetect),
                minPresence: Float(tuning.handMpMinPresence), minTracking: Float(tuning.handMpMinTracking)))
    }

    // MARK: Trigger calibration (docs/AIM_AND_VISUALS.md §3.2 #2)

    static let triggerCalibrationKey = "triggerCalibration"
    /// The player's own trigger values, or nil for the plan's fixed thresholds.
    @Published private(set) var triggerCalibration: TriggerCalibration?
    /// While calibrating: the phase, how far the hold is and how many drops are done.
    @Published private(set) var calibrating: (phase: TriggerCalibrator.Phase, hold: Double, drops: Int)?
    private var calibrator: TriggerCalibrator?

    /// The last hand result had 2D points only (Apple Vision): the trigger then uses Vision's
    /// own thresholds and calibration (docs/AIM_AND_VISUALS.md §3.2 #7).
    private var flatHands = false

    private func triggerConfig(for tuning: Tuning) -> GunTriggerConfig {
        let base = GunTriggerConfig(tuning: tuning, flat: flatHands)
        guard let calibration = triggerCalibration, calibration.fits(flat: flatHands) else { return base }
        return calibration.apply(to: base)
    }

    private static func loadTriggerCalibration() -> TriggerCalibration? {
        guard let data = UserDefaults.standard.data(forKey: triggerCalibrationKey) else { return nil }
        return try? JSONDecoder().decode(TriggerCalibration.self, from: data)
    }

    /// Hold the gun cocked, then drop the thumb three times; no shots fire meanwhile.
    func startTriggerCalibration() {
        calibrator = TriggerCalibrator()
        calibrating = (.hold, 0, 0)
        Log.event("trigger_cal_start")
    }

    func cancelTriggerCalibration() {
        calibrator = nil
        calibrating = nil
    }

    /// Back to the fixed thresholds of the plan.
    func clearTriggerCalibration() {
        UserDefaults.standard.removeObject(forKey: Self.triggerCalibrationKey)
        triggerCalibration = nil
        trigger.config = triggerConfig(for: appliedTuning)
        Log.event("trigger_cal_cleared")
    }

    private func feedCalibrator(_ measures: GunMeasures?, time: Double) {
        guard var running = calibrator else { return }
        running.update(measures, nowSec: time)
        calibrator = running
        let state = (running.phase, running.holdProgress, running.dropsDone)
        if calibrating.map({ $0.phase != state.0 || abs($0.hold - state.1) > 0.04 || $0.drops != state.2 }) ?? true {
            calibrating = state
        }
        switch running.phase {
        case .done:
            if var result = running.result {
                result.flat = flatHands
                triggerCalibration = result
                if let data = try? JSONEncoder().encode(result) {
                    UserDefaults.standard.set(data, forKey: Self.triggerCalibrationKey)
                }
                trigger.config = triggerConfig(for: appliedTuning)
                audio.play(.cock)
                Log.event("trigger_cal_done", [
                    "cocked": Double(result.cocked), "pulled": Double(result.pulled),
                    "pull": Double(result.pull), "reset": Double(result.reset),
                ])
            }
            calibrator = nil
        case .failed:
            audio.play(.dry)
            Log.event("trigger_cal_failed")
            calibrator = nil
        case .hold, .drops, .inDrop:
            break
        }
    }

    private func applyTuningIfChanged() {
        let tuning = currentTuning()
        guard tuning != appliedTuning else { return }
        appliedTuning = tuning
        trigger.config = triggerConfig(for: tuning)
        applyPipelineTuning(tuning)
        if !tuning.bodyPoseInPractice { sightings = [] }
        filter.setNoise(
            sigmaZ: tuning.fingertipSigmaZ, sigmaA: tuning.fingertipSigmaA,
            gateSigma: tuning.gateSigma, gateMaxSkips: tuning.gateMaxSkips)
        roomAim.setConfig(Self.roomAimConfig(tuning))
        landing.fallbackM = LandingTracker(tuning: tuning).fallbackM
        landing.rangeHoldSec = LandingTracker(tuning: tuning).rangeHoldSec
        coast.holdSec = tuning.aimCoastMs / 1000
        if !Self.usesRoomAim(tuning) { roomAim.reset() }
        if tuning.aimStyle != 1 { aimSelector.reset() }
    }

    /// The finger ray (§2) always aims in room space; the sight ray only with `aimRoomSpace`.
    private static func usesRoomAim(_ tuning: Tuning) -> Bool {
        tuning.aimStyle == 1 || tuning.aimRoomSpace
    }

    private static func roomAimConfig(_ tuning: Tuning) -> RoomAimConfig {
        tuning.aimStyle == 1 ? .finger(tuning: tuning) : RoomAimConfig(tuning: tuning)
    }

    /// docs/AIM_AND_VISUALS.md §2: the finger ray when it is good, else the sight ray, filtered
    /// in room space; returns the crosshair (where the ray lands, projected with this frame's
    /// pose) and whether it had to be clamped to the screen edge.
    private func fingerAim(
        _ sample: HandPoseSample, fingertip: Vec2, camera: PortraitCamera, time: Double, trigger: Float
    ) -> (crosshair: Vec2?, offscreen: Bool) {
        let pose = sample.worldFromCamera
        // Vision's 2D stand-in has z = 0 everywhere: no finger ray from it.
        let has3D = sample.worldM.contains { abs($0.z) > 1e-5 }
        let solution = has3D ? FingerRay.solve(sample, camera: camera, config: FingerRayConfig(tuning: appliedTuning)) : nil
        let source = aimSelector.update(fingerQuality: solution?.quality, nowSec: time)
        var direction = pose.rotation.rotate(camera.cameraRay(viewport: fingertip))
        var origin: Vec3?
        if source == .finger, let solution {
            let ray = solution.ray(cameraPose: pose)
            direction = ray.direction
            origin = ray.origin
        }
        direction = aimSelector.blend(direction, nowSec: time)
        if let calibration = aimCalibration, !aimCheckActive {
            direction = calibration.apply(to: direction, cameraYawRad: pose.forward.yaw)
        }
        let aim = roomAim.update(direction: direction, cameraPose: pose, timeSec: time, trigger: trigger, origin: origin)
        lastAimSource = source

        let ray = aim.ray
        if landing.wantsCast(nowSec: time), let cast = surfaceCast {
            landing.castDone(cast(ray), nowSec: time)
        }
        let targets = aimTargets?() ?? (discs: [], spheres: [])
        let point = landing.landing(ray, discs: targets.discs, spheres: targets.spheres, nowSec: time).point
        let inCamera = pose.rotation.conjugate.rotate(point - pose.position)
        guard let projected = camera.viewport(cameraDirection: inCamera) else { return (nil, true) }
        // Clamped on the screen as drawn, zoom included (§6).
        let clamped = ViewportZoom.clampOnScreen(projected, zoom: zoom, margin: 0.03)
        return (clamped.point, clamped.moved)
    }

    private var lastAimSource: AimSource = .sight

    private func handleHand(_ sample: HandPoseSample?, time: Double) {
        applyTuningIfChanged()
        // Results can arrive out of order across the main-actor hop; drop stale ones.
        if let last = lastHandTime, sample != nil, time <= last { return }

        var filtered: Vec2?
        var fingertipShown: Vec2?
        var offscreen = false
        var rawTip: Vec2?
        var fingerDir = Vec2(0, 0)
        if let sample {
            let flat = !sample.worldM.contains { abs($0.z) > 1e-5 }
            if flat != flatHands {
                flatHands = flat
                trigger.config = triggerConfig(for: appliedTuning)
                Log.event("hand_points", ["flat": flat ? 1 : 0])
            }
        }
        if let sample, sample.viewport.count == HandLandmark.count {
            let fingertip = sample.viewport[HandLandmark.indexTip]
            rawTip = fingertip
            fingerDir = fingertip - sample.viewport[HandLandmark.indexMcp]
            filtered = filter.update(fingertip, at: time)
            fingertipShown = filtered
            if appliedTuning.aimStyle == 1, let camera = roomCamera() {
                let trigger = GunGesture.measure(sample)?.trigger ?? 0
                let aim = fingerAim(sample, fingertip: fingertip, camera: camera, time: time, trigger: trigger)
                if let crosshair = aim.crosshair { filtered = crosshair }
                offscreen = aim.offscreen
            } else if appliedTuning.aimRoomSpace, let camera = roomCamera() {
                let trigger = GunGesture.measure(sample)?.trigger ?? 0
                roomAim.update(
                    fingertip: fingertip, camera: camera, cameraPose: sample.worldFromCamera,
                    timeSec: time, trigger: trigger)
                // The reticle: the filtered room direction projected with this frame's pose.
                if let reticle = roomAim.reticleViewport(at: time, currentPose: sample.worldFromCamera, camera: camera) {
                    filtered = reticle
                }
            }
            lastHandTime = time
            rateCount += 1
            coast.seen(aim: filtered, fingertip: fingertipShown, timeSec: time)
        }
        var coasting = false
        if sample == nil, let held = coast.hold(nowSec: time) {
            filtered = held.aim
            fingertipShown = held.fingertip
            coasting = true
        }
        if let gap = gapMeter.update(handSeen: sample != nil, nowSec: time) {
            Log.event("hand_gap", ["ms": gap * 1000, "cocked": gunState == .cocked ? 1 : 0])
        }
        isHandVisible = sample != nil
        updateReadings(at: time)

        let snapshot = trigger.update(sample, nowSec: time, aim: filtered)
        if calibrator != nil { feedCalibrator(snapshot.measures, time: time) }
        let isCalibrating = calibrator != nil || calibrating.map { $0.phase != .done && $0.phase != .failed } == true

        for event in snapshot.events where event == .shot && !isCalibrating {
            let aimed = snapshot.shotAim ?? filtered ?? Vec2(0.5, 0.5)
            let room = Self.usesRoomAim(appliedTuning) ? roomAim.lookbackSample(nowSec: time) : nil
            fire(
                at: aimed, muzzle: rawTip ?? filtered ?? aimed, muzzleDir: fingerDir, ray: room?.ray,
                aimedAt: room?.timeSec ?? snapshot.shotAimSec ?? time, snapshot: snapshot)
        }
        if weaponsLive { logNotes(snapshot) }
        if weaponsLive, snapshot.events.contains(.cock), time - lastReloadTime >= Self.reloadSoundSec {
            audio.play(.cock)
        }
        if snapshot.handAbsent {
            filter.reset()
            roomAim.reset()
            coast.reset()
            aimSelector.reset()
            landing.reset()
            if magazine.reload() {
                rounds = magazine.rounds
                lastReloadTime = time
                audio.play(.reload)
                Log.event("reload")
            }
        }

        var frame = GunLive.Frame(aim: filtered, triggerTravel: snapshot.triggerTravel)
        if appliedTuning.aimStyle == 1, appliedTuning.aimLine { frame.fingertip = fingertipShown }
        frame.aimOffscreen = offscreen
        frame.coasting = coasting
        frame.hideCrosshair = aimCheckActive
        frame.source = appliedTuning.aimStyle == 1 ? lastAimSource : .sight
        if wantsDetails {
            frame.hand = sample?.viewport ?? []
            frame.measures = snapshot.measures
        }
        if frame != live.frame { live.frame = frame }
        if gunState != snapshot.state { gunState = snapshot.state }
        updateHandRate(at: time)
        if weaponsLive {
            let next = hints.update(
                nowSec: time, handVisible: !snapshot.handAbsent, state: snapshot.state,
                rounds: magazine.rounds, shots: shotCount)
            if next != hint { hint = next }
        }
    }

    /// The camera model of the newest frame, for the room-space aim; nil before the first.
    private func roomCamera() -> PortraitCamera? {
        guard let camera = pipeline.currentCamera() else { return nil }
        return PortraitCamera(camera: camera, viewAspect: pipeline.currentViewAspect())
    }

    /// docs/AIM_AND_VISUALS.md §3.2 #5: why a thumb drop did not fire, in the log.
    private func logNotes(_ snapshot: GunSnapshot) {
        for note in snapshot.notes {
            switch note {
            case .nearPull:
                Log.event("near_pull", [
                    "trigger": Double(snapshot.measures?.trigger ?? -1),
                    "lowest": Double(trigger.lowestSinceCock.isFinite ? trigger.lowestSinceCock : -1),
                    "pull": Double(trigger.config.triggerPull),
                ])
            case .lostCockedShape:
                Log.event("lost_cocked", ["reason": 0])
            case .lostCockedHand:
                Log.event("lost_cocked", ["reason": 1])
            case .rejectedRun:
                Log.event("rejected_run", ["frames": Double(trigger.config.rejectRunFrames)])
            }
        }
    }

    private func fire(
        at point: Vec2, muzzle: Vec2, muzzleDir: Vec2, ray: Ray?, aimedAt: Double, snapshot: GunSnapshot
    ) {
        guard weaponsLive else { return }
        switch magazine.fire() {
        case .fired(let remaining):
            rounds = remaining
            lastShotAim = point
            lastShotMuzzle = muzzle
            lastShotMuzzleDir = muzzleDir
            shotCount += 1
            audio.play(.shot)
            haptics.shot()
            onShotFired?(point, ray, aimedAt)
            var fields: [String: Double] = [
                "x": Double(point.x), "y": Double(point.y), "rounds": Double(remaining), "room": ray == nil ? 0 : 1,
                "deep": snapshot.deepPullShot ? 1 : 0,
            ]
            if let rule = snapshot.shotRule { fields["rule"] = Double(rule.rawValue) }
            if let start = snapshot.pullStartSec {
                lastLatencyMs = (ProcessInfo.processInfo.systemUptime - start) * 1000
                fields["latMs"] = lastLatencyMs
            }
            if let m = snapshot.measures {
                fields["trigger"] = Double(m.trigger)
                fields["straight"] = Double(m.straight)
                fields["curl"] = Double(m.curl)
            }
            Log.event("shot", fields)
        case .dry:
            audio.play(.dry)
            haptics.dry()
            dryCount += 1
            Log.event("dry")
        }
    }

    private func handleBodies(_ found: [PlayerSighting], time: Double) {
        guard time >= lastSightingTime else { return }
        lastSightingTime = time
        if found != sightings { sightings = found }
    }
}
