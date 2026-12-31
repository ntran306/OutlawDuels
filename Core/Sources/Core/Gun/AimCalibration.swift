import Foundation

/// The per-player offset correction of docs/AIM_AND_VISUALS.md §2.7 ("AIM CHECK"): where a
/// player points and where they feel they point differ by a steady amount (Mayer et al.,
/// CHI 2018: about half of an index-finger ray's error). Angles are taken relative to the
/// camera's own yaw, so the correction travels with the phone.
public struct AimCalibration: Codable, Sendable, Equatable {
    public var yawOffsetRad: Float
    public var pitchOffsetRad: Float
    /// Scales the yaw away from the camera's forward; 0.8 ... 1.2.
    public var yawGain: Float

    public init(yawOffsetRad: Float = 0, pitchOffsetRad: Float = 0, yawGain: Float = 1) {
        self.yawOffsetRad = yawOffsetRad
        self.pitchOffsetRad = pitchOffsetRad
        self.yawGain = yawGain
    }

    public static let none = AimCalibration()
    public static let gainRange: ClosedRange<Float> = 0.8...1.2

    /// The corrected direction (local frame) for a measured `direction`, the camera looking
    /// along `cameraYawRad`.
    public func apply(to direction: Vec3, cameraYawRad: Float) -> Vec3 {
        let a = AimAngles.angles(of: direction)
        let relative = Float(AimAngles.unwrap(Double(a.yawRad - cameraYawRad), near: 0))
        let yaw = cameraYawRad + relative * yawGain + yawOffsetRad
        let pitch = max(-Float.pi / 2, min(Float.pi / 2, a.pitchRad + pitchOffsetRad))
        return AimAngles.direction(yawRad: yaw, pitchRad: pitch)
    }

    /// One AIM CHECK shot: where the ray went, where the target was, and the camera's yaw.
    public struct Sample: Sendable, Equatable {
        public var measured: Vec3
        public var target: Vec3
        public var cameraYawRad: Float

        public init(measured: Vec3, target: Vec3, cameraYawRad: Float) {
            self.measured = measured
            self.target = target
            self.cameraYawRad = cameraYawRad
        }
    }

    /// Least squares over the samples: target yaw = gain x measured yaw + offset (both
    /// relative to the camera), target pitch = measured pitch + offset. Nil with fewer than 6
    /// samples or no spread in yaw. The gain is clamped to `gainRange`.
    public static func fit(_ samples: [Sample]) -> AimCalibration? {
        guard samples.count >= 6 else { return nil }
        var xs: [Double] = []
        var ys: [Double] = []
        var pitchSum = 0.0
        for sample in samples {
            let m = AimAngles.angles(of: sample.measured)
            let t = AimAngles.angles(of: sample.target)
            xs.append(AimAngles.unwrap(Double(m.yawRad - sample.cameraYawRad), near: 0))
            ys.append(AimAngles.unwrap(Double(t.yawRad - sample.cameraYawRad), near: 0))
            pitchSum += Double(t.pitchRad - m.pitchRad)
        }
        let n = Double(samples.count)
        let meanX = xs.reduce(0, +) / n
        let meanY = ys.reduce(0, +) / n
        var sxx = 0.0
        var sxy = 0.0
        for (x, y) in zip(xs, ys) {
            sxx += (x - meanX) * (x - meanX)
            sxy += (x - meanX) * (y - meanY)
        }
        guard sxx > 1e-6 else { return nil }
        let gain = Float(sxy / sxx).clamped(to: gainRange)
        let offset = Float(meanY) - gain * Float(meanX)
        return AimCalibration(yawOffsetRad: offset, pitchOffsetRad: Float(pitchSum / n), yawGain: gain)
    }
}

/// The five AIM CHECK targets, 3 m away, relative to the camera's forward when it starts
/// (§2.7): centre, 20 degrees left and right, 10 degrees up and down; two shots each.
public struct AimCheck: Sendable {
    public static let distanceM: Float = 3
    /// (yaw, pitch) in degrees, positive yaw to the left (the §5 convention).
    public static let offsetsDeg: [(yaw: Float, pitch: Float)] = [(0, 0), (20, 0), (-20, 0), (0, 10), (0, -10)]
    public static let shotsEach = 2

    public let originYawRad: Float
    public let originPitchRad: Float
    public let eye: Vec3
    public private(set) var samples: [AimCalibration.Sample] = []

    public init(eye: Vec3, cameraForward: Vec3) {
        self.eye = eye
        let a = AimAngles.angles(of: cameraForward)
        originYawRad = a.yawRad
        originPitchRad = 0
    }

    public var shotsNeeded: Int { Self.offsetsDeg.count * Self.shotsEach }
    public var isDone: Bool { samples.count >= shotsNeeded }

    /// Where the current target is (local frame), or nil when done.
    public var currentTarget: Vec3? {
        guard !isDone else { return nil }
        let offset = Self.offsetsDeg[samples.count / Self.shotsEach]
        let d = AimAngles.direction(
            yawRad: originYawRad + offset.yaw * .pi / 180, pitchRad: originPitchRad + offset.pitch * .pi / 180)
        return eye + d * Self.distanceM
    }

    /// Records one shot ray (uncorrected) and the camera's yaw at the shot.
    public mutating func record(shot ray: Ray, cameraYawRad: Float) {
        guard let target = currentTarget else { return }
        samples.append(AimCalibration.Sample(
            measured: ray.direction, target: target - ray.origin, cameraYawRad: cameraYawRad))
    }

    public var result: AimCalibration? { isDone ? AimCalibration.fit(samples) : nil }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}
