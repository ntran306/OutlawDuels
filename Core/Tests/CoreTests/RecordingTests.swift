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

    @Test func headerSaysWhichTrackerRanAndWhyNotABetterOne() throws {
        let header = RecordingHeader(
            camera: camera, device: "iPhone13,2", viewAspect: 0.46, label: nil, app: nil, os: nil,
            tracker: HandTrackerStatus(engine: .vision, problem: "could not start"))
        let decoded = try JSONDecoder().decode(RecordingHeader.self, from: Data(header.jsonLine().utf8))
        #expect(decoded.hand == "vision")
        #expect(decoded.handProblem == "could not start")
        // A recording from before 2027-01-02 has neither.
        let old = #"{"v":1,"intrinsics":[1,1,1,1],"imageSize":[2,2],"device":"x"}"#
        #expect(try JSONDecoder().decode(RecordingHeader.self, from: Data(old.utf8)).hand == nil)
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

/// A MediaPipe hand whose 3D shape is `makeHand`'s, turned 40 degrees about x so it has depth.
private func mediaPipeHand(trigger: Float, score: Float = 0.95) -> MediaPipeHandRecord {
    let hand = makeHand(trigger: trigger)
    let c = Float(cos(0.7)), s = Float(sin(0.7))
    let world = hand.worldM.map { [$0.x, c * $0.y - s * $0.z, s * $0.y + c * $0.z] }
    return MediaPipeHandRecord(vp: hand.viewport.map { [$0.x, $0.y] }, w: world, score: score, right: true)
}

@Suite struct MediaPipeRecordTests {
    @Test func measuresComeFromThe3DPointsWhateverTheTurn() throws {
        let sample = try #require(mediaPipeHand(trigger: 0.68).sample(timeSec: 2, pose: .identity))
        let m = try #require(GunGesture.measure(sample))
        #expect(abs(m.trigger - 0.68) < 1e-3)
        #expect(abs(m.straight - 1) < 1e-3)
        #expect(sample.worldM.contains { abs($0.z) > 0.01 })
        #expect(sample.captureTimeSec == 2)
    }

    @Test func incompleteOrLowScoreRecordsGiveNoSample() {
        var short = mediaPipeHand(trigger: 0.68)
        short.w.removeLast()
        #expect(short.sample(timeSec: 0, pose: .identity) == nil)
        var flat = mediaPipeHand(trigger: 0.68)
        flat.w[3] = [0, 0]
        #expect(flat.sample(timeSec: 0, pose: .identity) == nil)
        var bad = mediaPipeHand(trigger: 0.68)
        bad.vp[8] = [.nan, 0.5]
        #expect(bad.sample(timeSec: 0, pose: .identity) == nil)
        #expect(mediaPipeHand(trigger: 0.68, score: 0.2).sample(timeSec: 0, pose: .identity, minScore: 0.5) == nil)
    }

    @Test func aFrameWithMediaPipeRoundTrips() throws {
        let frame = RecordingFrame(t: 5, pose: .identity, vis: nil, track: 2, mp: mediaPipeHand(trigger: 0.68))
        let line = frame.jsonLine()
        #expect(line.utf8.count <= 1800)
        let decoded = try JSONDecoder().decode(RecordingFrame.self, from: Data(line.utf8))
        let mp = try #require(decoded.mp)
        for (a, b) in zip(mp.w.joined(), frame.mp!.w.joined()) { #expect(abs(a - b) < 1e-5) }
        for (a, b) in zip(mp.vp.joined(), frame.mp!.vp.joined()) { #expect(abs(a - b) < 1e-4) }
        #expect(mp.right)
        #expect(decoded.vis == nil)
    }

    @Test func replayUsesMediaPipeWhenAFrameHasIt() throws {
        var frames: [RecordingFrame] = []
        var t = 0.0
        func add(_ count: Int, _ trigger: Float) {
            for _ in 0..<count {
                // Vision says cocked all along; only MediaPipe sees the drops.
                frames.append(RecordingFrame(
                    t: t, pose: .identity, vis: visionHand(trigger: 0.68, aspect: aspect), track: 2,
                    mp: mediaPipeHand(trigger: trigger)))
                t += 1.0 / 30
            }
        }
        for _ in 0..<4 {
            add(8, 0.68)
            add(4, 0.25)
        }
        let recording = try HandReplayReader.parse(recordingText(frames))
        #expect(HandReplay.run(recording).shots == 4)
    }
}

@Suite struct SensorTurnTests {
    @Test func sensorCornersLandWhereThePortraitCameraPutsThem() {
        // Sensor top-left is screen top-right; sensor top-right is screen bottom-right.
        #expect(ViewportMapping.uprightFromSensor(Vec2(0, 0)) == Vec2(1, 1))
        #expect(ViewportMapping.uprightFromSensor(Vec2(1, 0)) == Vec2(1, 0))
        #expect(ViewportMapping.uprightFromSensor(Vec2(0, 1)) == Vec2(0, 1))
    }

    @Test func agreesWithPortraitCameraForAnyPixel() throws {
        let portrait = PortraitCamera(camera: camera, viewAspect: aspect)
        for (x, y): (Float, Float) in [(0.2, 0.3), (0.5, 0.5), (0.9, 0.1), (0.35, 0.8)] {
            let px = Double(x) * Double(camera.width)
            let py = Double(y) * Double(camera.height)
            let direction = Vec3(
                Float((px - camera.cx) / camera.fx), Float(-(py - camera.cy) / camera.fy), -1)
            let expected = try #require(portrait.viewport(cameraDirection: direction))
            let upright = ViewportMapping.uprightFromSensor(Vec2(x, y))
            let got = ViewportMapping.aspectFill(
                upright, imageAspect: Float(camera.height) / Float(camera.width), viewAspect: aspect)
            #expect(abs(got.x - expected.x) < 1e-4)
            #expect(abs(got.y - expected.y) < 1e-4)
        }
    }
}

@Suite struct ViewportZoomTests {
    @Test func theCentreStaysAndEdgesMoveOut() {
        #expect(ViewportZoom.screen(Vec2(0.5, 0.5), zoom: 2) == Vec2(0.5, 0.5))
        #expect(ViewportZoom.screen(Vec2(0.75, 0.25), zoom: 2) == Vec2(1.0, 0.0))
        #expect(ViewportZoom.screen(Vec2(0.3, 0.9), zoom: 1) == Vec2(0.3, 0.9))
    }

    @Test func viewportUndoesScreen() {
        for zoom: Float in ViewportZoom.steps {
            let p = Vec2(0.31, 0.72)
            let back = ViewportZoom.viewport(screen: ViewportZoom.screen(p, zoom: zoom), zoom: zoom)
            #expect(abs(back.x - p.x) < 1e-6 && abs(back.y - p.y) < 1e-6)
        }
    }

    @Test func clampingHappensOnTheZoomedScreen() {
        // At 2x, viewport 0.2 is screen -0.1: off the screen, pulled to the margin.
        let off = ViewportZoom.clampOnScreen(Vec2(0.2, 0.5), zoom: 2, margin: 0.03)
        #expect(off.moved)
        #expect(abs(ViewportZoom.screen(off.point, zoom: 2).x - 0.03) < 1e-6)
        let on = ViewportZoom.clampOnScreen(Vec2(0.2, 0.5), zoom: 1, margin: 0.03)
        #expect(!on.moved)
        #expect(abs(on.point.x - 0.2) < 1e-6 && abs(on.point.y - 0.5) < 1e-6)
    }

    @Test func nearestStep() {
        #expect(ViewportZoom.step(nearest: 1.3) == 1.25)
        #expect(ViewportZoom.step(nearest: 9) == 2.0)
        #expect(ViewportZoom.step(nearest: 0) == 1.0)
    }
}
