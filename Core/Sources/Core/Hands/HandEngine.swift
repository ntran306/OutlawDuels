import Foundation

/// What gives the hand points (docs/AIM_AND_VISUALS.md §4.5).
public enum HandEngine: String, Sendable, Equatable {
    /// MediaPipe's Hand Landmarker: 3D points.
    case mediaPipeGPU = "mediapipe-gpu"
    case mediaPipeCPU = "mediapipe-cpu"
    /// Apple Vision: 2D points.
    case vision

    /// For the debug readout.
    public var label: String {
        switch self {
        case .mediaPipeGPU: "MP"
        case .mediaPipeCPU: "MP CPU"
        case .vision: "VN"
        }
    }
}

/// Steps down when an engine does not work, so there is always one that sees the hand:
///
/// | From | To | Condition |
/// |---|---|---|
/// | mediaPipeGPU | mediaPipeCPU | starting threw, or the strain reached 20 |
/// | mediaPipeCPU | vision | starting threw, or the strain reached 20 |
/// | vision | — | stays until the settings change or the app restarts |
///
/// Strain: +2 for a call that threw, -1 (not below 0) for one that worked, 0 after a step. So
/// 10 failures in a row (170 ms at 60 Hz) step down, and so does any lasting rate above 1 in 3.
/// A call that worked but found no hand is not a failure.
public struct HandEngineLadder: Sendable, Equatable {
    public private(set) var engine: HandEngine
    private var strain = 0
    static let strainLimit = 20

    public init(gpu: Bool) {
        engine = gpu ? .mediaPipeGPU : .mediaPipeCPU
    }

    public mutating func startFailed() { stepDown() }

    public mutating func callWorked() { strain = max(0, strain - 1) }

    /// True when this failure was one too many: start the new `engine`.
    public mutating func callFailed() -> Bool {
        strain += 2
        guard engine != .vision, strain >= Self.strainLimit else { return false }
        stepDown()
        return true
    }

    private mutating func stepDown() {
        strain = 0
        engine = engine == .mediaPipeGPU ? .mediaPipeCPU : .vision
    }
}

/// Which engine gave the last hand result, and what went wrong with a better one.
public struct HandTrackerStatus: Sendable, Equatable {
    public var engine: HandEngine
    /// The last MediaPipe error in its own words; nil when there was none.
    public var problem: String?

    public init(engine: HandEngine, problem: String? = nil) {
        self.engine = engine
        self.problem = problem
    }
}
