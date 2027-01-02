import Foundation

/// Recording format of PLAN.md §1B.6, version 1: one JSON object per line. Line 1 is a
/// `RecordingHeader`; every further line is a `RecordingFrame`, one per hand-tracker frame,
/// including frames where no hand was seen (`vis` and `mp` null). A frame carries the
/// result of whichever tracker ran (`mp` for MediaPipe, `vis` for Apple Vision).

/// Camera facts the header needs, taken from the first recorded frame.
public struct CameraInfo: Sendable, Equatable {
    /// Intrinsics in pixels of the landscape camera image.
    public var fx: Double
    public var fy: Double
    public var cx: Double
    public var cy: Double
    /// Landscape camera image size in pixels.
    public var width: Int
    public var height: Int

    public init(fx: Double, fy: Double, cx: Double, cy: Double, width: Int, height: Int) {
        self.fx = fx
        self.fy = fy
        self.cx = cx
        self.cy = cy
        self.width = width
        self.height = height
    }
}

public struct RecordingHeader: Codable, Sendable, Equatable {
    public var v: Int
    /// [fx, fy, cx, cy], pixels of the landscape camera image.
    public var intrinsics: [Double]
    /// [width, height] of the landscape camera image, pixels.
    public var imageSize: [Int]
    /// Model identifier, e.g. "iPhone13,2".
    public var device: String
    /// Screen width / height the viewport points refer to. Needed to rebuild the 2D measures.
    public var viewAspect: Double?
    /// Which recording of PLAN.md §19.5 this is, e.g. "drops_right".
    public var label: String?
    public var app: String?
    public var os: String?
    /// `HandEngine` at the start of the recording, and why not a better one (since 2027-01-02).
    public var hand: String?
    public var handProblem: String?

    public init(
        camera: CameraInfo, device: String, viewAspect: Double?, label: String?, app: String?, os: String?,
        tracker: HandTrackerStatus? = nil
    ) {
        v = 1
        intrinsics = [camera.fx, camera.fy, camera.cx, camera.cy]
        imageSize = [camera.width, camera.height]
        self.device = device
        self.viewAspect = viewAspect
        self.label = label
        self.app = app
        self.os = os
        hand = tracker?.engine.rawValue
        handProblem = tracker?.problem
    }

    public func jsonLine() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self), let text = String(data: data, encoding: .utf8) else {
            return "{\"v\":1}"
        }
        return text
    }
}

/// Apple Vision's hand result for one frame, as recorded: all 21 joints, whatever their
/// confidence, so the confidence rule can be retuned offline.
public struct VisionHandRecord: Codable, Sendable, Equatable {
    /// 21 x [x, y], viewport units 0...1, origin bottom-left (points can lie off screen).
    public var vp: [[Float]]
    /// 21 joint confidences 0...1.
    public var conf: [Float]
    public var right: Bool
    /// Mean of `conf`.
    public var score: Float

    public init(vp: [[Float]], conf: [Float], right: Bool, score: Float) {
        self.vp = vp
        self.conf = conf
        self.right = right
        self.score = score
    }

    /// Wrist, the whole index finger and the middle MCP must be seen with at least the
    /// minimum confidence; the curled fingers hide behind the hand and are taken as given.
    public static let requiredLandmarks = [0, 5, 6, 7, 8, 9]

    /// The `HandPoseSample` the game uses, or nil when the record is incomplete or a
    /// required joint is below `minConfidence`. `worldM` holds the points in isotropic
    /// screen units (PLAN.md §7.6).
    public func sample(timeSec: Double, pose: Pose, viewAspect: Float, minConfidence: Float) -> HandPoseSample? {
        guard vp.count == HandLandmark.count, conf.count == HandLandmark.count,
              vp.allSatisfy({ $0.count == 2 })
        else { return nil }
        for index in Self.requiredLandmarks where conf[index] < minConfidence { return nil }
        let viewport = vp.map { Vec2($0[0], $0[1]) }
        return HandPoseSample(
            captureTimeSec: timeSec, worldFromCamera: pose, isRightHand: right, score: score,
            viewport: viewport, worldM: viewport.map { ViewportMapping.isotropic($0, viewAspect: viewAspect) })
    }
}

/// MediaPipe Hand Landmarker's result for one frame (step 0f, docs/AIM_AND_VISUALS.md §4).
/// Null in recordings made with Vision.
public struct MediaPipeHandRecord: Codable, Sendable, Equatable {
    /// 21 x [x, y], viewport units 0...1, origin bottom-left (points can lie off screen).
    public var vp: [[Float]]
    /// 21 x [x, y, z]: MediaPipe's world landmarks, metres, around the hand's centre, in
    /// MediaPipe's own axes (the shape measures only use distances, so the axes do not matter
    /// there; the finger ray of §2.3 maps them).
    public var w: [[Float]]
    /// Handedness score 0...1 (MediaPipe reports no other per-hand confidence).
    public var score: Float
    /// Already corrected for the rear camera: MediaPipe assumes a mirrored selfie image.
    public var right: Bool

    public init(vp: [[Float]], w: [[Float]], score: Float, right: Bool) {
        self.vp = vp
        self.w = w
        self.score = score
        self.right = right
    }

    /// The `HandPoseSample` the game uses, or nil when the record is incomplete or its score is
    /// below `minScore`. `worldM` holds the real 3D world landmarks.
    public func sample(timeSec: Double, pose: Pose, minScore: Float = 0) -> HandPoseSample? {
        guard vp.count == HandLandmark.count, w.count == HandLandmark.count,
              vp.allSatisfy({ $0.count == 2 }), w.allSatisfy({ $0.count == 3 }),
              score >= minScore
        else { return nil }
        let viewport = vp.map { Vec2($0[0], $0[1]) }
        let world = w.map { Vec3($0[0], $0[1], $0[2]) }
        guard viewport.allSatisfy({ $0.x.isFinite && $0.y.isFinite }),
              world.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })
        else { return nil }
        return HandPoseSample(
            captureTimeSec: timeSec, worldFromCamera: pose, isRightHand: right, score: score,
            viewport: viewport, worldM: world)
    }
}

public struct RecordingFrame: Codable, Sendable, Equatable {
    /// `ARFrame.timestamp`, seconds since boot.
    public var t: Double
    /// Camera pose [px, py, pz, qx, qy, qz, qw], local frame, metres.
    public var cam: [Float]
    public var mp: MediaPipeHandRecord?
    public var vis: VisionHandRecord?
    /// AR tracking state: 0 not available, 1 limited, 2 normal.
    public var track: Int

    public init(t: Double, pose: Pose, vis: VisionHandRecord?, track: Int, mp: MediaPipeHandRecord? = nil) {
        self.t = t
        cam = [
            pose.position.x, pose.position.y, pose.position.z,
            pose.rotation.x, pose.rotation.y, pose.rotation.z, pose.rotation.w,
        ]
        self.mp = mp
        self.vis = vis
        self.track = track
    }

    public var pose: Pose {
        guard cam.count == 7 else { return .identity }
        return Pose(
            position: Vec3(cam[0], cam[1], cam[2]),
            rotation: Quat(x: cam[3], y: cam[4], z: cam[5], w: cam[6]))
    }

    /// One JSON line, hand-written so numbers are short: 4 decimals for time and viewport
    /// points, 5 for the pose, 3 for confidences. About 0.6 kB with a hand. Non-finite
    /// numbers are written as 0 so the line stays valid JSON.
    public func jsonLine() -> String {
        var s = "{\"t\":" + Self.number(t, 4) + ",\"cam\":["
        s += cam.map { Self.number(Double($0), 5) }.joined(separator: ",")
        s += "],\"mp\":"
        if let mp {
            s += "{\"vp\":["
            s += mp.vp.map { "[" + $0.map { Self.number(Double($0), 4) }.joined(separator: ",") + "]" }
                .joined(separator: ",")
            s += "],\"w\":["
            s += mp.w.map { "[" + $0.map { Self.number(Double($0), 5) }.joined(separator: ",") + "]" }
                .joined(separator: ",")
            s += "],\"score\":" + Self.number(Double(mp.score), 3)
            s += ",\"right\":" + (mp.right ? "true" : "false") + "}"
        } else {
            s += "null"
        }
        s += ",\"vis\":"
        if let vis {
            s += "{\"vp\":["
            s += vis.vp.map { "[" + $0.map { Self.number(Double($0), 4) }.joined(separator: ",") + "]" }
                .joined(separator: ",")
            s += "],\"conf\":[" + vis.conf.map { Self.number(Double($0), 3) }.joined(separator: ",")
            s += "],\"right\":" + (vis.right ? "true" : "false")
            s += ",\"score\":" + Self.number(Double(vis.score), 3) + "}"
        } else {
            s += "null"
        }
        s += ",\"track\":\(track)}"
        return s
    }

    static func number(_ value: Double, _ decimals: Int) -> String {
        guard value.isFinite else { return "0" }
        let text = String(format: "%.\(decimals)f", value)
        return text == "-0." + String(repeating: "0", count: decimals) ? String(text.dropFirst()) : text
    }
}

public enum HandReplayError: Error, Sendable, Equatable {
    case missingHeader
    case unsupportedVersion(Int)
}

public struct HandRecording: Sendable, Equatable {
    public var header: RecordingHeader
    public var frames: [RecordingFrame]
    /// Frame lines (everything after the header, blank lines excluded).
    public var lineCount: Int
    /// Frame lines that did not parse.
    public var badLines: Int
}

/// Reads recordings on the laptop and in tests (PLAN.md §13.2 "Hand input").
public enum HandReplayReader {
    public static func parse(_ text: String) throws(HandReplayError) -> HandRecording {
        let decoder = JSONDecoder()
        var header: RecordingHeader?
        var frames: [RecordingFrame] = []
        var lineCount = 0
        var badLines = 0

        for raw in text.split(whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
            let line = raw.hasSuffix("\r") ? raw.dropLast() : raw
            guard !line.allSatisfy({ $0 == " " || $0 == "\r" }) else { continue }
            let data = Data(line.utf8)
            guard header != nil else {
                guard let parsed = try? decoder.decode(RecordingHeader.self, from: data) else { throw .missingHeader }
                guard parsed.v == 1 else { throw .unsupportedVersion(parsed.v) }
                header = parsed
                continue
            }
            lineCount += 1
            if let frame = try? decoder.decode(RecordingFrame.self, from: data), frame.cam.count == 7 {
                frames.append(frame)
            } else {
                badLines += 1
            }
        }
        guard let header else { throw .missingHeader }
        return HandRecording(header: header, frames: frames, lineCount: lineCount, badLines: badLines)
    }
}

/// What a recording gives when played through the gun trigger (PLAN.md §17 Phase 1
/// detection criteria).
public struct ReplaySummary: Sendable, Equatable {
    public var lines: Int
    public var badLines: Int
    public var frames: Int
    /// Frames whose hand passed the confidence rule.
    public var handFrames: Int
    public var durationSec: Double
    /// Frames per second over the recording.
    public var rateHz: Double
    public var shots: Int
    public var cocks: Int
    public var losts: Int
    /// Seconds from the first frame.
    public var shotTimesSec: [Double]
}

public enum HandReplay {
    /// iPhone 12 portrait (390 x 844 pt), used when a header has no `viewAspect`.
    public static let fallbackViewAspect: Float = 390.0 / 844.0

    public static func run(
        _ recording: HandRecording, config: GunTriggerConfig = GunTriggerConfig(), minConfidence: Float = 0.3
    ) -> ReplaySummary {
        let aspect = recording.header.viewAspect.map { Float($0) } ?? fallbackViewAspect
        var trigger = GunTrigger(config: config)
        var handFrames = 0
        var shots = 0
        var cocks = 0
        var losts = 0
        var shotTimes: [Double] = []
        let start = recording.frames.first?.t ?? 0

        for frame in recording.frames {
            // MediaPipe's 3D points when the frame has them (step 0f), else Vision's 2D ones.
            let sample = frame.mp?.sample(timeSec: frame.t, pose: frame.pose)
                ?? frame.vis?.sample(timeSec: frame.t, pose: frame.pose, viewAspect: aspect, minConfidence: minConfidence)
            if sample != nil { handFrames += 1 }
            for event in trigger.update(sample, nowSec: frame.t).events {
                switch event {
                case .shot:
                    shots += 1
                    shotTimes.append(frame.t - start)
                case .cock: cocks += 1
                case .lost: losts += 1
                }
            }
        }

        let duration = (recording.frames.last?.t ?? start) - start
        let rate = duration > 0 ? Double(recording.frames.count - 1) / duration : 0
        return ReplaySummary(
            lines: recording.lineCount, badLines: recording.badLines, frames: recording.frames.count,
            handFrames: handFrames, durationSec: duration, rateHz: rate, shots: shots, cocks: cocks, losts: losts,
            shotTimesSec: shotTimes)
    }
}
