import Foundation

/// Aim filter in room space (PLAN.md §1B.2). The fingertip's screen point is turned into a
/// direction in the phone's local AR frame, using the camera pose of the frame it came
/// from, and that direction is filtered as (yaw, pitch) with `KalmanCv2D`. Phone shake
/// between hand results then does not move the aim, because the reticle is projected with
/// the camera pose of the moment it is drawn.

/// One filtered aim sample (PLAN.md §1B.2).
public struct AimSample: Sendable, Equatable {
    /// `ARFrame.timestamp` of the hand result, seconds since boot.
    public var timeSec: Double
    /// Camera pose of that frame; local frame, metres.
    public var cameraPose: Pose
    /// Filtered, unwrapped yaw (`atan2(-d.x, -d.z)`, §5), radians.
    public var yawRad: Float
    /// Filtered pitch (`asin(d.y)`), radians.
    public var pitchRad: Float
    /// §7.2 trigger measure at this sample.
    public var trigger: Float
    /// The filtered fingertip, local frame, metres, when the aim is the finger ray
    /// (docs/AIM_AND_VISUALS.md §2); nil for the sight ray.
    public var origin: Vec3?

    public init(timeSec: Double, cameraPose: Pose, yawRad: Float, pitchRad: Float, trigger: Float, origin: Vec3? = nil) {
        self.timeSec = timeSec
        self.cameraPose = cameraPose
        self.yawRad = yawRad
        self.pitchRad = pitchRad
        self.trigger = trigger
        self.origin = origin
    }

    /// Unit direction in the local frame.
    public var direction: Vec3 { AimAngles.direction(yawRad: yawRad, pitchRad: pitchRad) }

    /// The shot ray: from the fingertip for the finger ray, else from this sample's camera
    /// position (§1B.2).
    public var ray: Ray { Ray(origin: origin ?? cameraPose.position, direction: direction) }
}

public enum AimAngles {
    /// Inverse of `yaw = atan2(-d.x, -d.z)`, `pitch = asin(d.y)`.
    public static func direction(yawRad: Float, pitchRad: Float) -> Vec3 {
        let cy = Float(cos(Double(yawRad)))
        let sy = Float(sin(Double(yawRad)))
        let cp = Float(cos(Double(pitchRad)))
        let sp = Float(sin(Double(pitchRad)))
        return Vec3(-sy * cp, sp, -cy * cp)
    }

    /// Yaw and pitch of a direction (normalised first). Pitch is clamped to [-pi/2, pi/2].
    public static func angles(of d: Vec3) -> (yawRad: Float, pitchRad: Float) {
        let n = d.normalized
        let yaw = Float(atan2(Double(-n.x), Double(-n.z)))
        let pitch = Float(asin(Double(max(-1, min(1, n.y)))))
        return (yaw, pitch)
    }

    /// `yaw` plus the multiple of 2 pi that puts it within pi of `reference`.
    public static func unwrap(_ yaw: Double, near reference: Double) -> Double {
        let twoPi = 2 * Double.pi
        return yaw - twoPi * ((yaw - reference) / twoPi).rounded()
    }
}

/// Pinhole model of the rear camera held in portrait, with the picture drawn aspect-fill
/// on the screen (the way the AR view draws it).
///
/// The intrinsics are those of the landscape camera image (`ARCamera.intrinsics`,
/// `CameraInfo`). Camera axes are ARKit's (§5): +X right, +Y up, looking along -Z, in the
/// sensor's landscape orientation. Holding the phone in portrait turns the picture a
/// quarter turn, so a screen point (sx right, sy up) maps to camera axes as
/// camera X = screen down, camera Y = screen right.
/// (U) this quarter-turn mapping is derived from ARKit's documented landscape-right sensor
/// orientation and has not been checked on the iPhone 12 yet (docs/DEVICE_TEST.md).
public struct PortraitCamera: Sendable, Equatable {
    public var camera: CameraInfo
    /// Screen width / height.
    public var viewAspect: Float

    public init(camera: CameraInfo, viewAspect: Float) {
        self.camera = camera
        self.viewAspect = viewAspect
    }

    /// Width / height of the upright (portrait) camera picture.
    public var uprightAspect: Float {
        camera.width > 0 ? Float(camera.height) / Float(camera.width) : 1
    }

    /// Unit ray in camera space through a viewport point (0...1, origin bottom-left).
    public func cameraRay(viewport p: Vec2) -> Vec3 {
        // Undo the aspect-fill crop: viewport -> upright picture, both 0...1, bottom-left.
        let upright = Self.inverseAspectFill(p, imageAspect: uprightAspect, viewAspect: viewAspect)
        // Upright picture (u right, v down, 0...1) -> landscape sensor pixels.
        let u = Double(upright.x)
        let vDown = 1 - Double(upright.y)
        let px = vDown * Double(camera.width)
        let py = (1 - u) * Double(camera.height)
        // Pixel -> camera space. Image y runs down, camera Y up.
        let x = (px - camera.cx) / camera.fx
        let y = -(py - camera.cy) / camera.fy
        return Vec3(Float(x), Float(y), -1).normalized
    }

    /// Viewport point (0...1, origin bottom-left) where a camera-space direction lands, or
    /// nil when it points behind the camera.
    public func viewport(cameraDirection d: Vec3) -> Vec2? {
        guard d.z < -1e-6 else { return nil }
        let x = Double(d.x / -d.z)
        let y = Double(d.y / -d.z)
        let px = camera.cx + x * camera.fx
        let py = camera.cy - y * camera.fy
        guard camera.width > 0, camera.height > 0 else { return nil }
        let vDown = px / Double(camera.width)
        let u = 1 - py / Double(camera.height)
        let upright = Vec2(Float(u), Float(1 - vDown))
        return ViewportMapping.aspectFill(upright, imageAspect: uprightAspect, viewAspect: viewAspect)
    }

    /// Where a viewport point lies in the landscape sensor picture (0...1, origin top-left).
    public func sensorPoint(viewport p: Vec2) -> Vec2 {
        let upright = Self.inverseAspectFill(p, imageAspect: uprightAspect, viewAspect: viewAspect)
        return Vec2(1 - upright.y, 1 - upright.x)
    }

    /// Inverse of `ViewportMapping.aspectFill`.
    public static func inverseAspectFill(_ p: Vec2, imageAspect: Float, viewAspect: Float) -> Vec2 {
        guard imageAspect > 0, viewAspect > 0 else { return p }
        if imageAspect > viewAspect {
            return Vec2(0.5 + (p.x - 0.5) * viewAspect / imageAspect, p.y)
        }
        return Vec2(p.x, 0.5 + (p.y - 0.5) * imageAspect / viewAspect)
    }
}

/// Constants of §1B.2 and the lookback rule of §7.3.
public struct RoomAimConfig: Sendable, Equatable {
    public var sigmaZRad: Double
    public var sigmaARadS2: Double
    public var v0RadS: Double
    public var gateSigma: Double
    public var gateMaxSkips: Int
    public var reticlePredictMaxSec: Double
    public var history: Int
    public var lookbackMaxSec: Double
    public var triggerReset: Float
    public var triggerGlitch: Float
    /// The fingertip position filter (docs/AIM_AND_VISUALS.md §2.5).
    public var originSigmaZM: Double = 0.008
    public var originSigmaAMs2: Double = 3

    /// The built-in `Tuning` defaults, so the two never drift apart.
    public init() {
        self.init(tuning: Tuning())
    }

    /// The live-tunable values (`Tuning` keys `aim...`, `reticlePredictMaxMs`, `gate...`,
    /// `gunAim...`, `gunTriggerReset`, `gunTriggerGlitch`).
    public init(tuning t: Tuning) {
        sigmaZRad = t.aimSigmaZRad
        sigmaARadS2 = t.aimSigmaARadS2
        v0RadS = t.aimV0RadS
        gateSigma = t.gateSigma
        gateMaxSkips = t.gateMaxSkips
        reticlePredictMaxSec = t.reticlePredictMaxMs / 1000
        history = max(1, t.gunAimHistory)
        lookbackMaxSec = t.gunAimLookbackMaxMs / 1000
        triggerReset = Float(t.gunTriggerReset)
        triggerGlitch = Float(t.gunTriggerGlitch)
        originSigmaZM = t.aimOriginSigmaZM
        originSigmaAMs2 = t.aimOriginSigmaAMs2
    }

    /// The finger ray's filter (docs/AIM_AND_VISUALS.md §2.5): the same, with its own direction noise.
    public static func finger(tuning t: Tuning) -> RoomAimConfig {
        var config = RoomAimConfig(tuning: t)
        config.sigmaZRad = t.aimFingerSigmaZRad
        config.sigmaARadS2 = t.aimFingerSigmaARadS2
        return config
    }
}

/// The room-space aim filter of §1B.2 with its sample history for the lookback rule.
public struct RoomAimFilter: Sendable {
    public private(set) var config: RoomAimConfig
    private var filter: KalmanCv2D
    private var originFilter: [KalmanCv1D]
    private var lastTimeSec: Double?
    public private(set) var history: [AimSample] = []

    public init(config: RoomAimConfig = RoomAimConfig()) {
        self.config = config
        filter = KalmanCv2D(
            sigmaZ: config.sigmaZRad, sigmaA: config.sigmaARadS2, v0: config.v0RadS,
            gateSigma: config.gateSigma, gateMaxSkips: config.gateMaxSkips)
        originFilter = Self.makeOriginFilter(config)
    }

    private static func makeOriginFilter(_ config: RoomAimConfig) -> [KalmanCv1D] {
        (0..<3).map { _ in
            KalmanCv1D(sigmaZ: config.originSigmaZM, sigmaA: config.originSigmaAMs2, v0: 1, gateSigma: 6, gateMaxSkips: 3)
        }
    }

    public var isInitialised: Bool { filter.isInitialised }

    /// Changes the tunable values without losing the current state.
    public mutating func setConfig(_ newConfig: RoomAimConfig) {
        config = newConfig
        filter.setNoise(
            sigmaZ: newConfig.sigmaZRad, sigmaA: newConfig.sigmaARadS2,
            gateSigma: newConfig.gateSigma, gateMaxSkips: newConfig.gateMaxSkips)
        for i in 0..<3 {
            originFilter[i].sigmaZ = newConfig.originSigmaZM
            originFilter[i].sigmaA = newConfig.originSigmaAMs2
        }
        trimHistory()
    }

    /// Call when the hand is lost (> `GUN_HAND_LOST_MS`), so the next hand starts fresh.
    public mutating func reset() {
        filter.reset()
        for i in 0..<3 { originFilter[i].reset() }
        lastTimeSec = nil
        history.removeAll()
    }

    /// Feeds the direction measured for one hand result and returns the filtered sample.
    /// `direction` is in the local frame (camera rotation applied).
    @discardableResult
    public mutating func update(
        direction: Vec3, cameraPose: Pose, timeSec: Double, trigger: Float, origin: Vec3? = nil
    ) -> AimSample {
        let measured = AimAngles.angles(of: direction)
        var yaw = Double(measured.yawRad)
        if filter.isInitialised {
            yaw = AimAngles.unwrap(yaw, near: filter.x.predicted(at: timeSec))
        }
        let filtered = filter.update(Vec2(Float(yaw), measured.pitchRad), at: timeSec)
        lastTimeSec = timeSec
        var filteredOrigin: Vec3?
        if let origin {
            filteredOrigin = Vec3(
                Float(originFilter[0].update(Double(origin.x), at: timeSec)),
                Float(originFilter[1].update(Double(origin.y), at: timeSec)),
                Float(originFilter[2].update(Double(origin.z), at: timeSec)))
        } else {
            for i in 0..<3 { originFilter[i].reset() }
        }
        let sample = AimSample(
            timeSec: timeSec, cameraPose: cameraPose, yawRad: filtered.x, pitchRad: filtered.y, trigger: trigger,
            origin: filteredOrigin)
        history.append(sample)
        trimHistory()
        return sample
    }

    /// Feeds one fingertip viewport point through the camera model (§1B.2 `r_k`, `d_k`).
    @discardableResult
    public mutating func update(
        fingertip: Vec2, camera: PortraitCamera, cameraPose: Pose, timeSec: Double, trigger: Float
    ) -> AimSample {
        let d = cameraPose.rotation.rotate(camera.cameraRay(viewport: fingertip))
        return update(direction: d, cameraPose: cameraPose, timeSec: timeSec, trigger: trigger)
    }

    /// The filter's direction predicted to `timeSec`, at most `reticlePredictMaxSec` after
    /// the newest hand result; nil before the first one.
    /// The filtered fingertip predicted to `timeSec` (same limit as the direction); nil without one.
    public func predictedOrigin(at timeSec: Double) -> Vec3? {
        guard let last = lastTimeSec, originFilter[0].isInitialised, history.last?.origin != nil else { return nil }
        let t = min(timeSec, last + config.reticlePredictMaxSec)
        return Vec3(
            Float(originFilter[0].predicted(at: t)), Float(originFilter[1].predicted(at: t)),
            Float(originFilter[2].predicted(at: t)))
    }

    public func predictedDirection(at timeSec: Double) -> Vec3? {
        guard filter.isInitialised, let last = lastTimeSec else { return nil }
        let t = min(timeSec, last + config.reticlePredictMaxSec)
        let p = filter.predicted(at: t)
        return AimAngles.direction(yawRad: p.x, pitchRad: p.y)
    }

    /// Where to draw the reticle at render time `timeSec`: the predicted direction
    /// projected with the **current** camera pose. Nil before the first hand result or
    /// when the direction points behind the camera.
    public func reticleViewport(at timeSec: Double, currentPose: Pose, camera: PortraitCamera) -> Vec2? {
        guard let d = predictedDirection(at: timeSec) else { return nil }
        let inCamera = currentPose.rotation.conjugate.rotate(d)
        return camera.viewport(cameraDirection: inCamera)
    }

    /// Lookback rule of §7.3 on the room-space samples: the newest sample in the last
    /// `lookbackMaxSec` whose trigger is fully cocked (in [reset, glitch]); failing that
    /// the oldest sample in the window; failing that the newest sample. A shot never uses
    /// a prediction. Nil before the first sample.
    public func lookbackSample(nowSec: Double) -> AimSample? {
        let window = history.filter { nowSec - $0.timeSec <= config.lookbackMaxSec }
        if let cocked = window.last(where: { $0.trigger >= config.triggerReset && $0.trigger <= config.triggerGlitch }) {
            return cocked
        }
        return window.first ?? history.last
    }

    /// The shot ray of §1B.2: the lookback sample's filtered direction from that sample's
    /// camera position.
    public func shotRay(nowSec: Double) -> Ray? {
        lookbackSample(nowSec: nowSec)?.ray
    }

    private mutating func trimHistory() {
        if history.count > config.history {
            history.removeFirst(history.count - config.history)
        }
    }
}

extension Quat {
    /// The inverse rotation of a unit quaternion.
    public var conjugate: Quat { Quat(x: -x, y: -y, z: -z, w: w) }

    /// Rotation by `angleRad` about a unit `axis`.
    public static func axisAngle(_ axis: Vec3, _ angleRad: Float) -> Quat {
        let n = axis.normalized
        let s = Float(sin(Double(angleRad) / 2))
        let c = Float(cos(Double(angleRad) / 2))
        return Quat(x: n.x * s, y: n.y * s, z: n.z * s, w: c)
    }
}

