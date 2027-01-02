import Foundation
import Testing
@testable import Core

private let camera = CameraInfo(fx: 1000, fy: 1000, cx: 640, cy: 360, width: 1280, height: 720)
private let portrait = PortraitCamera(camera: camera, viewAspect: 390.0 / 844.0)

private func view(
    confidence: @escaping (Int, Int) -> DepthConfidence = { _, _ in .high }, metres: @escaping (Int, Int) -> Float?
) -> DepthView {
    DepthView(width: 256, height: 192, metres: metres, confidence: confidence)
}

/// 21 hand points, all in the middle but for the palm's.
private func hand(palm: [Vec2]) -> [Vec2] {
    var points = [Vec2](repeating: Vec2(0.5, 0.5), count: HandLandmark.count)
    for (index, point) in zip(DepthProbe.palmIndices, palm) { points[index] = point }
    return points
}

@Suite struct DepthProbeTests {
    @Test func aWallReadsItsDistance() throws {
        let r = try #require(DepthProbe.read(at: Vec2(0.5, 0.5), radius: 2, in: view { _, _ in 3 }))
        #expect(r.metres == 3)
        #expect(r.spreadM == 0)
        #expect(r.confidence == .high)
    }

    @Test func aFewWrongPixelsDoNotMoveTheMedian() throws {
        let noisy = view { x, y -> Float? in (x + y) % 5 == 0 ? Float(0.2) : Float(2) }
        let r = try #require(DepthProbe.read(at: Vec2(0.5, 0.5), radius: 2, in: noisy))
        #expect(r.metres == 2)
        #expect(r.spreadM > 1.7)
    }

    @Test func pixelsBelowTheWantedConfidenceAreLeftOut() throws {
        let half = view(confidence: { x, _ in x < 128 ? .low : .high }) { x, _ in x < 128 ? 1 : 4 }
        let r = try #require(DepthProbe.read(at: Vec2(0.5, 0.5), radius: 2, in: half, minConfidence: .medium))
        #expect(r.metres == 4)
        #expect(DepthProbe.read(at: Vec2(0.2, 0.5), radius: 2, in: half, minConfidence: .medium) == nil)
    }

    @Test func offThePictureOrWithoutAReadingThereIsNothing() {
        let wall = view { _, _ in 3 }
        for p in [Vec2(-0.1, 0.5), Vec2(1, 0.5), Vec2(0.5, 1.2)] {
            #expect(DepthProbe.read(at: p, radius: 1, in: wall) == nil)
        }
        #expect(DepthProbe.read(at: Vec2(0.999, 0.999), radius: 2, in: wall)?.metres == 3)
        #expect(DepthProbe.read(at: Vec2(0.5, 0.5), radius: 1, in: view { _, _ in nil }) == nil)
        #expect(DepthProbe.read(at: Vec2(0.5, 0.5), radius: 1, in: view { _, _ in .nan }) == nil)
    }

    /// The landscape picture turns a quarter clockwise onto the screen: its left is the screen's
    /// top, its top the screen's right.
    @Test func screenPointsLandOnTheRightPartOfTheMap() {
        #expect(abs(portrait.sensorPoint(viewport: Vec2(0.5, 0.5)).x - 0.5) < 1e-5)
        #expect(portrait.sensorPoint(viewport: Vec2(0.5, 0.95)).x < 0.1)
        #expect(portrait.sensorPoint(viewport: Vec2(0.95, 0.5)).y < 0.2)
        // The same turn as MediaPipe's points take on the way in.
        let sensor = Vec2(0.3, 0.6)
        let onScreen = ViewportMapping.aspectFill(
            ViewportMapping.uprightFromSensor(sensor), imageAspect: portrait.uprightAspect, viewAspect: portrait.viewAspect)
        let back = portrait.sensorPoint(viewport: onScreen)
        #expect(abs(back.x - sensor.x) < 1e-5)
        #expect(abs(back.y - sensor.y) < 1e-5)
    }

    @Test func thePalmIsReadWhereTheHandIs() throws {
        // A hand at 0.4 m in the lower right of the screen, a wall at 3 m elsewhere.
        let palm = [Vec2(0.80, 0.15), Vec2(0.75, 0.25), Vec2(0.80, 0.26), Vec2(0.85, 0.25), Vec2(0.90, 0.23)]
        let centre = portrait.sensorPoint(viewport: Vec2(0.82, 0.22))
        let scene = view { x, y -> Float? in
            let dx = Float(x) / 256 - centre.x
            let dy = Float(y) / 192 - centre.y
            return abs(dx) < 0.12 && abs(dy) < 0.12 ? Float(0.4) : Float(3)
        }
        let r = try #require(DepthProbe.palm(viewport: hand(palm: palm), camera: portrait, in: scene))
        #expect(abs(r.metres - 0.4) < 1e-6)
        #expect(r.points == 5)
        // A map that is shifted against the picture misses part of the hand, and says so.
        let shifted = view { x, y in scene.metres(x, y + 30) }
        #expect(DepthProbe.palm(viewport: hand(palm: palm), camera: portrait, in: shifted).map { $0.points < 5 } ?? true)
    }

    @Test func aPalmMostlyOffTheScreenIsNotRead() {
        let palm = [Vec2(0.9, -0.8), Vec2(0.9, -0.6), Vec2(0.9, -0.5), Vec2(0.5, 0.1), Vec2(0.5, 0.1)]
        #expect(DepthProbe.palm(viewport: hand(palm: palm), camera: portrait, in: view { _, _ in 0.4 }) == nil)
        #expect(DepthProbe.palm(viewport: [], camera: portrait, in: view { _, _ in 0.4 }) == nil)
    }

    @Test func aLineRoundTripsAndStaysSmall() throws {
        let reading = DepthReading(metres: 2.98, spreadM: 0.01, confidence: .high, points: 1)
        let line = DepthLine(t: 12.5, middle: reading, palm: nil, handSizeM: 0.36, hz: 60, ms: 0.4, fps: 59.8, heat: 1, people: true)
        let text = line.jsonLine()
        #expect(!text.contains("\n"))
        #expect(text.utf8.count < 400)
        #expect(try JSONDecoder().decode(DepthLine.self, from: Data(text.utf8)) == line)
    }
}
