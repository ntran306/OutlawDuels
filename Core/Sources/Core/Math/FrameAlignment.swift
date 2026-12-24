import Foundation

/// From one phone's AR frame to the shared one (PLAN.md §5): both are gravity-aligned, so a
/// turn about the vertical and a shift are enough.
public struct FrameAlignment: Sendable, Equatable {
    public var yawRad: Float
    public var translationM: Vec3

    public init(yawRad: Float, translationM: Vec3) {
        self.yawRad = yawRad
        self.translationM = translationM
    }

    public static let identity = FrameAlignment(yawRad: 0, translationM: .zero)

    public func apply(_ point: Vec3) -> Vec3 { point.rotatedY(yawRad) + translationM }
    public func apply(direction: Vec3) -> Vec3 { direction.rotatedY(yawRad) }
    public func apply(_ pose: Pose) -> Pose {
        Pose(position: apply(pose.position), rotation: Quat.axisAngle(Vec3(0, 1, 0), yawRad) * pose.rotation)
    }
    public func apply(_ ray: Ray) -> Ray { Ray(origin: apply(ray.origin), direction: apply(direction: ray.direction)) }

    public var inverse: FrameAlignment {
        FrameAlignment(yawRad: -yawRad, translationM: -translationM.rotatedY(-yawRad))
    }
}

/// The marker as a flat thing in some frame: its centre and the way it faces.
public struct MarkerPose: Sendable, Equatable {
    public var centre: Vec3
    /// Out of the picture, unit length.
    public var normal: Vec3

    public init(centre: Vec3, normal: Vec3) {
        self.centre = centre
        self.normal = normal.normalized
    }

    /// On the screen of a phone at `phone` (PLAN.md §10.7). ARKit's camera axes with the phone
    /// upright: +X down, +Y to the right seen from the front, +Z out of the screen.
    public init(onScreenOf phone: Pose, rightM: Float, upM: Float) {
        self.init(
            centre: phone.position + phone.rotation.rotate(Vec3(-upM, rightM, 0)),
            normal: phone.rotation.rotate(Vec3(0, 0, 1)))
    }

    /// Between the normal and the horizontal.
    public var tiltRad: Float { Float(asin(Double(min(1, abs(normal.y))))) }
}

public struct AlignmentConfig: Sendable, Equatable {
    public var windowSec: Double
    public var minSpanSec: Double
    public var minSamples: Int
    public var maxYawStdRad: Double
    public var maxPosStdM: Double
    public var hostMaxSpeedMs: Double
    public var maxTiltRad: Double
    public var rangeM: ClosedRange<Double>

    public init(tuning t: Tuning = Tuning()) {
        windowSec = t.syncWindowS
        minSpanSec = t.syncMinSpanS
        minSamples = max(2, Int(t.syncMinSamples))
        maxYawStdRad = t.syncMaxYawStdDeg * .pi / 180
        maxPosStdM = t.syncMaxPosStdM
        hostMaxSpeedMs = t.syncHostMaxSpeedMs
        maxTiltRad = t.syncMarkerMaxTiltDeg * .pi / 180
        rangeM = min(t.syncRangeMinM, t.syncRangeMaxM)...max(t.syncRangeMinM, t.syncRangeMaxM)
    }
}

/// What keeps the scan from being accepted, for the player.
public enum AlignmentProblem: Sendable, Equatable {
    case notSeen, tooFar, tooClose, tilted, hostMoving, shaky
}

/// Solves a client's `FrameAlignment` from the marker on the host's screen (PLAN.md §6, §10.7).
/// Feed it one sample per camera frame in which ARKit tracks the marker.
public struct AlignmentSolver: Sendable {
    private struct Sample {
        var sec: Double
        var yaw: Double
        var inLocal: Vec3
        var inHost: Vec3
    }

    public let config: AlignmentConfig
    private var samples: [Sample] = []
    public private(set) var problem = AlignmentProblem.notSeen
    /// The accepted alignment.
    public private(set) var result: FrameAlignment?

    public init(config: AlignmentConfig = AlignmentConfig()) { self.config = config }

    /// 0...1 for the ring on the screen.
    public var progress: Double {
        if result != nil { return 1 }
        guard let first = samples.first, let last = samples.last, config.minSpanSec > 0 else { return 0 }
        return min(1, (last.sec - first.sec) / config.minSpanSec, Double(samples.count) / Double(config.minSamples))
    }

    /// The marker is not in the picture at `sec`.
    public mutating func notSeen(atSec sec: Double) {
        trim(sec)
        if samples.isEmpty { problem = .notSeen }
    }

    /// `eye`: this phone's position. `inHost`: the marker by the host's own pose.
    public mutating func add(inLocal: MarkerPose, inHost: MarkerPose, eye: Vec3, hostSpeedMs: Double, atSec sec: Double) {
        guard result == nil else { return }
        trim(sec)
        let range = Double((inLocal.centre - eye).length)
        if range > config.rangeM.upperBound { return problem = .tooFar }
        if range < config.rangeM.lowerBound { return problem = .tooClose }
        if Double(max(inLocal.tiltRad, inHost.tiltRad)) > config.maxTiltRad { return problem = .tilted }
        if hostSpeedMs > config.hostMaxSpeedMs { return problem = .hostMoving }
        samples.append(Sample(
            sec: sec, yaw: Double(inHost.normal.yaw - inLocal.normal.yaw), inLocal: inLocal.centre, inHost: inHost.centre))
        problem = .shaky
        solve()
    }

    public mutating func reset() { self = AlignmentSolver(config: config) }

    private mutating func trim(_ now: Double) {
        samples.removeAll { now - $0.sec > config.windowSec }
    }

    private mutating func solve() {
        guard samples.count >= config.minSamples, let first = samples.first, let last = samples.last,
              last.sec - first.sec >= config.minSpanSec
        else { return }
        let n = Double(samples.count)
        let s = samples.reduce(0) { $0 + sin($1.yaw) } / n
        let c = samples.reduce(0) { $0 + cos($1.yaw) } / n
        let r = min(1, (s * s + c * c).squareRoot())
        guard r > 0, (-2 * log(r)).squareRoot() <= config.maxYawStdRad else { return }
        let yaw = Float(atan2(s, c))

        // About the middle of the marker, so an error in yaw does not count as one in place.
        let localMean = samples.reduce(Vec3.zero) { $0 + $1.inLocal } / Float(n)
        let hostMean = samples.reduce(Vec3.zero) { $0 + $1.inHost } / Float(n)
        let spread = samples.reduce(0.0) {
            $0 + Double((($1.inHost - hostMean) - ($1.inLocal - localMean).rotatedY(yaw)).lengthSquared)
        }
        guard (spread / n).squareRoot() <= config.maxPosStdM else { return }
        result = FrameAlignment(yawRad: yaw, translationM: hostMean - localMean.rotatedY(yaw))
    }
}
