import Foundation

/// How sure the LiDAR sensor is of a distance (`ARConfidenceLevel`).
public enum DepthConfidence: UInt8, Sendable, Codable {
    case low, medium, high
}

/// The LiDAR distances of one camera frame (docs/DEPTH.md §2), in the camera's own landscape
/// picture. `Core` never keeps it, because its pixels belong to the frame.
public struct DepthView {
    public var width: Int
    public var height: Int
    /// Metres from the camera's plane at a pixel; nil = no reading.
    public var metres: (_ x: Int, _ y: Int) -> Float?
    public var confidence: (_ x: Int, _ y: Int) -> DepthConfidence

    public init(
        width: Int, height: Int, metres: @escaping (_ x: Int, _ y: Int) -> Float?,
        confidence: @escaping (_ x: Int, _ y: Int) -> DepthConfidence
    ) {
        self.width = width
        self.height = height
        self.metres = metres
        self.confidence = confidence
    }
}

public struct DepthReading: Sendable, Equatable, Codable {
    /// Median distance, metres.
    public var metres: Double
    /// Farthest minus nearest of what went into it, metres.
    public var spreadM: Double
    /// Median confidence of the pixels (or, for the palm, of its points).
    public var confidence: DepthConfidence
    /// For the palm: how many of its 5 points agree with the median within 0.15 m. Fewer than 5
    /// near the screen's edge would mean the map does not cover the same picture as the camera.
    public var points: Int
}

/// Reads distances out of the depth map (docs/DEPTH.md L0).
public enum DepthProbe {
    /// Wrist and the four knuckles: the flat part of the hand.
    public static let palmIndices = [0, 5, 9, 13, 17]
    public static let palmAgreeM = 0.15
    static let palmMinPoints = 3

    /// The square of (2 `radius` + 1) pixels around `sensor` (0...1 of the landscape picture,
    /// origin top-left). Nil off the picture or with no pixel at or above `minConfidence`.
    public static func read(
        at sensor: Vec2, radius: Int, in view: DepthView, minConfidence: DepthConfidence = .low
    ) -> DepthReading? {
        guard sensor.x >= 0, sensor.x < 1, sensor.y >= 0, sensor.y < 1, view.width > 0, view.height > 0 else { return nil }
        let column = Int(sensor.x * Float(view.width))
        let row = Int(sensor.y * Float(view.height))
        var distances: [Double] = []
        var confidences: [UInt8] = []
        for y in max(0, row - radius)...min(view.height - 1, row + radius) {
            for x in max(0, column - radius)...min(view.width - 1, column + radius) {
                let confidence = view.confidence(x, y)
                guard confidence.rawValue >= minConfidence.rawValue, let metres = view.metres(x, y),
                      metres.isFinite, metres > 0
                else { continue }
                distances.append(Double(metres))
                confidences.append(confidence.rawValue)
            }
        }
        guard !distances.isEmpty else { return nil }
        distances.sort()
        confidences.sort()
        return DepthReading(
            metres: distances[distances.count / 2], spreadM: distances[distances.count - 1] - distances[0],
            confidence: DepthConfidence(rawValue: confidences[confidences.count / 2]) ?? .low, points: 1)
    }

    /// The palm: 3 x 3 pixels of medium confidence or better at each of its points, at least 3
    /// points, then their median. `viewport`: the 21 hand points.
    public static func palm(viewport: [Vec2], camera: PortraitCamera, in view: DepthView) -> DepthReading? {
        guard viewport.count == HandLandmark.count else { return nil }
        let readings = palmIndices.compactMap {
            read(at: camera.sensorPoint(viewport: viewport[$0]), radius: 1, in: view, minConfidence: .medium)
        }
        guard readings.count >= palmMinPoints else { return nil }
        let sorted = readings.sorted { $0.metres < $1.metres }
        let median = sorted[sorted.count / 2].metres
        let confidences = readings.map(\.confidence.rawValue).sorted()
        return DepthReading(
            metres: median, spreadM: sorted[sorted.count - 1].metres - sorted[0].metres,
            confidence: DepthConfidence(rawValue: confidences[confidences.count / 2]) ?? .low,
            points: readings.filter { abs($0.metres - median) <= palmAgreeM }.count)
    }
}

/// One line of a depth recording, `Documents/telemetry/depth_<unixMs>.jsonl` (docs/DEPTH.md L0).
public struct DepthLine: Codable, Sendable, Equatable {
    /// `ARFrame.timestamp`, seconds since boot.
    public var t: Double
    /// Middle of the picture.
    public var middle: DepthReading?
    public var palm: DepthReading?
    /// The palm's distance worked out from the hand's size (`FingerRaySolution.palmDepthM`).
    public var handSizeM: Double?
    /// Depth maps per second, and what reading one costs in ms.
    public var hz: Double
    public var ms: Double
    /// Screen frames per second.
    public var fps: Double
    /// `Heat`.
    public var heat: Int
    /// People detection ran beside it.
    public var people: Bool

    public init(
        t: Double, middle: DepthReading?, palm: DepthReading?, handSizeM: Double?, hz: Double, ms: Double, fps: Double,
        heat: Int, people: Bool
    ) {
        self.t = t
        self.middle = middle
        self.palm = palm
        self.handSizeM = handSizeM
        self.hz = hz
        self.ms = ms
        self.fps = fps
        self.heat = heat
        self.people = people
    }

    public func jsonLine() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
}
