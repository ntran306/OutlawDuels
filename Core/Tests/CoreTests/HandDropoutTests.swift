import Testing
@testable import Core

@Suite struct AimCoastTests {
    @Test func holdsTheLastCrosshairFor250ms() throws {
        var coast = AimCoast()
        coast.seen(aim: Vec2(0.4, 0.6), fingertip: Vec2(0.5, 0.3), timeSec: 1.0)
        let held = try #require(coast.hold(nowSec: 1.2))
        #expect(held.aim == Vec2(0.4, 0.6))
        #expect(held.fingertip == Vec2(0.5, 0.3))
        #expect(held.timeSec == 1.0)
        #expect(coast.hold(nowSec: 1.26) == nil)
    }

    @Test func aHandFrameWithoutACrosshairForgetsIt() {
        var coast = AimCoast()
        coast.seen(aim: Vec2(0.4, 0.6), fingertip: nil, timeSec: 1.0)
        coast.seen(aim: nil, fingertip: nil, timeSec: 1.03)
        #expect(coast.hold(nowSec: 1.05) == nil)
    }

    @Test func zeroIsOffAndResetForgets() {
        var off = AimCoast(holdSec: 0)
        off.seen(aim: Vec2(0.4, 0.6), fingertip: nil, timeSec: 1.0)
        #expect(off.hold(nowSec: 1.01) == nil)

        var coast = AimCoast()
        coast.seen(aim: Vec2(0.4, 0.6), fingertip: nil, timeSec: 1.0)
        coast.reset()
        #expect(coast.hold(nowSec: 1.01) == nil)
    }
}

@Suite struct HandGapMeterTests {
    @Test func countsDropoutsBetween80msAnd1s() {
        var meter = HandGapMeter()
        var t = 0.0
        var gaps: [Double] = []
        func frame(_ seen: Bool) {
            if let gap = meter.update(handSeen: seen, nowSec: t) { gaps.append(gap) }
            t += 1.0 / 30
        }
        for _ in 0..<5 { frame(true) }
        for _ in 0..<3 { frame(false) }     // 4 frame steps between hand frames: 133 ms
        frame(true)
        frame(false)                          // 67 ms: normal spacing at 15 Hz, not counted
        frame(true)
        for _ in 0..<45 { frame(false) }    // 1.5 s: the hand left the picture
        frame(true)
        #expect(gaps.count == 1)
        #expect(abs(gaps[0] - 4.0 / 30) < 1e-9)
        #expect(meter.takeCount() == 1)
        #expect(meter.takeCount() == 0)
    }
}
