import Foundation
import Testing
@testable import Core

@Suite struct TriggerCalibrationTests {
    @Test func thresholdsFollowThePlayersValues() {
        let c = TriggerCalibration(cocked: 0.68, pulled: 0.18)
        #expect(abs(c.pull - 0.355) < 1e-5)
        #expect(abs(c.reset - 0.48) < 1e-5)
        #expect(abs(c.deepPull - 0.23) < 1e-5)
    }

    @Test func resetStaysClearOfPull() {
        let c = TriggerCalibration(cocked: 0.40, pulled: 0.25)       // span 0.15
        #expect(c.reset - c.pull >= 0.06 - 1e-6)
    }

    @Test func applyWritesTheThresholdsAndLeavesDeepPullOffWhenOff() {
        let c = TriggerCalibration(cocked: 0.60, pulled: 0.10)
        let on = c.apply(to: GunTriggerConfig())
        #expect(abs(on.triggerPull - c.pull) < 1e-6)
        #expect(abs(on.triggerReset - c.reset) < 1e-6)
        #expect(abs(on.deepPull - c.deepPull) < 1e-6)
        var offConfig = GunTriggerConfig()
        offConfig.deepPull = 0
        #expect(c.apply(to: offConfig).deepPull == 0)
    }

    @Test func fitNeedsEnoughDataAndSpan() {
        let cocked = [Float](repeating: 0.6, count: 12)
        #expect(TriggerCalibration.fit(cockedValues: cocked, dropMinima: [0.2, 0.2]) == nil)
        #expect(TriggerCalibration.fit(cockedValues: Array(cocked.prefix(5)), dropMinima: [0.2, 0.2, 0.2]) == nil)
        #expect(TriggerCalibration.fit(cockedValues: cocked, dropMinima: [0.5, 0.5, 0.5]) == nil)
        let fit = TriggerCalibration.fit(cockedValues: cocked, dropMinima: [0.10, 0.30, 0.20])
        #expect(fit == TriggerCalibration(cocked: 0.6, pulled: 0.2))
    }

    @Test func medianOfEvenAndOddCounts() {
        #expect(TriggerCalibration.median([3, 1, 2]) == 2)
        #expect(TriggerCalibration.median([4, 1, 2, 3]) == 2.5)
    }

    private func m(_ trigger: Float, straight: Float = 1, curl: Float = 0.9) -> GunMeasures {
        GunMeasures(trigger: trigger, straight: straight, curl: curl)
    }

    @Test func calibratorRunsHoldThenThreeDrops() throws {
        var cal = TriggerCalibrator()
        var t = 0.0
        let dt = 1.0 / 30
        // 1 s with an open hand: not counted.
        for _ in 0..<30 { cal.update(m(0.9, curl: 1.9), nowSec: t); t += dt }
        #expect(cal.phase == .hold)
        #expect(cal.holdProgress == 0)
        for _ in 0..<62 { cal.update(m(0.62), nowSec: t); t += dt }
        #expect(cal.phase == .drops)
        for low: Float in [0.20, 0.14, 0.22] {
            for value: Float in [0.50, 0.40, low, 0.35, 0.58] { cal.update(m(value), nowSec: t); t += dt }
        }
        #expect(cal.phase == .done)
        #expect(cal.dropsDone == 3)
        let result = try #require(cal.result)
        #expect(abs(result.cocked - 0.62) < 1e-6)
        #expect(abs(result.pulled - 0.20) < 1e-6)
    }

    @Test func aSmallWiggleIsNotADrop() {
        var cal = TriggerCalibrator()
        var t = 0.0
        for _ in 0..<62 { cal.update(m(0.62), nowSec: t); t += 1.0 / 30 }
        for value: Float in [0.55, 0.50, 0.58, 0.60] { cal.update(m(value), nowSec: t); t += 1.0 / 30 }
        #expect(cal.phase == .drops)
        #expect(cal.dropsDone == 0)
    }

    @Test func tooSmallASpanFails() {
        var cal = TriggerCalibrator()
        var t = 0.0
        for _ in 0..<62 { cal.update(m(0.62), nowSec: t); t += 1.0 / 30 }
        for _ in 0..<3 {
            for value: Float in [0.46, 0.50, 0.58] { cal.update(m(value), nowSec: t); t += 1.0 / 30 }
        }
        // 0.46 is 0.16 under 0.62: three drops, but the span 0.62 - 0.46 = 0.16 passes ...
        #expect(cal.phase == .done)
        var shallow = TriggerCalibrator()
        shallow.dropStart = 0.10
        t = 0
        for _ in 0..<62 { shallow.update(m(0.62), nowSec: t); t += 1.0 / 30 }
        for _ in 0..<3 {
            for value: Float in [0.50, 0.58] { shallow.update(m(value), nowSec: t); t += 1.0 / 30 }
        }
        // ... while 0.50 gives a span of 0.12, under the 0.15 minimum.
        #expect(shallow.phase == .failed)
        #expect(shallow.result == nil)
    }

    @Test func itGivesUpAfter20Seconds() {
        var cal = TriggerCalibrator()
        cal.update(nil, nowSec: 0)
        cal.update(m(0.62), nowSec: 19.9)
        #expect(cal.phase == .hold)
        cal.update(m(0.62), nowSec: 20.0)
        #expect(cal.phase == .failed)
    }
}

@Suite struct TrackerThresholdTests {
    @Test func visionUsesItsOwnPullAndReset() {
        let flat = GunTriggerConfig(tuning: Tuning(), flat: true)
        #expect(abs(flat.triggerPull - 0.36) < 1e-6)
        #expect(abs(flat.triggerReset - 0.55) < 1e-6)
        let deep = GunTriggerConfig(tuning: Tuning(), flat: false)
        #expect(abs(deep.triggerPull - 0.30) < 1e-6)
        #expect(abs(deep.triggerReset - 0.42) < 1e-6)
        #expect(deep == GunTriggerConfig(tuning: Tuning()))
    }

    @Test func aCalibrationOnlyFitsItsOwnTracker() {
        #expect(TriggerCalibration(cocked: 1.1, pulled: 0.2, flat: true).fits(flat: true))
        #expect(!TriggerCalibration(cocked: 1.1, pulled: 0.2, flat: true).fits(flat: false))
        #expect(!TriggerCalibration(cocked: 0.7, pulled: 0.2, flat: false).fits(flat: true))
        #expect(TriggerCalibration(cocked: 0.7, pulled: 0.2).fits(flat: true))
    }

    @Test func anOldCalibrationWithoutTheTrackerStillDecodes() throws {
        let data = Data("{\"cocked\":0.7,\"pulled\":0.2}".utf8)
        let old = try JSONDecoder().decode(TriggerCalibration.self, from: data)
        #expect(old.flat == nil)
        #expect(abs(old.cocked - 0.7) < 1e-6)
    }
}
