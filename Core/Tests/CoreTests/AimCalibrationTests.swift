import Foundation
import Testing
@testable import Core

private func degrees(_ a: Vec3, _ b: Vec3) -> Double {
    Double(acos(max(-1, min(1, a.normalized.dot(b.normalized))))) * 180 / .pi
}

@Suite struct AimCalibrationTests {
    @Test func noCorrectionChangesNothing() {
        let d = Vec3(0.3, 0.2, -1).normalized
        #expect(degrees(AimCalibration.none.apply(to: d, cameraYawRad: 0.4), d) < 1e-3)
    }

    @Test func offsetsAndGainActRelativeToTheCamera() {
        let c = AimCalibration(yawOffsetRad: 0.05, pitchOffsetRad: -0.02, yawGain: 1.1)
        let camYaw: Float = 1.0
        let d = AimAngles.direction(yawRad: camYaw + 0.2, pitchRad: 0.1)
        let a = AimAngles.angles(of: c.apply(to: d, cameraYawRad: camYaw))
        #expect(abs(a.yawRad - (camYaw + 0.2 * 1.1 + 0.05)) < 1e-4)
        #expect(abs(a.pitchRad - 0.08) < 1e-4)
    }

    @Test func fitRecoversASteadyError() throws {
        // The player points 3 degrees right and 2 degrees low of where they mean, with a
        // yaw gain of 0.9 (their wide aims fall short).
        let truth = AimCalibration(yawOffsetRad: 0.05, pitchOffsetRad: 0.035, yawGain: 1 / 0.9)
        var samples: [AimCalibration.Sample] = []
        let camYaw: Float = -0.7
        for (yawDeg, pitchDeg) in [(0.0, 0.0), (20.0, 0.0), (-20.0, 0.0), (0.0, 10.0), (0.0, -10.0), (10.0, 5.0)] {
            let targetYaw = Float(yawDeg * .pi / 180)
            let targetPitch = Float(pitchDeg * .pi / 180)
            let target = AimAngles.direction(yawRad: camYaw + targetYaw, pitchRad: targetPitch)
            let measuredYaw = (targetYaw - truth.yawOffsetRad) / truth.yawGain
            let measured = AimAngles.direction(yawRad: camYaw + measuredYaw, pitchRad: targetPitch - truth.pitchOffsetRad)
            samples.append(AimCalibration.Sample(measured: measured, target: target, cameraYawRad: camYaw))
        }
        let fit = try #require(AimCalibration.fit(samples))
        #expect(abs(fit.yawOffsetRad - truth.yawOffsetRad) < 1e-3)
        #expect(abs(fit.pitchOffsetRad - truth.pitchOffsetRad) < 1e-3)
        #expect(abs(fit.yawGain - truth.yawGain) < 1e-3)
        for sample in samples {
            #expect(degrees(fit.apply(to: sample.measured, cameraYawRad: camYaw), sample.target) < 0.1)
        }
    }

    @Test func fitNeedsSixSamplesAndSpreadAndClampsTheGain() {
        let one = AimCalibration.Sample(measured: Vec3(0, 0, -1), target: Vec3(0, 0, -1), cameraYawRad: 0)
        #expect(AimCalibration.fit([one, one, one, one, one]) == nil)
        #expect(AimCalibration.fit([AimCalibration.Sample](repeating: one, count: 8)) == nil)
        var wild: [AimCalibration.Sample] = []
        for k in 0..<6 {
            let yaw = Float(k - 3) * 0.1
            wild.append(AimCalibration.Sample(
                measured: AimAngles.direction(yawRad: yaw, pitchRad: 0),
                target: AimAngles.direction(yawRad: yaw * 3, pitchRad: 0), cameraYawRad: 0))
        }
        #expect(AimCalibration.fit(wild)?.yawGain == 1.2)
    }

    @Test func calibrationRoundTripsAsJSON() throws {
        let c = AimCalibration(yawOffsetRad: 0.01, pitchOffsetRad: -0.02, yawGain: 0.95)
        let data = try JSONEncoder().encode(c)
        #expect(try JSONDecoder().decode(AimCalibration.self, from: data) == c)
    }
}

@Suite struct AimCheckTests {
    @Test func fiveTargetsTwoShotsEachThenAResult() throws {
        let eye = Vec3(0, 1.5, 0)
        var check = AimCheck(eye: eye, cameraForward: Vec3(0, -0.2, -1))
        #expect(check.shotsNeeded == 10)
        var seen: [Vec3] = []
        while let target = check.currentTarget {
            if seen.last != target { seen.append(target) }
            #expect(abs((target - eye).length - 3) < 1e-4)
            // A perfect shot from 0.3 m in front of the eye.
            let origin = eye + Vec3(0.05, -0.1, -0.3)
            check.record(shot: Ray(origin: origin, direction: target - origin), cameraYawRad: 0)
        }
        #expect(seen.count == 5)
        #expect(check.isDone)
        // The first target is straight ahead and level, whatever the phone's tilt.
        #expect(abs(seen[0].y - 1.5) < 1e-4)
        // The second is 20 degrees to the left.
        let left = AimAngles.angles(of: seen[1] - eye)
        #expect(abs(left.yawRad - 20 * .pi / 180) < 1e-4)
        let result = try #require(check.result)
        #expect(abs(result.yawOffsetRad) < 1e-3 && abs(result.pitchOffsetRad) < 1e-3)
        #expect(abs(result.yawGain - 1) < 1e-3)
    }
}
