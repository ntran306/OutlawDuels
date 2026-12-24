import Foundation
import Testing
@testable import Core

@Suite struct LifeStateMachineTests {
    private func machine() -> LifeStateMachine {
        LifeStateMachine(timings: .init(config: NetConfig()), atMs: 0)
    }

    /// §10.3: 5.0 s, 3.0 s, 2.0 s.
    @Test func deathRunsThroughItsTimers() {
        var m = machine()
        m.kill(atMs: 1000)
        for (ms, state) in [(5999, LifeState.deadKillcam), (6000, .respawning), (8999, .respawning), (9000, .protected), (10_999, .protected), (11_000, .alive)] {
            m.update(atMs: Int64(ms))
            #expect(m.state == state, "at \(ms)")
        }
    }

    @Test func aLateUpdateAddsNoTime() {
        var m = machine()
        m.kill(atMs: 0)
        m.update(atMs: 8500)
        #expect(m.state == .protected && m.stateSinceMs == 8000 && m.stateDurationMs == 2000)
        m.update(atMs: 60_000)
        #expect(m.state == .alive && m.stateSinceMs == 10_000 && m.stateDurationMs == 0)
    }

    @Test func firingEndsOnlyProtection() {
        var m = machine()
        m.kill(atMs: 0)
        m.fired(atMs: 10)
        #expect(m.state == .deadKillcam)
        m.update(atMs: 8000)
        m.fired(atMs: 8001)
        #expect(m.state == .alive)
    }

    @Test func limitedTrackingCountsAfterASecondAndEndsAfterHalfOne() {
        var m = machine()
        m.tracking(.limited, atMs: 0)
        m.update(atMs: 1000)
        #expect(m.state == .alive)
        m.update(atMs: 1001)
        #expect(m.state == .untracked)
        m.tracking(.normal, atMs: 2000)
        m.tracking(.limited, atMs: 2400)           // not half a second: starts over
        m.tracking(.normal, atMs: 2500)
        m.update(atMs: 2999)
        #expect(m.state == .untracked)
        m.update(atMs: 3000)
        #expect(m.state == .alive)
    }

    @Test func anInterruptionCountsAtOnce() {
        var m = machine()
        m.tracking(.none, atMs: 5)
        #expect(m.state == .untracked && m.stateSinceMs == 5)
    }

    @Test func deathRunsOnWithoutTracking() {
        var m = machine()
        m.kill(atMs: 0)
        m.tracking(.none, atMs: 100)
        m.update(atMs: 6000)
        #expect(m.state == .untracked)
        m.tracking(.normal, atMs: 6000)
        m.update(atMs: 6500)
        #expect(m.state == .respawning && m.stateSinceMs == 5000)
    }

    @Test(arguments: [(true, LifeState.respawning), (false, .alive)])
    func reconnecting(inRound: Bool, expected: LifeState) {
        var m = machine()
        m.disconnect(atMs: 10)
        #expect(m.state == .disconnected)
        m.reconnect(inRound: inRound, atMs: 500)
        #expect(m.state == expected && m.stateSinceMs == 500)
    }
}

@Suite struct MatchStateMachineTests {
    private typealias Side = MatchCensus.Side

    private func census(_ red: (Int, Int, Int) = (1, 1, 0), _ blue: (Int, Int, Int) = (1, 1, 0), votes: Int = 0) -> MatchCensus {
        MatchCensus(
            red: Side(connected: red.0, synced: red.1, score: red.2),
            blue: Side(connected: blue.0, synced: blue.1, score: blue.2), countVotes: votes)
    }

    /// In `phase` since 0.
    private func machine(_ phase: MatchPhase, _ rules: MatchRules = .duel(), votes: Int = 0) -> MatchStateMachine {
        var m = MatchStateMachine(rules: rules, atMs: 0)
        if phase == .lobby { return m }
        _ = m.start(census(votes: votes), atMs: 0)
        if phase == .sync { return m }
        _ = m.update(census(votes: votes), atMs: 0)
        if m.phase != phase { m.force(phase, atMs: 0) }
        return m
    }

    @Test func startNeedsAPlayerOnEachTeam() {
        var m = machine(.lobby)
        let r1 = m.start(census((2, 2, 0), (0, 0, 0)), atMs: 5)
        #expect(!r1)
        #expect(m.phase == .lobby)
        let r2 = m.start(census(), atMs: 5)
        #expect(r2)
        #expect(m.phase == .sync && m.phaseStartMs == 5)
        let r3 = m.start(census(), atMs: 6)
        #expect(!r3)
    }

    @Test(arguments: [(0, MatchPhase.standoff), (1, .standoff), (2, .countdown)])
    func moreThanHalfTheVotesMakeACount(votes: Int, expected: MatchPhase) {
        #expect(machine(expected, votes: votes).phase == expected)
        var m = machine(.sync, votes: votes)
        let r4 = m.update(census(votes: votes), atMs: 1)
        #expect(r4)
        #expect(m.phase == expected && m.useCount == (expected == .countdown) && m.killTarget == 5)
    }

    @Test func syncWaitsSixtySecondsForStragglers() {
        var m = machine(.sync)
        let late = census((2, 1, 0), (1, 1, 0))
        let r5 = m.update(late, atMs: 59_999)
        #expect(!r5)
        let r6 = m.update(late, atMs: 60_000)
        #expect(r6)
        #expect(m.phase == .standoff)

        var none = machine(.sync)
        let r7 = none.update(census((1, 1, 0), (1, 0, 0)), atMs: 60_000)
        #expect(r7)
        #expect(none.phase == .lobby)
        var left = machine(.sync)
        let r8 = left.update(census((1, 1, 0), (0, 0, 0)), atMs: 10)
        #expect(r8)
        #expect(left.phase == .lobby)
    }

    @Test func countdownTakes2400Ms() {
        var m = machine(.countdown, votes: 2)
        let r9 = m.update(census(), atMs: 2399)
        #expect(!r9)
        let r10 = m.update(census(), atMs: 2410)
        #expect(r10)
        #expect(m.phase == .live && m.phaseStartMs == 2400)
    }

    @Test func theFirstShotStartsTheClock() {
        var m = machine(.standoff)
        let r11 = m.update(census(), atMs: 500_000)
        #expect(!r11)
        m.firstShot(atMs: 7000)
        #expect(m.phase == .live && m.phaseStartMs == 7000)
    }

    @Test(arguments: [(5, 3, Team.red), (3, 5, .blue)])
    func theKillTargetWins(red: Int, blue: Int, winner: Team) {
        var m = machine(.live)
        let r12 = m.update(census((1, 1, 4), (1, 1, 4)), atMs: 10)
        #expect(!r12)
        let r13 = m.update(census((1, 1, red), (1, 1, blue)), atMs: 20)
        #expect(r13)
        #expect(m.phase == .end && m.winner == winner && m.endReason == .killTarget)
    }

    @Test(arguments: [(2, 1, Team.red), (1, 2, .blue), (2, 2, .none)])
    func theTimeLimitGivesItToTheHigherScore(red: Int, blue: Int, winner: Team) {
        var m = machine(.live)
        let r14 = m.update(census((1, 1, red), (1, 1, blue)), atMs: 179_999)
        #expect(!r14)
        let r15 = m.update(census((1, 1, red), (1, 1, blue)), atMs: 180_000)
        #expect(r15)
        #expect(m.winner == winner && m.endReason == .timeLimit)
    }

    @Test(arguments: [MatchPhase.countdown, .standoff, .live])
    func anEmptyTeamLosesAfterFifteenSeconds(phase: MatchPhase) {
        var rules = MatchRules()
        rules.countdownSec = 100
        var m = machine(phase, rules, votes: phase == .countdown ? 2 : 0)
        let empty = census((1, 1, 0), (0, 0, 0))
        let r16 = m.update(empty, atMs: 1000)
        #expect(!r16)
        let r17 = m.update(census(), atMs: 2000)              // came back: the 15 s start over
        #expect(!r17)
        let r18 = m.update(empty, atMs: 3000)
        #expect(!r18)
        let r19 = m.update(empty, atMs: 17_999)
        #expect(!r19)
        let r20 = m.update(empty, atMs: 18_000)
        #expect(r20)
        #expect(m.phase == .end && m.winner == .red && m.endReason == .teamEmpty)
    }

    @Test func theScoreboardLastsEightSeconds() {
        var m = machine(.end)
        let r21 = m.update(census(), atMs: 7999)
        #expect(!r21)
        let r22 = m.update(census(), atMs: 8000)
        #expect(r22)
        #expect(m.phase == .lobby)
        var tapped = machine(.end)
        tapped.leaveScoreboard(atMs: 100)
        #expect(tapped.phase == .lobby)
    }

    @Test func teamDeathmatchNeedsFiveKillsPerMember() {
        let rules = MatchRules.teamDeathmatch()
        #expect(rules.killTarget(teamSize: 2) == 10 && rules.killTarget(teamSize: 5) == 25)
        #expect(rules.timeLimitSec == 300)
    }
}

@Suite struct PoseHistoryTests {
    private func message(_ ms: UInt32, _ p: Vec3, _ q: Quat = .identity, epoch: UInt8 = 0) -> DevicePoseMsg {
        DevicePoseMsg(playerId: 1, serverTimeMs: ms, pose: Pose(position: p, rotation: q), tracking: .normal, weapon: .fingerGun, isAiming: false, alignmentEpoch: epoch)
    }

    /// Walks along +X at 1 m/s with 20 Hz packets, 1 cm of noise at most.
    private func walk(ms range: Range<UInt32>, start: UInt32 = 0, skip: Set<UInt32> = []) -> PoseHistory {
        var h = PoseHistory()
        var rng = SplitMix64(seed: 5)
        for ms in stride(from: range.lowerBound, to: range.upperBound, by: 50) where !skip.contains(ms) {
            let noise = Float.random(in: -0.01...0.01, using: &rng)
            h.add(message(start &+ ms, Vec3(Float(ms) / 1000 + noise, 1.4, 0)))
        }
        return h
    }

    /// PLAN.md §17 3a: two packets lost in a row, 150 ms gap, at 1 m/s: within 0.10 m.
    @Test func twoLostPacketsStayWithinTenCentimetres() throws {
        let h = walk(ms: 0..<2000)                       // newest 1950
        for ms in stride(from: UInt32(1950), through: 2100, by: 10) {
            let p = try #require(h.pose(atMs: ms))
            #expect(abs(p.position.x - Float(ms) / 1000) <= 0.10, "at \(ms)")
        }
    }

    @Test func thePastIsInterpolated() throws {
        let h = walk(ms: 0..<2000)
        for ms in stride(from: UInt32(1000), through: 1950, by: 7) {
            #expect(abs(try #require(h.pose(atMs: ms)).position.x - Float(ms) / 1000) <= 0.04)
        }
        let oldest = try #require(h.pose(atMs: 0))
        #expect(abs(oldest.position.x - 0.95) <= 0.04)      // 1.0 s of history
    }

    @Test func predictionStopsAt250Ms() throws {
        let h = walk(ms: 0..<2000)
        let limit = try #require(h.pose(atMs: 2200))
        #expect(abs(limit.position.x - 2.2) <= 0.10)
        #expect(h.pose(atMs: 2900) == limit)
    }

    @Test func worksAcrossTheClocksWrap() throws {
        let h = walk(ms: 0..<2000, start: UInt32.max - 1000)
        #expect(abs(try #require(h.pose(atMs: 999)).position.x - 2.0) <= 0.05)
        #expect(abs(try #require(h.pose(atMs: UInt32.max - 1000 &+ 1500)).position.x - 1.5) <= 0.05)
    }

    @Test func oldPacketsAreIgnoredAndANewAlignmentStartsOver() throws {
        var h = walk(ms: 0..<1000)
        let r23 = h.add(message(950, .zero))
        #expect(!r23)
        let r24 = h.add(message(900, .zero))
        #expect(!r24)
        let r25 = h.add(message(1000, Vec3(9, 1, 9), epoch: 1))
        #expect(r25)
        #expect(h.pose(atMs: 1000)?.position == Vec3(9, 1, 9))
        #expect(h.pose(atMs: 500)?.position == Vec3(9, 1, 9))
        let r26 = h.add(message(4001, .zero, epoch: 1))      // 3.0 s gap
        #expect(r26)
        #expect(h.pose(atMs: 4001)?.position == .zero)
    }

    @Test func turningIsPredicted() throws {
        var h = PoseHistory()
        #expect(h.pose(atMs: 0) == nil)
        for i in 0..<20 {                                   // 2 rad/s
            h.add(message(UInt32(i * 50), .zero, .axisAngle(Vec3(0, 1, 0), Float(i) * 0.1)))
        }
        let yaw = try #require(h.pose(atMs: 1050)).forward.yaw
        #expect(abs(yaw - 2.1) < 0.02)
        #expect(abs(try #require(h.pose(atMs: 925)).forward.yaw - 1.85) < 0.01)
    }

    @Test func quaternionHelpers() {
        let a = Quat.axisAngle(Vec3(0, 1, 0), 0.4)
        let b = Quat.axisAngle(Vec3(1, 0, 0), 1.1)
        let v = Vec3(0.3, -2, 1)
        #expect(((a * b).rotate(v) - a.rotate(b.rotate(v))).length < 1e-5)
        #expect((b.rotationVector - Vec3(1.1, 0, 0)).length < 1e-5)
        #expect((Quat.looking(along: Vec3(1, 0, 1)).rotate(Vec3(0, 0, -1)) - Vec3(1, 0, 1).normalized).length < 1e-5)
        // The two signs of a quaternion are the same rotation.
        let minusB = Quat(x: -b.x, y: -b.y, z: -b.z, w: -b.w)
        #expect((Quat.slerp(a, minusB, 0.5).rotate(v) - Quat.slerp(a, b, 0.5).rotate(v)).length < 1e-5)
    }

    @Test func pausedTimeStandsStill() {
        let base = ManualTime(100)
        let time = PausableTime(base)
        base.advance(by: 1)
        time.pause()
        base.advance(by: 5)
        #expect(time.nowSec == 101)
        time.resume()
        base.advance(by: 1)
        #expect(time.nowSec == 102 && time.fromBase(107) == 102)
        time.skip(1)
        #expect(time.nowSec == 101)
    }
}
