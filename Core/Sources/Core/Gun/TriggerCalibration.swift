import Foundation

/// A player's own trigger values (docs/AIM_AND_VISUALS.md §3.2 #2): how far their thumb sits
/// from the finger when cocked and when dropped. Thresholds come from these instead of the
/// fixed 0.30 / 0.42, so a small or stiff thumb still fires and re-cocks.
public struct TriggerCalibration: Codable, Sendable, Equatable {
    /// Median trigger measure while holding the gun cocked.
    public var cocked: Float
    /// Median of the lowest trigger measure of each drop.
    public var pulled: Float
    /// Measured on Apple Vision's 2D points (true) or MediaPipe's 3D ones (false); nil in
    /// calibrations saved before 2027-01-01. The two trackers' values differ (§3.2 #7).
    public var flat: Bool?

    public init(cocked: Float, pulled: Float, flat: Bool? = nil) {
        self.cocked = cocked
        self.pulled = pulled
        self.flat = flat
    }

    /// True when it was measured on the same kind of hand points (or nobody knows).
    public func fits(flat current: Bool) -> Bool {
        flat.map { $0 == current } ?? true
    }

    /// The span must be at least this for a usable calibration.
    public static let minSpan: Float = 0.15

    public var span: Float { cocked - pulled }
    /// pull = p + 0.35 (c - p)
    public var pull: Float { pulled + 0.35 * span }
    /// reset = p + 0.60 (c - p), at least 0.06 above pull.
    public var reset: Float { max(pulled + 0.60 * span, pull + 0.06) }
    /// deep pull = p + 0.10 (c - p): a drop this deep fires on one frame.
    public var deepPull: Float { pulled + 0.10 * span }

    /// The three thresholds, written over a configuration.
    public func apply(to config: GunTriggerConfig) -> GunTriggerConfig {
        var out = config
        out.triggerPull = pull
        out.triggerReset = reset
        if config.deepPull > 0 { out.deepPull = deepPull }
        return out
    }

    /// Nil unless there are >= 10 cocked values, >= 3 drops and a span >= `minSpan`.
    public static func fit(cockedValues: [Float], dropMinima: [Float]) -> TriggerCalibration? {
        guard cockedValues.count >= 10, dropMinima.count >= 3 else { return nil }
        let calibration = TriggerCalibration(cocked: median(cockedValues), pulled: median(dropMinima))
        guard calibration.span >= minSpan else { return nil }
        return calibration
    }

    static func median(_ values: [Float]) -> Float {
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
    }
}

/// Runs the 10 s calibration: hold the gun cocked, then drop the thumb three times.
///
/// | From | To | Condition |
/// |---|---|---|
/// | hold | hold | a frame with the gun shape (straight >= `straightOn`, curl <= `curlOn`): its trigger is kept |
/// | hold | drops | gun-shape frames span >= `holdSec` (2.0 s) and >= 10 were kept; baseline b = their median |
/// | drops | inDrop | trigger <= b - `dropStart` (0.15) |
/// | inDrop | drops | trigger >= b - `dropEnd` (0.08): the lowest value of the drop is kept |
/// | drops | done | 3 drops kept and `TriggerCalibration.fit` succeeds |
/// | drops | failed | 3 drops kept and the fit fails (span < 0.15) |
/// | any but done | failed | `timeoutSec` (20 s) since the first frame |
public struct TriggerCalibrator: Sendable {
    public enum Phase: UInt8, Sendable, Equatable { case hold, drops, inDrop, done, failed }

    public var holdSec = 2.0
    public var dropStart: Float = 0.15
    public var dropEnd: Float = 0.08
    public var dropsNeeded = 3
    public var timeoutSec = 20.0
    public var straightOn: Float = 0.85
    public var curlOn: Float = 1.40

    public private(set) var phase: Phase = .hold
    public private(set) var result: TriggerCalibration?
    public private(set) var dropsDone = 0

    private var startSec: Double?
    private var holdValues: [Float] = []
    private var holdFirstSec: Double?
    private var holdLastSec = 0.0
    private var baseline: Float = 0
    private var dropMin: Float = .infinity
    private var dropMinima: [Float] = []

    public init() {}

    /// Fraction of the hold done, 0...1, for the on-screen count.
    public var holdProgress: Double {
        guard let first = holdFirstSec, holdSec > 0 else { return 0 }
        return min(1, (holdLastSec - first) / holdSec)
    }

    /// One tracker result. `measures` is nil when there was no usable hand.
    public mutating func update(_ measures: GunMeasures?, nowSec: Double) {
        if phase == .done || phase == .failed { return }
        if startSec == nil { startSec = nowSec }
        if let start = startSec, nowSec - start >= timeoutSec {
            phase = .failed
            return
        }
        guard let m = measures else { return }
        switch phase {
        case .hold:
            guard m.straight >= straightOn, m.curl <= curlOn else { return }
            if holdFirstSec == nil { holdFirstSec = nowSec }
            holdLastSec = nowSec
            holdValues.append(m.trigger)
            if let first = holdFirstSec, nowSec - first >= holdSec, holdValues.count >= 10 {
                baseline = TriggerCalibration.median(holdValues)
                phase = .drops
            }
        case .drops:
            if m.trigger <= baseline - dropStart {
                dropMin = m.trigger
                phase = .inDrop
            }
        case .inDrop:
            dropMin = min(dropMin, m.trigger)
            if m.trigger >= baseline - dropEnd {
                dropMinima.append(dropMin)
                dropsDone = dropMinima.count
                dropMin = .infinity
                phase = .drops
                if dropMinima.count >= dropsNeeded {
                    result = TriggerCalibration.fit(cockedValues: holdValues, dropMinima: dropMinima)
                    phase = result == nil ? .failed : .done
                }
            }
        case .done, .failed:
            break
        }
    }
}
