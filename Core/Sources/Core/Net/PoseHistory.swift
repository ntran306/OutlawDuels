import Foundation

/// Constants of PLAN.md §5.1, "remote player position".
public struct PoseHistoryConfig: Sendable, Equatable {
    public var sigmaZM: Double
    public var sigmaAMs2: Double
    public var v0Ms: Double = 2
    public var gateSigma: Double
    public var gateMaxSkips: Int
    public var predictMaxMs: Int64
    public var historyMs: Int64 = 1000
    /// A longer gap between packets starts over.
    public var resetGapMs: Int64 = 3000
    /// Low-pass of the turning speed.
    public var omegaAlpha: Float = 0.5

    public init(tuning t: Tuning = Tuning()) {
        sigmaZM = t.remoteSigmaZM
        sigmaAMs2 = t.remoteSigmaAMs2
        gateSigma = t.gateSigma
        gateMaxSkips = t.gateMaxSkips
        predictMaxMs = Int64(t.predictMaxMs)
    }
}

/// Where another player was, is, or is about to be (PLAN.md §5.1): poses are smoothed by a
/// constant-velocity Kalman filter per axis, kept for 1.0 s, and predicted at most 250 ms
/// past the newest packet.
public struct PoseHistory: Sendable {
    private struct Entry {
        var ms: Int64
        var pose: Pose
        var velocity: Vec3
    }

    public let config: PoseHistoryConfig
    private var x: KalmanCv1D
    private var y: KalmanCv1D
    private var z: KalmanCv1D
    /// Oldest first.
    private var entries: [Entry] = []
    private var omega = Vec3.zero
    private var lastRaw: Quat?
    private var lastWireMs: UInt32 = 0
    private var epoch: UInt8 = 0

    public init(config: PoseHistoryConfig = PoseHistoryConfig()) {
        self.config = config
        x = KalmanCv1D(
            sigmaZ: config.sigmaZM, sigmaA: config.sigmaAMs2, v0: config.v0Ms,
            gateSigma: config.gateSigma, gateMaxSkips: config.gateMaxSkips)
        y = x
        z = x
    }

    public var isEmpty: Bool { entries.isEmpty }
    /// Metres per second at the newest pose, filtered.
    public var speedMs: Float? { entries.last?.velocity.length }
    /// Server time of the newest pose.
    public var newestMs: UInt32? { entries.isEmpty ? nil : lastWireMs }

    public mutating func reset() {
        entries.removeAll()
        x.reset()
        y.reset()
        z.reset()
        omega = .zero
        lastRaw = nil
    }

    /// False for a pose not newer than the last one. A new alignment epoch (§1B.9), whose
    /// poses are in another frame, or a gap of 3.0 s starts over.
    @discardableResult
    public mutating func add(_ message: DevicePoseMsg) -> Bool {
        var ms = Int64(message.serverTimeMs)
        if let last = entries.last {
            let step = Int64(ServerTime.difference(message.serverTimeMs, lastWireMs))
            guard step > 0 else { return false }
            if step > config.resetGapMs || message.alignmentEpoch != epoch { reset() } else { ms = last.ms + step }
        }
        let t = Double(ms) / 1000
        let position = Vec3(
            Float(x.update(Double(message.position.x), at: t)),
            Float(y.update(Double(message.position.y), at: t)),
            Float(z.update(Double(message.position.z), at: t)))
        let rotation = message.rotation.normalized
        if let previous = lastRaw, let last = entries.last {
            let turn = (rotation * previous.conjugate).rotationVector / (Float(ms - last.ms) / 1000)
            omega = omega + (turn - omega) * config.omegaAlpha
        }
        lastRaw = rotation
        lastWireMs = message.serverTimeMs
        epoch = message.alignmentEpoch
        entries.append(Entry(
            ms: ms, pose: Pose(position: position, rotation: rotation),
            velocity: Vec3(Float(x.v), Float(y.v), Float(z.v))))
        while entries.count > 1, entries[1].ms <= ms - config.historyMs { entries.removeFirst() }
        return true
    }

    /// The pose at a server time; nil before the first packet.
    ///
    /// | Time | Pose |
    /// |---|---|
    /// | before the history | the oldest one |
    /// | within the history | between the two around it |
    /// | up to 250 ms after the newest | predicted |
    /// | later | held at the 250 ms prediction |
    public func pose(atMs time: UInt32) -> Pose? {
        guard let newest = entries.last, let oldest = entries.first else { return nil }
        let ms = newest.ms + Int64(ServerTime.difference(time, lastWireMs))
        if ms >= newest.ms {
            let dt = Float(min(ms - newest.ms, config.predictMaxMs)) / 1000
            return Pose(
                position: newest.pose.position + newest.velocity * dt,
                rotation: Quat.fromRotationVector(omega * dt) * newest.pose.rotation)
        }
        guard ms > oldest.ms, let after = entries.firstIndex(where: { $0.ms >= ms }), after > 0 else { return oldest.pose }
        let a = entries[after - 1]
        let b = entries[after]
        let f = Float(ms - a.ms) / Float(b.ms - a.ms)
        return Pose(
            position: a.pose.position + (b.pose.position - a.pose.position) * f,
            rotation: Quat.slerp(a.pose.rotation, b.pose.rotation, f))
    }
}
