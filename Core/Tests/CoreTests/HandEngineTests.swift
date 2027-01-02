import Foundation
import Testing
@testable import Core

/// How many failed calls in a row until the ladder steps down; nil after 50 without a step.
private func failures(_ ladder: inout HandEngineLadder) -> Int? {
    for call in 1...50 {
        let stepped = ladder.callFailed()
        if stepped { return call }
    }
    return nil
}

@Suite struct HandEngineTests {
    @Test func failedStartsEndAtVision() {
        var ladder = HandEngineLadder(gpu: true)
        #expect(ladder.engine == .mediaPipeGPU)
        ladder.startFailed()
        #expect(ladder.engine == .mediaPipeCPU)
        ladder.startFailed()
        #expect(ladder.engine == .vision)
        ladder.startFailed()
        #expect(ladder.engine == .vision)
        #expect(HandEngineLadder(gpu: false).engine == .mediaPipeCPU)
    }

    @Test func tenFailedCallsInARowStepDown() {
        var ladder = HandEngineLadder(gpu: true)
        #expect(failures(&ladder) == 10)
        #expect(ladder.engine == .mediaPipeCPU)
        #expect(failures(&ladder) == 10)
        #expect(ladder.engine == .vision)
        #expect(failures(&ladder) == nil)
    }

    @Test func aFailureNowAndThenChangesNothing() {
        var ladder = HandEngineLadder(gpu: true)
        for call in 0..<600 {
            if call % 5 == 0 { _ = ladder.callFailed() } else { ladder.callWorked() }
        }
        #expect(ladder.engine == .mediaPipeGPU)
    }

    @Test func everySecondCallFailingStepsDownWithinASecond() {
        var ladder = HandEngineLadder(gpu: true)
        var steppedAt: Int?
        for call in 0..<60 where steppedAt == nil {
            if call % 2 == 0 {
                if ladder.callFailed() { steppedAt = call }
            } else {
                ladder.callWorked()
            }
        }
        #expect(steppedAt != nil)
    }
}
