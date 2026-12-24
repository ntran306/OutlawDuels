import Core
import SwiftUI

/// The finger gun on the device: takes hand samples from a `HandTracker`, smooths the
/// fingertip (PLAN.md §5.1), runs the trigger state machine (§7.3) and the magazine
/// (§1A.3), and publishes what the HUD draws. Also holds the people the camera sees.
@MainActor
final class FingerGunModel: ObservableObject {
    /// 21 hand points in viewport units (origin bottom-left), or empty when no hand.
    @Published private(set) var hand: [Vec2] = []
    /// Smoothed index fingertip, viewport units, or nil when no hand.
    @Published private(set) var aim: Vec2?
    @Published private(set) var gunState: GunState = .none
    @Published private(set) var triggerTravel: Float = 0
    /// Shape measures of the latest frame (PLAN.md §7.2), for tuning on the device.
    @Published private(set) var measures: GunMeasures?
    @Published private(set) var rounds: Int
    /// Where the last shot was aimed (lookback point) and its running number; drives the effects.
    @Published private(set) var lastShotAim = Vec2(0.5, 0.5)
    /// Where the finger was when the last shot left; the muzzle flash is drawn here.
    @Published private(set) var lastShotMuzzle = Vec2(0.5, 0.5)
    /// Running number of dry fires; a change shakes the pip row.
    @Published private(set) var dryCount = 0
    @Published private(set) var shotCount = 0
    /// People seen by the body detector, anchors in viewport units.
    @Published private(set) var sightings: [PlayerSighting] = []
    /// What to tell a stuck player, or nil (docs/FEEL.md §5).
    @Published private(set) var hint: GunHint?
    /// From the first pulled camera frame to the shot leaving, ms (docs/FEEL.md §2.1).
    @Published private(set) var lastLatencyMs = 0.0
    /// Tracker results per second, measured over the last second.
    @Published private(set) var handRateHz = 0.0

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
    private var fullRate = false
    private var filter: KalmanCv2D
    /// Room-space aim (PLAN.md §1B.2); used when `Tuning.aimRoomSpace` is on.
    private var roomAim: RoomAimFilter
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
        trigger = GunTrigger(config: GunTriggerConfig(tuning: tuning))
        magazineSize = tuning.gunMagSize
        magazine = Magazine(size: tuning.gunMagSize)
        rounds = magazine.rounds
        filter = KalmanCv2D(
            sigmaZ: tuning.fingertipSigmaZ, sigmaA: tuning.fingertipSigmaA, v0: 1,
            gateSigma: tuning.gateSigma, gateMaxSkips: tuning.gateMaxSkips)
        roomAim = RoomAimFilter(config: RoomAimConfig(tuning: tuning))

        pipeline.setHandMinConfidence(Float(tuning.handJointMinConf))
        pipeline.setBodyEnabled(tuning.bodyPoseInPractice)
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
        hand = []
        aim = nil
        gunState = .none
        triggerTravel = 0
        measures = nil
        sightings = []
        trigger = GunTrigger(config: GunTriggerConfig(tuning: appliedTuning))
        filter.reset()
        roomAim.reset()
        lastHandTime = nil
        updateHandRate()
    }

    /// 60 Hz while the gun is up, 30 Hz otherwise or when the phone is hot (PLAN.md §1B.5).
    private func updateHandRate() {
        let thermal = ProcessInfo.processInfo.thermalState
        let cool = thermal == .nominal || thermal == .fair
        let wanted = gunState != .none && cool && appliedTuning.handFullRateWhenArmed
        guard wanted != fullRate else { return }
        fullRate = wanted
        pipeline.setHandFullRate(wanted)
    }

    func refill() {
        _ = magazine.reload()
        rounds = magazine.rounds
    }

    private func applyTuningIfChanged() {
        let tuning = currentTuning()
        guard tuning != appliedTuning else { return }
        appliedTuning = tuning
        trigger.config = GunTriggerConfig(tuning: tuning)
        pipeline.setHandMinConfidence(Float(tuning.handJointMinConf))
        pipeline.setBodyEnabled(tuning.bodyPoseInPractice)
        if !tuning.bodyPoseInPractice { sightings = [] }
        filter.setNoise(
            sigmaZ: tuning.fingertipSigmaZ, sigmaA: tuning.fingertipSigmaA,
            gateSigma: tuning.gateSigma, gateMaxSkips: tuning.gateMaxSkips)
        roomAim.setConfig(RoomAimConfig(tuning: tuning))
        if !tuning.aimRoomSpace { roomAim.reset() }
    }

    private func handleHand(_ sample: HandPoseSample?, time: Double) {
        applyTuningIfChanged()
        // Results can arrive out of order across the main-actor hop; drop stale ones.
        if let last = lastHandTime, sample != nil, time <= last { return }

        var filtered: Vec2?
        if let sample, sample.viewport.count == HandLandmark.count {
            let fingertip = sample.viewport[HandLandmark.indexTip]
            filtered = filter.update(fingertip, at: time)
            if appliedTuning.aimRoomSpace, let camera = roomCamera() {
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
        }
        if time - rateWindowStart >= 1 {
            handRateHz = Double(rateCount) / (time - rateWindowStart)
            rateWindowStart = time
            rateCount = 0
        }

        let snapshot = trigger.update(sample, nowSec: time, aim: filtered)

        for event in snapshot.events where event == .shot {
            let aimed = snapshot.shotAim ?? filtered ?? Vec2(0.5, 0.5)
            let room = appliedTuning.aimRoomSpace ? roomAim.lookbackSample(nowSec: time) : nil
            fire(
                at: aimed, muzzle: filtered ?? aimed, ray: room?.ray,
                aimedAt: room?.timeSec ?? snapshot.shotAimSec ?? time, snapshot: snapshot)
        }
        if weaponsLive, snapshot.events.contains(.cock), time - lastReloadTime >= Self.reloadSoundSec {
            audio.play(.cock)
        }
        if snapshot.handAbsent {
            filter.reset()
            roomAim.reset()
            if magazine.reload() {
                rounds = magazine.rounds
                lastReloadTime = time
                audio.play(.reload)
                Log.event("reload")
            }
        }

        hand = sample?.viewport ?? []
        aim = filtered
        if gunState != snapshot.state { gunState = snapshot.state }
        updateHandRate()
        if weaponsLive {
            let next = hints.update(
                nowSec: time, handVisible: !snapshot.handAbsent, state: snapshot.state,
                rounds: magazine.rounds, shots: shotCount)
            if next != hint { hint = next }
        }
        triggerTravel = snapshot.triggerTravel
        measures = snapshot.measures
    }

    /// The camera model of the newest frame, for the room-space aim; nil before the first.
    private func roomCamera() -> PortraitCamera? {
        guard let camera = pipeline.currentCamera() else { return nil }
        return PortraitCamera(camera: camera, viewAspect: pipeline.currentViewAspect())
    }

    private func fire(at point: Vec2, muzzle: Vec2, ray: Ray?, aimedAt: Double, snapshot: GunSnapshot) {
        guard weaponsLive else { return }
        switch magazine.fire() {
        case .fired(let remaining):
            rounds = remaining
            lastShotAim = point
            lastShotMuzzle = muzzle
            shotCount += 1
            audio.play(.shot)
            haptics.shot()
            onShotFired?(point, ray, aimedAt)
            var fields: [String: Double] = [
                "x": Double(point.x), "y": Double(point.y), "rounds": Double(remaining), "room": ray == nil ? 0 : 1,
            ]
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
