import Foundation
import Testing
@testable import Core

/// iPhone 12 rear camera at the AR video format the app asks for: 1920 x 1440 landscape.
/// The intrinsics are round numbers near the device's, for tests only.
private let testCamera = CameraInfo(fx: 1500, fy: 1500, cx: 960, cy: 720, width: 1920, height: 1440)
private let portrait = PortraitCamera(camera: testCamera, viewAspect: 390.0 / 844.0)

private func close(_ a: Float, _ b: Float, _ tol: Float = 1e-4) -> Bool { abs(a - b) <= tol }
private func close(_ a: Vec3, _ b: Vec3, _ tol: Float = 1e-4) -> Bool { (a - b).length <= tol }
private func close(_ a: Vec2, _ b: Vec2, _ tol: Float = 1e-4) -> Bool { (a - b).length <= tol }

@Suite struct AimAnglesTests {
    @Test(arguments: [(-3.0, 0.0), (-1.2, 0.4), (0.0, 0.0), (0.7, -0.9), (2.5, 1.2), (3.1, -0.2)] as [(Float, Float)])
    func roundTrip(yaw: Float, pitch: Float) {
        let d = AimAngles.direction(yawRad: yaw, pitchRad: pitch)
        #expect(close(d.length, 1, 1e-5))
        let back = AimAngles.angles(of: d)
        #expect(close(back.yawRad, yaw, 1e-4))
        #expect(close(back.pitchRad, pitch, 1e-4))
    }

    /// §5: yaw 0 pitch 0 is forward (-Z); yaw follows `Vec3.yaw`.
    @Test func matchesVec3Yaw() {
        #expect(close(AimAngles.direction(yawRad: 0, pitchRad: 0), Vec3(0, 0, -1)))
        let d = Vec3(0, 0, -1).rotatedY(0.8)
        #expect(close(AimAngles.angles(of: d).yawRad, d.yaw, 1e-5))
    }

    @Test func unwrapKeepsYawNearReference() {
        #expect(abs(AimAngles.unwrap(-3.1, near: 3.1) - (2 * Double.pi - 3.1)) < 1e-9)
        #expect(abs(AimAngles.unwrap(3.1, near: -3.1) - (3.1 - 2 * Double.pi)) < 1e-9)
        #expect(AimAngles.unwrap(0.5, near: 0.4) == 0.5)
        #expect(abs(AimAngles.unwrap(0.5, near: 4 * Double.pi) - (0.5 + 4 * Double.pi)) < 1e-9)
    }
}

@Suite struct PortraitCameraTests {
    @Test func screenCentreLooksAlongThePrincipalAxis() {
        #expect(close(portrait.cameraRay(viewport: Vec2(0.5, 0.5)), Vec3(0, 0, -1)))
    }

    /// Portrait: screen right is camera +Y, screen up is camera -X (see `PortraitCamera`).
    @Test func quarterTurnAxes() {
        let right = portrait.cameraRay(viewport: Vec2(0.7, 0.5))
        #expect(right.y > 0.05)
        #expect(abs(right.x) < 1e-5)
        let up = portrait.cameraRay(viewport: Vec2(0.5, 0.7))
        #expect(up.x < -0.05)
        #expect(abs(up.y) < 1e-5)
    }

    @Test(arguments: [Vec2(0.5, 0.5), Vec2(0.1, 0.9), Vec2(0.9, 0.1), Vec2(0.3, 0.62), Vec2(0, 0), Vec2(1, 1)])
    func viewportRoundTrip(p: Vec2) {
        let d = portrait.cameraRay(viewport: p)
        let back = portrait.viewport(cameraDirection: d)
        #expect(back != nil)
        if let back { #expect(close(back, p, 1e-4)) }
    }

    @Test func behindTheCameraHasNoViewportPoint() {
        #expect(portrait.viewport(cameraDirection: Vec3(0, 0, 1)) == nil)
    }

    /// The upright 3:4 picture is wider than a 390:844 screen, so the sides are cropped and
    /// the screen's left edge is not the picture's left edge.
    @Test func aspectFillCropIsUndone() {
        let edge = PortraitCamera.inverseAspectFill(Vec2(0, 0.5), imageAspect: 0.75, viewAspect: 390.0 / 844.0)
        #expect(edge.x > 0.1)
        let fill = ViewportMapping.aspectFill(edge, imageAspect: 0.75, viewAspect: 390.0 / 844.0)
        #expect(close(fill, Vec2(0, 0.5)))
    }
}

@Suite struct RoomAimFilterTests {
    /// A fingertip held still on a point in the room while the phone turns: the filtered
    /// direction stays on that point, and the reticle lands on it with the current pose.
    @Test func phoneTurningDoesNotMoveTheAim() {
        var aim = RoomAimFilter()
        let target = Vec3(0.3, 0.2, -1).normalized
        var t = 0.0
        var pose = Pose.identity
        for k in 0..<60 {
            let yaw = Float(0.05 * sin(Double(k) * 0.4))   // +/- 3 degrees of phone shake
            pose = Pose(position: Vec3(0, 1.4, 0), rotation: Quat.axisAngle(Vec3(0, 1, 0), yaw))
            let inCamera = pose.rotation.conjugate.rotate(target)
            guard let fingertip = portrait.viewport(cameraDirection: inCamera) else {
                Issue.record("target left the screen")
                return
            }
            aim.update(fingertip: fingertip, camera: portrait, cameraPose: pose, timeSec: t, trigger: 0.6)
            t += 1.0 / 30
        }
        let d = aim.predictedDirection(at: t - 1.0 / 30)
        #expect(d != nil)
        if let d { #expect(acos(Double(max(-1, min(1, d.dot(target))))) < 0.002) }

        let later = Pose(position: pose.position, rotation: Quat.axisAngle(Vec3(0, 1, 0), 0.04))
        let reticle = aim.reticleViewport(at: t, currentPose: later, camera: portrait)
        let expected = portrait.viewport(cameraDirection: later.rotation.conjugate.rotate(target))
        #expect(reticle != nil && expected != nil)
        if let reticle, let expected { #expect(close(reticle, expected, 0.003)) }
    }

    /// A still hand with measurement noise of sigma_z: the filtered aim stays centred and
    /// jitters less than the raw measurement. With the §1B.2 starting values (sigma_z
    /// 0.004 rad, sigma_a 12 rad/s^2) the gain is about 0.9 at 30 Hz, so the filter removes
    /// only ~10 % of white noise; the Phase 1 jitter criterion (<= 0.15 degrees) is measured
    /// on recordings, and `aimSigmaARadS2` is live-tunable for that.
    @Test func stillHandJitterIsReduced() {
        var aim = RoomAimFilter()
        var rng = SplitMix64(seed: 7)
        var raw: [Double] = []
        var filtered: [Double] = []
        for k in 0..<240 {
            let measuredYaw = 0.2 + gaussian(&rng) * 0.004
            let measuredPitch = 0.1 + gaussian(&rng) * 0.004
            let d = AimAngles.direction(yawRad: Float(measuredYaw), pitchRad: Float(measuredPitch))
            let s = aim.update(direction: d, cameraPose: .identity, timeSec: Double(k) / 30, trigger: 0.6)
            if k >= 30 {
                raw.append(measuredYaw)
                filtered.append(Double(s.yawRad))
            }
        }
        #expect(standardDeviation(filtered) < standardDeviation(raw))
        #expect(abs(mean(filtered) - 0.2) < 0.002)
    }

    /// Yaw crossing +/- pi does not make the filter swing the long way round.
    @Test func yawWrapsWithoutAJump() {
        var aim = RoomAimFilter()
        var last: Float = 0
        for k in 0..<40 {
            let yaw = 3.0 + 0.01 * Double(k)   // past pi at k = 15
            let d = AimAngles.direction(yawRad: Float(yaw), pitchRad: 0)
            let s = aim.update(direction: d, cameraPose: .identity, timeSec: Double(k) / 30, trigger: 0.6)
            if k > 0 { #expect(abs(s.yawRad - last) < 0.05) }
            last = s.yawRad
        }
        #expect(close(AimAngles.direction(yawRad: last, pitchRad: 0), AimAngles.direction(yawRad: 3.39, pitchRad: 0), 0.02))
    }

    @Test func reticlePredictionIsCappedAt80ms() {
        var aim = RoomAimFilter()
        for k in 0..<30 {
            let d = AimAngles.direction(yawRad: Float(0.5 * Double(k) / 30), pitchRad: 0)
            aim.update(direction: d, cameraPose: .identity, timeSec: Double(k) / 30, trigger: 0.6)
        }
        let last = 29.0 / 30
        let capped = aim.predictedDirection(at: last + 0.080)
        let farther = aim.predictedDirection(at: last + 1.0)
        #expect(capped != nil && farther != nil)
        if let capped, let farther { #expect(close(capped, farther, 1e-6)) }
    }

    /// §7.3 lookback on room-space samples: the newest fully cocked sample in 250 ms wins,
    /// and its own camera position is the ray origin.
    @Test func shotUsesTheNewestCockedSampleAndItsCameraPose() {
        var aim = RoomAimFilter()
        let triggers: [Float] = [0.6, 0.6, 0.5, 0.45, 0.35, 0.2, 0.15]
        for (k, trig) in triggers.enumerated() {
            let pose = Pose(position: Vec3(Float(k), 0, 0), rotation: .identity)
            aim.update(direction: Vec3(0, 0, -1), cameraPose: pose, timeSec: Double(k) / 30, trigger: trig)
        }
        let now = Double(triggers.count - 1) / 30
        let chosen = aim.lookbackSample(nowSec: now)
        #expect(chosen?.trigger == 0.45)
        #expect(aim.shotRay(nowSec: now)?.origin == Vec3(3, 0, 0))
    }

    @Test func lookbackFallsBackToTheOldestInTheWindow() {
        var aim = RoomAimFilter()
        for k in 0..<12 {
            let pose = Pose(position: Vec3(Float(k), 0, 0), rotation: .identity)
            aim.update(direction: Vec3(0, 0, -1), cameraPose: pose, timeSec: Double(k) / 30, trigger: 0.3)
        }
        let now = 11.0 / 30
        // Window is the last 250 ms: samples 4...11 (7.5 frames back).
        #expect(aim.lookbackSample(nowSec: now)?.cameraPose.position == Vec3(4, 0, 0))
    }

    @Test func resetForgetsTheHand() {
        var aim = RoomAimFilter()
        aim.update(direction: Vec3(0, 0, -1), cameraPose: .identity, timeSec: 0, trigger: 0.6)
        aim.reset()
        #expect(!aim.isInitialised)
        #expect(aim.history.isEmpty)
        #expect(aim.predictedDirection(at: 0) == nil)
        #expect(aim.shotRay(nowSec: 0) == nil)
    }

    @Test func historyKeepsAtMostTheConfiguredCount() {
        var aim = RoomAimFilter()
        for k in 0..<100 {
            aim.update(direction: Vec3(0, 0, -1), cameraPose: .identity, timeSec: Double(k) / 30, trigger: 0.6)
        }
        #expect(aim.config.history == Tuning().gunAimHistory)
        #expect(aim.history.count == aim.config.history)
    }

    /// The app switches between viewport and room aim live from `tools/tuning.json`.
    @Test func roomSpaceSwitchComesFromTheTuningFile() {
        var store = TuningStore()
        #expect(!store.current.aimRoomSpace)
        let on = store.apply(json: Data(#"{"revision": 2, "aimRoomSpace": true}"#.utf8))
        #expect(on.applied)
        #expect(store.current.aimRoomSpace)
        _ = store.apply(json: Data(#"{"revision": 3}"#.utf8))
        #expect(!store.current.aimRoomSpace)
    }

    @Test func configComesFromTuning() {
        var t = Tuning()
        t.aimSigmaZRad = 0.01
        t.reticlePredictMaxMs = 40
        let c = RoomAimConfig(tuning: t)
        #expect(c.sigmaZRad == 0.01)
        #expect(abs(c.reticlePredictMaxSec - 0.04) < 1e-12)
        #expect(RoomAimConfig(tuning: Tuning()) == RoomAimConfig())
    }
}

/// Box-Muller on SplitMix64, for repeatable noise.
private func gaussian(_ rng: inout SplitMix64) -> Double {
    let u1 = max(1e-12, Double(rng.next() >> 11) / Double(1 << 53))
    let u2 = Double(rng.next() >> 11) / Double(1 << 53)
    return (-2 * log(u1)).squareRoot() * cos(2 * Double.pi * u2)
}

private func mean(_ xs: [Double]) -> Double { xs.reduce(0, +) / Double(xs.count) }

private func standardDeviation(_ xs: [Double]) -> Double {
    let m = mean(xs)
    return (xs.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(xs.count)).squareRoot()
}
