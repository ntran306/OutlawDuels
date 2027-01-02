import Foundation
import Testing
@testable import Core

@Suite struct FallAnimationTests {
    @Test func pickFollowsWhereTheHitLanded() {
        #expect(FallAnimation.pick(hitX: 0, knocksDown: true) == .fallBack)
        #expect(FallAnimation.pick(hitX: 0.3, knocksDown: true) == .fallBack)
        #expect(FallAnimation.pick(hitX: 0.5, knocksDown: true) == .fallRight)
        #expect(FallAnimation.pick(hitX: -0.9, knocksDown: true) == .fallLeft)
        #expect(FallAnimation.pick(hitX: 0.9, knocksDown: false) == .wobble)
    }

    @Test func aFallStartsUprightLandsAtNinetyDegreesAndStaysThere() {
        #expect(FallAnimation.pose(.fallBack, at: 0) == .upright)
        let landed = FallAnimation.pose(.fallBack, at: FallAnimation.dropSec)
        #expect(abs(landed.backRad - .pi / 2) < 1e-4)
        let end = FallAnimation.pose(.fallBack, at: 5)
        #expect(abs(end.backRad - .pi / 2) < 0.01)
        #expect(end.sideRad == 0)
    }

    @Test func aFallSpeedsUpLikeGravityAndNeverPassesTheGround() {
        var last: Float = -1
        var t = 0.0
        while t < FallAnimation.dropSec {
            let angle = FallAnimation.pose(.fallBack, at: t).backRad
            #expect(angle >= last)
            last = angle
            t += 0.01
        }
        // Halfway in time is a quarter of the way down.
        #expect(abs(FallAnimation.pose(.fallBack, at: FallAnimation.dropSec / 2).backRad - .pi / 8) < 1e-4)
        t = 0
        while t < 1 {
            #expect(FallAnimation.pose(.fallBack, at: t).backRad <= .pi / 2 + 1e-5)
            t += 0.005
        }
        // It bounces at least once after landing.
        let bounced = stride(from: 0.36, to: 0.7, by: 0.01).contains {
            FallAnimation.pose(.fallBack, at: $0).backRad < .pi / 2 - 0.05
        }
        #expect(bounced)
    }

    @Test func sideFallsTipToTheirSide() {
        #expect(FallAnimation.pose(.fallRight, at: 1).sideRad > 1.5)
        #expect(FallAnimation.pose(.fallLeft, at: 1).sideRad < -1.5)
        #expect(FallAnimation.pose(.fallLeft, at: 1).backRad == 0)
    }

    @Test func aWobbleDiesAwayAndEndsUpright() {
        let peak = stride(from: 0.0, to: 0.3, by: 0.01).map { abs(FallAnimation.pose(.wobble, at: $0).backRad) }.max() ?? 0
        #expect(peak > 0.08 && peak < 0.21)
        #expect(abs(FallAnimation.pose(.wobble, at: 0.6).backRad) < 0.02)
        #expect(FallAnimation.pose(.wobble, at: 0) == .upright)
    }

    @Test func riseGoesFromWhereItLayToUprightWithAnOvershoot() {
        let from = FallPose(sideRad: .pi / 2)
        #expect(abs(FallAnimation.pose(.rise, at: 0, from: from).sideRad - .pi / 2) < 1e-4)
        let end = FallAnimation.pose(.rise, at: FallAnimation.duration(.rise), from: from)
        #expect(abs(end.sideRad) < 1e-4)
        let overshoot = stride(from: 0.0, to: 0.5, by: 0.01).contains {
            FallAnimation.pose(.rise, at: $0, from: from).sideRad < -0.01
        }
        #expect(overshoot)
    }

    @Test func durations() {
        #expect(FallAnimation.duration(.wobble) == 0.6)
        #expect(FallAnimation.duration(.fallLeft) == 0.7)
        #expect(FallAnimation.duration(.rise) == 0.5)
    }
}
