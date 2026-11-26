import Foundation
import Testing
@testable import Core

/// A recorded Vision hand whose 2D measures equal `makeHand`'s (GunTests.swift):
/// `makeHand` keeps z = 0, so dividing x by the aspect inverts `ViewportMapping.isotropic`.
private func visionHand(trigger: Float, curl: Float = 0.9, aspect: Float, conf: Float = 0.9) -> VisionHandRecord {
    let hand = makeHand(trigger: trigger, curl: curl)
    return VisionHandRecord(
        vp: hand.worldM.map { [$0.x / aspect, $0.y] },
        conf: [Float](repeating: conf, count: 21), right: true, score: conf)
}

private let camera = CameraInfo(fx: 1000, fy: 1000, cx: 640, cy: 360, width: 1280, height: 720)
private let aspect: Float = 390.0 / 844.0

private func recordingText(_ frames: [RecordingFrame], extraLines: [String] = []) -> String {
    let header = RecordingHeader(
        camera: camera, device: "iPhone13,2", viewAspect: Double(aspect), label: "test", app: "0.0.1 (1)", os: "26.6.1")
    return ([header.jsonLine()] + frames.map { $0.jsonLine() } + extraLines).joined(separator: "\n") + "\n"
}

@Suite struct RecordingFormatTests {
    @Test func frameLineRoundTripsWithinRounding() throws {
        let pose = Pose(position: Vec3(0.1234567, -1.5, 2), rotation: Quat(x: 0.1, y: -0.2, z: 0.3, w: 0.927))
        let frame = RecordingFrame(t: 1234.56789, pose: pose, vis: visionHand(trigger: 0.68, aspect: aspect), track: 2)
        let line = frame.jsonLine()
        let decoded = try JSONDecoder().decode(RecordingFrame.self, from: Data(line.utf8))
        #expect(abs(decoded.t - frame.t) < 1e-4)
        for (a, b) in zip(decoded.cam, frame.cam) { #expect(abs(a - b) < 1e-5) }
        let vis = try #require(decoded.vis)
        for (a, b) in zip(vis.vp.joined(), frame.vis!.vp.joined()) { #expect(abs(a - b) < 1e-4) }
        #expect(vis.right)
        #expect(decoded.mp == nil)
        #expect(decoded.track == 2)
    }

    @Test func aFullLineStaysUnderTheSizeBudget() {
        let frame = RecordingFrame(t: 99999.9999, pose: .identity, vis: visionHand(trigger: 0.68, aspect: aspect), track: 2)
        #expect(frame.jsonLine().utf8.count <= 1200)
    }

    @Test func frameWithoutAHandWritesNull() throws {
        let line = RecordingFrame(t: 1, pose: .identity, vis: nil, track: 1).jsonLine()
        #expect(line.contains("\"vis\":null"))
        let decoded = try JSONDecoder().decode(RecordingFrame.self, from: Data(line.utf8))
        #expect(decoded.vis == nil)
    }

    @Test func nonFiniteNumbersKeepTheLineValid() throws {
        let pose = Pose(position: Vec3(.nan, .infinity, 0), rotation: .identity)
        let line = RecordingFrame(t: .nan, pose: pose, vis: nil, track: 0).jsonLine()
        let decoded = try JSONDecoder().decode(RecordingFrame.self, from: Data(line.utf8))
        #expect(decoded.cam[0] == 0)
        #expect(!line.contains("-0.0000"))
    }

    @Test func headerLineRoundTrips() throws {
        let header = RecordingHeader(camera: camera, device: "iPhone13,2", viewAspect: 0.46, label: "drops_right", app: nil, os: nil)
        let decoded = try JSONDecoder().decode(RecordingHeader.self, from: Data(header.jsonLine().utf8))
        #expect(decoded == header)
        #expect(decoded.intrinsics == [1000, 1000, 640, 360])
    }
}

@Suite struct HandReplayReaderTests {
    @Test func parsesEveryLineAndCountsBadOnes() throws {
        let frames = (0..<30).map { RecordingFrame(t: Double($0) / 30, pose: .identity, vis: nil, track: 2) }
        let text = recordingText(frames, extraLines: ["{not json", "", "{\"t\":1}"])
        let recording = try HandReplayReader.parse(text)
        #expect(recording.frames.count == 30)
        #expect(recording.lineCount == 32)
        #expect(recording.badLines == 2)
        #expect(recording.header.label == "test")
    }

    @Test func windowsLineEndingsParse() throws {
        let frames = (0..<5).map { RecordingFrame(t: Double($0), pose: .identity, vis: nil, track: 2) }
        let text = recordingText(frames).replacingOccurrences(of: "\n", with: "\r\n")
        let recording = try HandReplayReader.parse(text)
        #expect(recording.frames.count == 5)
        #expect(recording.badLines == 0)
    }

    @Test func missingHeaderIsAnError() {
        #expect(throws: HandReplayError.missingHeader) { try HandReplayReader.parse("") }
        #expect(throws: HandReplayError.missingHeader) { try HandReplayReader.parse("{\"t\":1,\"cam\":[0,0,0,0,0,0,1],\"track\":2}\n") }
    }

    @Test func newerVersionIsAnError() {
        #expect(throws: HandReplayError.unsupportedVersion(2)) {
            try HandReplayReader.parse("{\"v\":2,\"intrinsics\":[1,1,1,1],\"imageSize\":[1,1],\"device\":\"x\"}\n")
        }
    }
}

@Suite struct HandReplayTests {
    @Test func liveSampleRuleMatchesTheGunMeasures() throws {
        let sample = try #require(visionHand(trigger: 0.68, aspect: aspect).sample(
            timeSec: 0, pose: .identity, viewAspect: aspect, minConfidence: 0.3))
        let m = try #require(GunGesture.measure(sample))
        #expect(abs(m.trigger - 0.68) < 1e-3)
        #expect(abs(m.straight - 1) < 1e-3)
    }

    @Test func aWeakRequiredJointDropsTheSample() {
        var hand = visionHand(trigger: 0.68, aspect: aspect)
        hand.conf[HandLandmark.indexTip] = 0.2
        #expect(hand.sample(timeSec: 0, pose: .identity, viewAspect: aspect, minConfidence: 0.3) == nil)
        // A weak curled finger is accepted.
        var curled = visionHand(trigger: 0.68, aspect: aspect)
        curled.conf[HandLandmark.ringTip] = 0.1
        #expect(curled.sample(timeSec: 0, pose: .identity, viewAspect: aspect, minConfidence: 0.3) != nil)
    }

    /// Ten thumb drops, a hand-out-of-view gap and a cocked hold, at 30 Hz.
    @Test func tenThumbDropsGiveTenShots() throws {
        var frames: [RecordingFrame] = []
        var t = 0.0
        func add(_ count: Int, _ vis: VisionHandRecord?) {
            for _ in 0..<count {
                frames.append(RecordingFrame(t: t, pose: .identity, vis: vis, track: 2))
                t += 1.0 / 30
            }
        }
        let cocked = visionHand(trigger: 0.68, aspect: aspect)
        let pulled = visionHand(trigger: 0.18, aspect: aspect)
        for _ in 0..<10 {
            add(8, cocked)
            add(4, pulled)
        }
        add(15, nil)          // hand out of view for 0.5 s
        add(90, cocked)       // held cocked for 3 s: no shot

        let recording = try HandReplayReader.parse(recordingText(frames))
        let summary = HandReplay.run(recording)
        #expect(summary.shots == 10)
        #expect(summary.cocks == 11)
        #expect(summary.losts == 1)
        #expect(summary.frames == frames.count)
        #expect(summary.handFrames == frames.count - 15)
        #expect(summary.badLines == 0)
        #expect(abs(summary.rateHz - 30) < 0.1)
        #expect(summary.shotTimesSec.count == 10)
    }
}
