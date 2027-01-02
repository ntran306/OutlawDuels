import Foundation
import Testing
@testable import Core

private let camera = CameraInfo(fx: 1000, fy: 1000, cx: 640, cy: 360, width: 1280, height: 720)
private let portrait = PortraitCamera(camera: camera, viewAspect: 390.0 / 844.0)

/// A hand in camera space with the index finger pointing along `direction` from `tip`, the
/// wrist straight behind the knuckle, the other knuckles to the side. Returns the sample
/// MediaPipe would give: image points through the camera, world points around their centre
/// in MediaPipe's axes.
private func hand(
    tip: Vec3, direction: Vec3, thumbDown: Bool = false, zSign: Float = 1, score: Float = 0.95
) -> HandPoseSample {
    let d = direction.normalized
    var up = Vec3(0, 1, 0)
    if abs(d.dot(up)) > 0.9 { up = Vec3(1, 0, 0) }
    let side = d.cross(up).normalized
    let u = side.cross(d).normalized
    var c = [Vec3](repeating: .zero, count: 21)
    c[8] = tip
    c[7] = tip - d * 0.025
    c[6] = tip - d * 0.055
    c[5] = tip - d * 0.090
    c[0] = c[5] - d * 0.080
    c[9] = c[5] - side * 0.022 - d * 0.004
    c[13] = c[5] - side * 0.042 - d * 0.010
    c[17] = c[5] - side * 0.060 - d * 0.018
    for (k, base) in [(10, 9), (14, 13), (18, 17)] {
        c[k] = c[base] - u * 0.03
        c[k + 1] = c[k] - d * 0.02
        c[k + 2] = c[k + 1] + u * 0.01
    }
    c[12] = c[11] + u * 0.01
    c[1] = c[0] + side * 0.03 + u * 0.02
    c[2] = c[1] + d * 0.03 + u * 0.02
    c[3] = c[2] + d * 0.025 + u * (thumbDown ? -0.02 : 0.02)
    c[4] = c[3] + d * 0.02 + u * (thumbDown ? -0.03 : 0.015)
    var centre = Vec3.zero
    for p in c { centre = centre + p }
    centre = centre / 21
    let viewport = c.map { portrait.viewport(cameraDirection: $0) ?? Vec2(-9, -9) }
    let world = c.map { p -> Vec3 in
        let r = p - centre
        return Vec3(r.x, -r.y, -r.z / zSign)
    }
    return HandPoseSample(
        captureTimeSec: 0, worldFromCamera: .identity, isRightHand: true, score: score,
        viewport: viewport, worldM: world)
}

private func degrees(_ a: Vec3, _ b: Vec3) -> Double {
    Double(acos(max(-1, min(1, a.normalized.dot(b.normalized))))) * 180 / .pi
}

@Suite struct FingerRayTests {
    @Test func aFingerPointingAheadGivesItsOwnRay() throws {
        let tip = Vec3(0.06, -0.08, -0.32)
        let s = try #require(FingerRay.solve(hand(tip: tip, direction: Vec3(0, 0, -1)), camera: portrait))
        #expect(degrees(s.directionCamera, Vec3(0, 0, -1)) < 0.3)
        // Knuckles 9 to 11 cm and the wrist 17 cm behind the tip, towards the lens.
        #expect(abs(s.palmDepthM - (0.32 - (0.170 + 0.090 + 0.094 + 0.100 + 0.108) / 5)) < 0.005)
        #expect((s.tipCamera - tip).length < 0.002)
        #expect(abs(s.depthM - 0.32) < 0.002)
        #expect(s.rmsPx < 0.5)
        #expect(s.quality > 0.9)
    }

    @Test func turningTheFingerTurnsTheRay() throws {
        for (yaw, pitch) in [(20.0, 0.0), (-15.0, 10.0), (5.0, -12.0)] {
            let y = yaw * .pi / 180
            let p = pitch * .pi / 180
            let d = Vec3(Float(sin(y) * cos(p)), Float(sin(p)), Float(-cos(y) * cos(p)))
            let s = try #require(FingerRay.solve(hand(tip: Vec3(-0.03, 0.05, -0.40), direction: d), camera: portrait))
            #expect(degrees(s.directionCamera, d) < 0.3)
        }
    }

    @Test func theThumbDoesNotMoveTheRay() throws {
        let tip = Vec3(0.02, -0.05, -0.30)
        let d = Vec3(0.2, 0.1, -1)
        let up = try #require(FingerRay.solve(hand(tip: tip, direction: d), camera: portrait))
        let down = try #require(FingerRay.solve(hand(tip: tip, direction: d, thumbDown: true), camera: portrait))
        #expect(degrees(up.directionCamera, down.directionCamera) < 0.01)
        #expect((up.tipCamera - down.tipCamera).length < 1e-4)
    }

    @Test func theZSignSettingUndoesAFlippedDepthAxis() throws {
        let tip = Vec3(0.04, -0.06, -0.35)
        let d = Vec3(0.3, 0, -1)
        let flipped = hand(tip: tip, direction: d, zSign: -1)
        var config = FingerRayConfig()
        config.zSign = -1
        let s = try #require(FingerRay.solve(flipped, camera: portrait, config: config))
        #expect(degrees(s.directionCamera, d) < 0.3)
    }

    @Test func outOfRangeOrBadFitsAreRefused() {
        #expect(FingerRay.solve(hand(tip: Vec3(0, 0, -1.4), direction: Vec3(0, 0, -1)), camera: portrait) == nil)
        var mangled = hand(tip: Vec3(0.05, -0.05, -0.30), direction: Vec3(0, 0, -1))
        mangled.viewport[0] = mangled.viewport[0] + Vec2(0.08, 0.05)
        mangled.viewport[17] = mangled.viewport[17] - Vec2(0.07, 0.02)
        #expect(FingerRay.solve(mangled, camera: portrait) == nil)
        var short = hand(tip: Vec3(0.05, -0.05, -0.30), direction: Vec3(0, 0, -1))
        short.worldM.removeLast()
        #expect(FingerRay.solve(short, camera: portrait) == nil)
    }

    @Test func aBentFingerLowersTheQuality() throws {
        var bent = hand(tip: Vec3(0.05, -0.05, -0.30), direction: Vec3(0, 0, -1))
        // Pull the middle joints sideways in the shape: straightness drops, the fit stays fine.
        bent.worldM[6] = bent.worldM[6] + Vec3(0.02, 0, 0)
        bent.worldM[7] = bent.worldM[7] + Vec3(0.025, 0, 0)
        let straight = try #require(FingerRay.solve(hand(tip: Vec3(0.05, -0.05, -0.30), direction: Vec3(0, 0, -1)), camera: portrait))
        let s = FingerRay.solve(bent, camera: portrait)
        #expect((s?.quality ?? 0) < straight.quality)
    }

    @Test func theRayMovesIntoTheRoomWithTheCamera() throws {
        let s = try #require(FingerRay.solve(hand(tip: Vec3(0, 0, -0.3), direction: Vec3(0, 0, -1)), camera: portrait))
        let pose = Pose(position: Vec3(1, 1.5, 2), rotation: Quat.axisAngle(Vec3(0, 1, 0), .pi / 2))
        let ray = s.ray(cameraPose: pose)
        // Turned 90 degrees left about up: camera -Z becomes room -X.
        #expect((ray.origin - Vec3(0.7, 1.5, 2)).length < 0.003)
        #expect(degrees(ray.direction, Vec3(-1, 0, 0)) < 0.3)
    }

    @Test func helpersSolveTheirSmallProblems() throws {
        let axis = try #require(FingerRay.principalAxis([Vec3(0, 0, 0), Vec3(1, 1, 0), Vec3(2, 2, 0), Vec3(3, 3, 0)]))
        #expect(degrees(axis, Vec3(1, 1, 0)) < 0.01 || degrees(axis, Vec3(-1, -1, 0)) < 0.01)
        #expect(FingerRay.principalAxis([Vec3(1, 1, 1), Vec3(1, 1, 1)]) == nil)
        #expect(FingerRay.solve3([[2, 0, 0], [0, 4, 0], [0, 0, 5]], [2, 8, 10]) == [1, 2, 2])
        #expect(FingerRay.solve3([[1, 2, 3], [2, 4, 6], [1, 1, 1]], [1, 2, 3]) == nil)
    }

    @Test func configComesFromTuning() {
        var t = Tuning()
        t.aimFingerLineWeight = 0.6
        t.aimFingerZSign = -1
        t.aimFingerMaxRmsPx = 20
        let c = FingerRayConfig(tuning: t)
        #expect(abs(c.lineWeight - 0.6) < 1e-6)
        #expect(abs(c.palmWeight - 0.4) < 1e-6)
        #expect(c.zSign == -1)
        #expect(c.maxRmsPx == 20)
        #expect(FingerRayConfig(tuning: Tuning()) == FingerRayConfig())
    }
}

@Suite struct AimSourceSelectorTests {
    @Test func takesTheFingerAfter200msOfGoodQuality() {
        var s = AimSourceSelector()
        #expect(s.update(fingerQuality: 0.9, nowSec: 0) == .sight)
        #expect(s.update(fingerQuality: 0.9, nowSec: 0.15) == .sight)
        #expect(s.update(fingerQuality: 0.9, nowSec: 0.20) == .finger)
    }

    @Test func aDipInQualityRestartsTheWait() {
        var s = AimSourceSelector()
        s.update(fingerQuality: 0.9, nowSec: 0)
        s.update(fingerQuality: 0.5, nowSec: 0.1)
        #expect(s.update(fingerQuality: 0.9, nowSec: 0.2) == .sight)
        #expect(s.update(fingerQuality: 0.9, nowSec: 0.41) == .finger)
    }

    @Test func dropsToSightAfter150msOfLowQualityOrThreeMissingResults() {
        var low = AimSourceSelector()
        low.update(fingerQuality: 0.9, nowSec: 0)
        low.update(fingerQuality: 0.9, nowSec: 0.2)
        #expect(low.update(fingerQuality: 0.3, nowSec: 0.3) == .finger)
        #expect(low.update(fingerQuality: 0.5, nowSec: 0.40) == .finger)   // between: hold
        #expect(low.update(fingerQuality: 0.3, nowSec: 0.42) == .finger)
        #expect(low.update(fingerQuality: 0.3, nowSec: 0.58) == .sight)

        var gone = AimSourceSelector()
        gone.update(fingerQuality: 0.9, nowSec: 0)
        gone.update(fingerQuality: 0.9, nowSec: 0.2)
        #expect(gone.update(fingerQuality: nil, nowSec: 0.22) == .finger)
        #expect(gone.update(fingerQuality: nil, nowSec: 0.24) == .finger)
        #expect(gone.update(fingerQuality: nil, nowSec: 0.26) == .sight)
    }

    @Test func aSwitchBlendsOver120ms() {
        var s = AimSourceSelector()
        let sight = Vec3(0, 0, -1)
        let finger = Vec3(1, 0, -1).normalized
        _ = s.blend(sight, nowSec: 0.1)
        s.update(fingerQuality: 0.9, nowSec: 0.1)
        #expect(s.update(fingerQuality: 0.9, nowSec: 0.35) == .finger)   // switch at 0.35
        let start = s.blend(finger, nowSec: 0.35)
        #expect(degrees(start, sight) < 0.01)
        let half = s.blend(finger, nowSec: 0.41)
        #expect(degrees(half, sight) > 15 && degrees(half, finger) > 15)
        let done = s.blend(finger, nowSec: 0.48)
        #expect(degrees(done, finger) < 0.01)
    }
}

@Suite struct LandingTrackerTests {
    private let ray = Ray(origin: Vec3(0, 1.4, 0), direction: Vec3(0, 0, -1))

    @Test func aTargetOnTheRayWins() {
        let tracker = LandingTracker()
        let disc = TargetDisc(id: 1, centre: Vec3(0, 1.4, -3), normal: Vec3(0, 0, 1), radius: 0.25)
        let landing = tracker.landing(ray, discs: [disc], nowSec: 0)
        #expect(landing.kind == .rangeTarget)
        #expect(abs(landing.rangeM - 3) < 1e-4)
    }

    @Test func aFreshSurfaceGivesTheRangeThenItIsHeldThenTheFallback() {
        var tracker = LandingTracker()
        #expect(tracker.wantsCast(nowSec: 0))
        tracker.castDone(SurfaceHit(point: Vec3(0, 1.4, -4), normal: Vec3(0, 0, 1), rangeM: 4), nowSec: 0)
        #expect(!tracker.wantsCast(nowSec: 0.01))
        let fresh = tracker.landing(ray, nowSec: 0.3)
        #expect(fresh.kind == .surface)
        #expect(abs(fresh.rangeM - 4) < 1e-4)
        let held = tracker.landing(ray, nowSec: 0.8)
        #expect(held.kind == .none)
        #expect(abs(held.rangeM - 4) < 1e-4)
        let old = tracker.landing(ray, nowSec: 1.2)
        #expect(abs(old.rangeM - 6) < 1e-4)
        #expect(abs(old.point.z + 6) < 1e-4)
    }

    @Test func aSurfaceTooCloseIsIgnored() {
        var tracker = LandingTracker()
        tracker.castDone(SurfaceHit(point: Vec3(0, 1.4, -0.3), normal: Vec3(0, 0, 1), rangeM: 0.3), nowSec: 0)
        #expect(abs(tracker.landing(ray, nowSec: 0.1).rangeM - 6) < 1e-4)
    }

    @Test func fallbackAndHoldComeFromTuning() {
        var t = Tuning()
        t.aimLandingFallbackM = 4
        t.aimLandingHoldMs = 500
        let tracker = LandingTracker(tuning: t)
        #expect(tracker.fallbackM == 4)
        #expect(abs(tracker.rangeHoldSec - 0.5) < 1e-9)
    }
}

@Suite struct RoomAimOriginTests {
    @Test func theShotRayStartsAtTheFilteredFingertip() throws {
        var filter = RoomAimFilter()
        var t = 0.0
        for _ in 0..<10 {
            filter.update(
                direction: Vec3(0, 0, -1), cameraPose: .identity, timeSec: t, trigger: 0.68,
                origin: Vec3(0.05, -0.1, -0.3))
            t += 1.0 / 30
        }
        let ray = try #require(filter.shotRay(nowSec: t))
        #expect((ray.origin - Vec3(0.05, -0.1, -0.3)).length < 1e-3)
        let predicted = try #require(filter.predictedOrigin(at: t))
        #expect((predicted - Vec3(0.05, -0.1, -0.3)).length < 1e-3)
    }

    @Test func withoutAnOriginTheRayStartsAtTheCamera() throws {
        var filter = RoomAimFilter()
        let pose = Pose(position: Vec3(1, 2, 3), rotation: .identity)
        filter.update(direction: Vec3(0, 0, -1), cameraPose: pose, timeSec: 0, trigger: 0.68)
        #expect(try #require(filter.shotRay(nowSec: 0)).origin == Vec3(1, 2, 3))
        #expect(filter.predictedOrigin(at: 0) == nil)
    }

    @Test func fingerConfigUsesItsOwnDirectionNoise() {
        var t = Tuning()
        t.aimFingerSigmaZRad = 0.02
        t.aimFingerSigmaARadS2 = 2
        let c = RoomAimConfig.finger(tuning: t)
        #expect(c.sigmaZRad == 0.02)
        #expect(c.sigmaARadS2 == 2)
        #expect(c.history == RoomAimConfig(tuning: t).history)
    }
}
