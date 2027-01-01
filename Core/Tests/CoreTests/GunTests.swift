import Testing
@testable import Core

/// Builds a hand whose §7.2 measures are exactly the ones asked for (when `bent` is false,
/// straight = 1.0; when true, straight = 0.33).
func makeHand(
    trigger: Float, curl: Float = 0.9, bent: Bool = false, aim: Vec2 = Vec2(0.5, 0.5), t: Double = 0
) -> HandPoseSample {
    var w = [Vec3](repeating: .zero, count: 21)
    w[HandLandmark.middleMcp] = Vec3(0, 0.1, 0)                 // palm length 0.1
    w[HandLandmark.indexMcp] = Vec3(0.02, 0.10, 0)
    w[HandLandmark.indexPip] = Vec3(0.02, 0.13, 0)
    w[HandLandmark.indexDip] = bent ? Vec3(0.05, 0.13, 0) : Vec3(0.02, 0.15, 0)
    w[HandLandmark.indexTip] = bent ? Vec3(0.05, 0.10, 0) : Vec3(0.02, 0.17, 0)
    w[HandLandmark.thumbTip] = Vec3(0.02 + trigger * 0.1, 0.12, bent ? 0 : 0)
    w[HandLandmark.ringMcp] = Vec3(-0.02, 0.09, 0)
    w[HandLandmark.ringTip] = w[HandLandmark.ringMcp] * curl
    w[HandLandmark.pinkyMcp] = Vec3(-0.04, 0.08, 0)
    w[HandLandmark.pinkyTip] = w[HandLandmark.pinkyMcp] * curl
    var viewport = [Vec2](repeating: Vec2(0.5, 0.5), count: 21)
    viewport[HandLandmark.indexTip] = aim
    return HandPoseSample(
        captureTimeSec: t, worldFromCamera: .identity, isRightHand: true, score: 1, viewport: viewport, worldM: w)
}

@Suite struct GunGestureTests {
    @Test func canonicalCockedHand() throws {
        let m = try #require(GunGesture.measure(makeHand(trigger: 0.68)))
        #expect(abs(m.trigger - 0.68) < 1e-4)
        #expect(abs(m.straight - 1.0) < 1e-4)
        #expect(abs(m.curl - 0.9) < 1e-4)
    }

    @Test func bentIndexIsNotStraight() throws {
        let m = try #require(GunGesture.measure(makeHand(trigger: 0.68, bent: true)))
        #expect(abs(m.straight - 1.0 / 3.0) < 1e-3)
    }

    @Test func thumbIsMeasuredAgainstTheSegmentNotTheLine() {
        // Beyond the fingertip the nearest point is the tip itself.
        let d = GunGesture.distance(Vec3(0, 3, 0), toSegmentFrom: Vec3(0, 0, 0), to: Vec3(0, 1, 0))
        #expect(abs(d - 2) < 1e-6)
        let side = GunGesture.distance(Vec3(1, 0.5, 0), toSegmentFrom: Vec3(0, 0, 0), to: Vec3(0, 1, 0))
        #expect(abs(side - 1) < 1e-6)
    }

    @Test func rejectsDegenerateSamples() {
        var tiny = makeHand(trigger: 0.68)
        tiny.worldM = tiny.worldM.map { $0 * 1e-5 }
        #expect(GunGesture.measure(tiny) == nil)
        var short = makeHand(trigger: 0.68)
        short.worldM.removeLast()
        #expect(GunGesture.measure(short) == nil)
    }
}

@Suite struct GunTriggerTests {
    private let dt = 1.0 / 30.0

    /// Feeds `frames` identical frames starting at `time`, returns all events seen.
    private func feed(
        _ g: inout GunTrigger, _ time: inout Double, frames: Int, trigger: Float?, curl: Float = 0.9,
        bent: Bool = false, aim: Vec2 = Vec2(0.5, 0.5)
    ) -> [GunEvent] {
        var events: [GunEvent] = []
        for _ in 0..<frames {
            let sample = trigger.map { makeHand(trigger: $0, curl: curl, bent: bent, aim: aim, t: time) }
            events += g.update(sample, nowSec: time).events
            time += dt
        }
        return events
    }

    @Test func cocksAfterThreeFramesOfGunShape() {
        var g = GunTrigger()
        var t = 0.0
        #expect(feed(&g, &t, frames: 2, trigger: 0.68).isEmpty)
        #expect(g.state == .none)
        #expect(feed(&g, &t, frames: 1, trigger: 0.68) == [.cock])
        #expect(g.state == .cocked)
    }

    @Test func doesNotCockWithOpenHandOrBentIndexOrPulledThumb() {
        var g = GunTrigger()
        var t = 0.0
        #expect(feed(&g, &t, frames: 10, trigger: 0.68, curl: 1.9).isEmpty)
        #expect(feed(&g, &t, frames: 10, trigger: 0.68, bent: true).isEmpty)
        #expect(feed(&g, &t, frames: 10, trigger: 0.35).isEmpty)
        #expect(g.state == .none)
    }

    @Test func firesAfterTwoPulledFramesAndRecocks() {
        var g = GunTrigger()
        var t = 0.0
        _ = feed(&g, &t, frames: 3, trigger: 0.68)
        #expect(feed(&g, &t, frames: 1, trigger: 0.25).isEmpty)
        let shot = g.update(makeHand(trigger: 0.25, t: t), nowSec: t)
        t += dt
        #expect(shot.events == [.shot])
        #expect(shot.shotRule == .confirmed)
        #expect(g.state == .fired)
        // Holding the thumb down fires nothing more.
        #expect(feed(&g, &t, frames: 10, trigger: 0.25).isEmpty)
        // Thumb back up: 2 frames re-cock (well past 150 ms since the shot).
        #expect(feed(&g, &t, frames: 2, trigger: 0.68) == [.cock])
        #expect(feed(&g, &t, frames: 2, trigger: 0.25) == [.shot])
    }

    @Test func recockWaitsForMinRefireTime() {
        var g = GunTrigger()
        var t = 0.0
        _ = feed(&g, &t, frames: 3, trigger: 0.68)
        _ = feed(&g, &t, frames: 2, trigger: 0.25)      // shot on the 2nd frame
        // 2 cocked frames arrive 33 and 67 ms after the shot: too early (< 150 ms).
        #expect(feed(&g, &t, frames: 2, trigger: 0.68).isEmpty)
        #expect(g.state == .fired)
        // By the 5th cocked frame 167 ms have passed.
        #expect(feed(&g, &t, frames: 3, trigger: 0.68) == [.cock])
    }

    @Test func betweenThresholdsNothingHappens() {
        var g = GunTrigger()
        var t = 0.0
        _ = feed(&g, &t, frames: 3, trigger: 0.68)
        #expect(feed(&g, &t, frames: 10, trigger: 0.36).isEmpty)
        #expect(g.state == .cocked)
    }

    @Test func onePulledFrameIsNotEnoughWithoutTheFlickRule() {
        var config = GunTriggerConfig()
        config.flickFire = false
        var g = GunTrigger(config: config)
        var t = 0.0
        _ = feed(&g, &t, frames: 3, trigger: 0.68)
        _ = feed(&g, &t, frames: 1, trigger: 0.25)
        #expect(feed(&g, &t, frames: 1, trigger: 0.68).isEmpty)
        #expect(feed(&g, &t, frames: 1, trigger: 0.25).isEmpty)
        #expect(g.state == .cocked)
    }

    // docs/AIM_AND_VISUALS.md §3.2 #6: grace frame, flick and slow frames.

    @Test func aFlickFiresWhenTheThumbComesBackUp() {
        var g = GunTrigger()
        var t = 0.0
        let steady = Vec2(0.40, 0.60)
        _ = feed(&g, &t, frames: 5, trigger: 0.68, aim: steady)
        let pulledAt = t
        #expect(feed(&g, &t, frames: 1, trigger: 0.25, aim: Vec2(0.45, 0.50)).isEmpty)
        let snap = g.update(makeHand(trigger: 0.68, aim: Vec2(0.47, 0.48), t: t), nowSec: t)
        #expect(snap.events == [.shot])
        #expect(snap.shotRule == .flick)
        #expect(snap.shotAim == steady)
        #expect(snap.pullStartSec == pulledAt)
        #expect(g.state == .fired)
    }

    @Test func aFlickNeedsThePullThreshold() {
        var g = GunTrigger()
        var t = 0.0
        _ = feed(&g, &t, frames: 3, trigger: 0.68)
        _ = feed(&g, &t, frames: 1, trigger: 0.33)
        #expect(feed(&g, &t, frames: 1, trigger: 0.68).isEmpty)
        #expect(g.state == .cocked)
    }

    @Test func oneFrameBouncingBackKeepsThePull() {
        var g = GunTrigger()
        var t = 0.0
        _ = feed(&g, &t, frames: 3, trigger: 0.68)
        #expect(feed(&g, &t, frames: 1, trigger: 0.25).isEmpty)
        #expect(feed(&g, &t, frames: 1, trigger: 0.33).isEmpty)
        let snap = g.update(makeHand(trigger: 0.25, t: t), nowSec: t)
        #expect(snap.events == [.shot])
        #expect(snap.shotRule == .confirmed)
    }

    @Test func twoFramesBouncingBackStartThePullOver() {
        var g = GunTrigger()
        var t = 0.0
        _ = feed(&g, &t, frames: 3, trigger: 0.68)
        _ = feed(&g, &t, frames: 1, trigger: 0.25)
        _ = feed(&g, &t, frames: 2, trigger: 0.33)
        #expect(feed(&g, &t, frames: 1, trigger: 0.25).isEmpty)
        #expect(feed(&g, &t, frames: 1, trigger: 0.25) == [.shot])
    }

    @Test func graceZeroMeansConsecutiveFrames() {
        var config = GunTriggerConfig()
        config.pullGraceFrames = 0
        var g = GunTrigger(config: config)
        var t = 0.0
        _ = feed(&g, &t, frames: 3, trigger: 0.68)
        _ = feed(&g, &t, frames: 1, trigger: 0.25)
        _ = feed(&g, &t, frames: 1, trigger: 0.33)
        #expect(feed(&g, &t, frames: 1, trigger: 0.25).isEmpty)
    }

    @Test func atTwentyHertzOnePulledFrameFires() {
        var g = GunTrigger()
        var t = 0.0
        for _ in 0..<3 { _ = g.update(makeHand(trigger: 0.68, t: t), nowSec: t); t += 0.05 }
        let snap = g.update(makeHand(trigger: 0.25, t: t), nowSec: t)
        #expect(snap.events == [.shot])
        #expect(snap.shotRule == .slow)

        var config = GunTriggerConfig()
        config.slowFrameSec = 0
        var off = GunTrigger(config: config)
        t = 0
        for _ in 0..<3 { _ = off.update(makeHand(trigger: 0.68, t: t), nowSec: t); t += 0.05 }
        #expect(off.update(makeHand(trigger: 0.25, t: t), nowSec: t).events.isEmpty)
    }

    @Test func graceFlickAndSlowFramesComeFromTuning() {
        var tuning = Tuning()
        tuning.gunPullGraceFrames = 2
        tuning.gunFlickFire = false
        tuning.gunSlowFrameMs = 60
        let config = GunTriggerConfig(tuning: tuning)
        #expect(config.pullGraceFrames == 2)
        #expect(!config.flickFire)
        #expect(abs(config.slowFrameSec - 0.06) < 1e-9)
        let defaults = GunTriggerConfig(tuning: Tuning())
        #expect(defaults.pullGraceFrames == 1)
        #expect(defaults.flickFire)
        #expect(abs(defaults.slowFrameSec - 0.045) < 1e-9)
    }

    @Test func shapeLostForSixFramesDropsToNone() {
        var g = GunTrigger()
        var t = 0.0
        _ = feed(&g, &t, frames: 3, trigger: 0.68)
        #expect(feed(&g, &t, frames: 5, trigger: 0.68, curl: 1.9).isEmpty)
        #expect(feed(&g, &t, frames: 1, trigger: 0.68, curl: 1.9) == [.lost])
        #expect(g.state == .none)
    }

    @Test func at60HzTheShapeStillNeedsItsFull30HzTimeToBeLost() {
        var g = GunTrigger()
        var t = 0.0
        _ = feed(&g, &t, frames: 3, trigger: 0.68)
        var lostAfter: Double?
        let start = t
        for _ in 0..<20 where lostAfter == nil {
            let snap = g.update(makeHand(trigger: 0.68, curl: 1.9, t: t), nowSec: t)
            if snap.events.contains(.lost) { lostAfter = t - start }
            t += 1.0 / 60
        }
        #expect((lostAfter ?? 0) >= 0.15)
        #expect((lostAfter ?? 9) <= 0.19)
    }

    @Test func latencyStartsAtTheFirstPulledFrame() {
        var g = GunTrigger()
        var t = 0.0
        _ = feed(&g, &t, frames: 3, trigger: 0.68)
        let first = t
        _ = g.update(makeHand(trigger: 0.25, t: t), nowSec: t)
        t += dt
        let snap = g.update(makeHand(trigger: 0.25, t: t), nowSec: t)
        #expect(snap.events == [.shot])
        #expect(snap.pullStartSec == first)
    }

    @Test func fastPullIsOffByDefaultAndFiresOnOneFrameWhenOn() {
        var off = GunTrigger()
        var t = 0.0
        _ = feed(&off, &t, frames: 3, trigger: 0.68)
        #expect(feed(&off, &t, frames: 1, trigger: 0.25).isEmpty)

        var config = GunTriggerConfig()
        config.fastPullDrop = 0.20
        var on = GunTrigger(config: config)
        t = 0
        _ = feed(&on, &t, frames: 3, trigger: 0.68)
        #expect(feed(&on, &t, frames: 1, trigger: 0.25) == [.shot])
    }

    @Test func fastPullIgnoresSlowDropsAndOldFrames() {
        var config = GunTriggerConfig()
        config.fastPullDrop = 0.20
        var slow = GunTrigger(config: config)
        var t = 0.0
        _ = feed(&slow, &t, frames: 3, trigger: 0.68)
        _ = feed(&slow, &t, frames: 1, trigger: 0.40)
        #expect(feed(&slow, &t, frames: 1, trigger: 0.28).isEmpty)

        config.slowFrameSec = 0
        var gap = GunTrigger(config: config)
        t = 0
        _ = feed(&gap, &t, frames: 3, trigger: 0.68)
        t += 0.15
        #expect(feed(&gap, &t, frames: 1, trigger: 0.25).isEmpty)
    }

    @Test func noHandForOver300msDropsToNoneAndReportsAbsent() {
        var g = GunTrigger()
        var t = 0.0
        let never = g.update(nil, nowSec: 0)
        #expect(never.handAbsent)      // never seen
        _ = feed(&g, &t, frames: 3, trigger: 0.68)
        let lastSeen = t - dt
        let early = g.update(nil, nowSec: lastSeen + 0.29)
        #expect(!early.handAbsent)
        #expect(g.state == .cocked)
        let snap = g.update(nil, nowSec: lastSeen + 0.31)
        #expect(snap.handAbsent)
        #expect(snap.events == [.lost])
        #expect(g.state == .none)
        let later = g.update(nil, nowSec: lastSeen + 0.40)
        #expect(later.events.isEmpty)
    }

    @Test func glitchFramesMoveNoCounter() {
        var g = GunTrigger()
        var t = 0.0
        _ = feed(&g, &t, frames: 3, trigger: 0.68)
        _ = feed(&g, &t, frames: 1, trigger: 0.25)
        #expect(feed(&g, &t, frames: 3, trigger: 2.5).isEmpty)   // spike: pull count kept
        #expect(feed(&g, &t, frames: 1, trigger: 0.25) == [.shot])
    }

    @Test func shotAimsFromTheLastFullyCockedSample() {
        var g = GunTrigger()
        var t = 0.0
        let steady = Vec2(0.40, 0.60)
        let jerked = Vec2(0.45, 0.50)
        _ = feed(&g, &t, frames: 5, trigger: 0.68, aim: steady)
        var snap = g.update(makeHand(trigger: 0.25, aim: jerked, t: t), nowSec: t)
        t += dt
        snap = g.update(makeHand(trigger: 0.25, aim: jerked, t: t), nowSec: t)
        #expect(snap.events == [.shot])
        #expect(snap.shotAim == steady)
    }

    @Test func filteredAimOverridesTheRawFingertip() {
        var g = GunTrigger()
        var t = 0.0
        let filtered = Vec2(0.1, 0.2)
        for _ in 0..<5 {
            _ = g.update(makeHand(trigger: 0.68, t: t), nowSec: t, aim: filtered)
            t += dt
        }
        _ = g.update(makeHand(trigger: 0.25, t: t), nowSec: t, aim: Vec2(0.9, 0.9))
        t += dt
        let snap = g.update(makeHand(trigger: 0.25, t: t), nowSec: t, aim: Vec2(0.9, 0.9))
        #expect(snap.shotAim == filtered)
    }

    @Test func triggerTravelRunsFromCockedToPulled() {
        var g = GunTrigger()
        var t = 0.0
        _ = feed(&g, &t, frames: 3, trigger: 0.68)
        let cocked = g.update(makeHand(trigger: 0.42, t: t), nowSec: t)
        let half = g.update(makeHand(trigger: 0.36, t: t + dt), nowSec: t + dt)
        let pulled = g.update(makeHand(trigger: 0.10, t: t + 2 * dt), nowSec: t + 2 * dt)
        #expect(cocked.triggerTravel == 0)
        #expect(abs(half.triggerTravel - 0.5) < 1e-4)
        #expect(pulled.triggerTravel == 1)
    }

    // docs/AIM_AND_VISUALS.md §3.2: deep pull and the notes that explain a missed drop.
    // 0.25 above is "pulled but not deep"; 0.15 is deep.

    @Test func aDeepPullFiresOnOneFrame() {
        var g = GunTrigger()
        var t = 0.0
        _ = feed(&g, &t, frames: 3, trigger: 0.68)
        let snap = g.update(makeHand(trigger: 0.15, t: t), nowSec: t)
        #expect(snap.events == [.shot])
        #expect(snap.deepPullShot)
        #expect(snap.pullStartSec == t)
    }

    @Test func aShallowPullStillNeedsTwoFramesAndIsNotCalledDeep() {
        var g = GunTrigger()
        var t = 0.0
        _ = feed(&g, &t, frames: 3, trigger: 0.68)
        #expect(feed(&g, &t, frames: 1, trigger: 0.25).isEmpty)
        let snap = g.update(makeHand(trigger: 0.25, t: t), nowSec: t)
        #expect(snap.events == [.shot])
        #expect(!snap.deepPullShot)
    }

    @Test func deepPullZeroIsOff() {
        var config = GunTriggerConfig()
        config.deepPull = 0
        var g = GunTrigger(config: config)
        var t = 0.0
        _ = feed(&g, &t, frames: 3, trigger: 0.68)
        #expect(feed(&g, &t, frames: 1, trigger: 0.05).isEmpty)
        #expect(feed(&g, &t, frames: 1, trigger: 0.05) == [.shot])
    }

    @Test func deepPullComesFromTuning() {
        var tuning = Tuning()
        tuning.gunDeepPull = 0.12
        tuning.gunNearPullBand = 0.05
        tuning.gunNearPullMs = 200
        tuning.gunRejectRunFrames = 7
        let config = GunTriggerConfig(tuning: tuning)
        #expect(abs(config.deepPull - 0.12) < 1e-6)
        #expect(abs(config.nearPullBand - 0.05) < 1e-6)
        #expect(abs(config.nearPullSec - 0.2) < 1e-9)
        #expect(config.rejectRunFrames == 7)
        #expect(abs(GunTriggerConfig(tuning: Tuning()).deepPull - 0.22) < 1e-6)
    }

    @Test func aNearPullIsNotedOnceAfter100ms() {
        var g = GunTrigger()
        var t = 0.0
        _ = feed(&g, &t, frames: 3, trigger: 0.68)
        var notes: [GunNote] = []
        var events: [GunEvent] = []
        for _ in 0..<12 {            // 0.33 = 0.03 above the pull threshold, 400 ms
            let snap = g.update(makeHand(trigger: 0.33, t: t), nowSec: t)
            notes += snap.notes
            events += snap.events
            t += dt
        }
        #expect(notes == [.nearPull])
        #expect(events.isEmpty)
        #expect(g.lowestSinceCock < 0.34)
    }

    @Test func passingThroughTheBandQuicklyIsNotANearPull() {
        var g = GunTrigger()
        var t = 0.0
        _ = feed(&g, &t, frames: 3, trigger: 0.68)
        var notes: [GunNote] = []
        for trigger: Float in [0.36, 0.33, 0.25, 0.25] {
            notes += g.update(makeHand(trigger: trigger, t: t), nowSec: t).notes
            t += dt
        }
        #expect(notes.isEmpty)
        #expect(g.state == .fired)
    }

    @Test func aNearPullCanBeNotedAgainAfterTheNextCock() {
        var g = GunTrigger()
        var t = 0.0
        _ = feed(&g, &t, frames: 3, trigger: 0.68)
        var count = 0
        for _ in 0..<6 { count += g.update(makeHand(trigger: 0.33, t: t), nowSec: t).notes.count; t += dt }
        _ = feed(&g, &t, frames: 2, trigger: 0.25)       // shot
        _ = feed(&g, &t, frames: 6, trigger: 0.68)       // re-cocked
        for _ in 0..<6 { count += g.update(makeHand(trigger: 0.33, t: t), nowSec: t).notes.count; t += dt }
        #expect(count == 2)
    }

    @Test func losingTheGunWhileCockedSaysWhy() {
        var shape = GunTrigger()
        var t = 0.0
        _ = feed(&shape, &t, frames: 3, trigger: 0.68)
        var notes: [GunNote] = []
        for _ in 0..<6 { notes += shape.update(makeHand(trigger: 0.68, curl: 1.9, t: t), nowSec: t).notes; t += dt }
        #expect(notes == [.lostCockedShape])

        var hand = GunTrigger()
        t = 0
        _ = feed(&hand, &t, frames: 3, trigger: 0.68)
        #expect(hand.update(nil, nowSec: t + 0.4).notes == [.lostCockedHand])
    }

    @Test func losingTheGunAfterAShotIsNotNoted() {
        var g = GunTrigger()
        var t = 0.0
        _ = feed(&g, &t, frames: 3, trigger: 0.68)
        _ = feed(&g, &t, frames: 2, trigger: 0.25)
        #expect(g.state == .fired)
        #expect(g.update(nil, nowSec: t + 0.4).notes.isEmpty)
    }

    @Test func aRunOfRejectedFramesWhileCockedIsNotedOnce() {
        var g = GunTrigger()
        var t = 0.0
        _ = feed(&g, &t, frames: 3, trigger: 0.68)
        var notes: [GunNote] = []
        for _ in 0..<9 { notes += g.update(makeHand(trigger: 2.5, t: t), nowSec: t).notes; t += dt }
        #expect(notes == [.rejectedRun])
        #expect(g.state == .cocked)
    }
}

@Suite struct HintEngineTests {
    /// Runs `seconds` of identical frames at 30 Hz; returns the last hint shown.
    private func run(
        _ h: inout HintEngine, _ t: inout Double, _ seconds: Double, hand: Bool = true,
        state: GunState = .none, rounds: Int = 6, shots: Int = 0
    ) -> GunHint? {
        var last: GunHint?
        for _ in 0..<Int((seconds * 30).rounded()) {
            last = h.update(nowSec: t, handVisible: hand, state: state, rounds: rounds, shots: shots)
            t += 1.0 / 30
        }
        return last
    }

    @Test func eachHintWaitsItsTime() {
        let cases: [(GunHint, Double, Bool, GunState, Int)] = [
            (.reload, 1.5, true, .cocked, 0), (.showHand, 3, false, .none, 6),
            (.makeGun, 4, true, .none, 6), (.dropThumb, 6, true, .cocked, 6),
        ]
        for (hint, wait, hand, state, rounds) in cases {
            var h = HintEngine()
            var t = 0.0
            let early = run(&h, &t, wait - 0.2, hand: hand, state: state, rounds: rounds)
            #expect(early == nil)
            let late = run(&h, &t, 0.4, hand: hand, state: state, rounds: rounds)
            #expect(late == hint)
        }
    }

    @Test func aFollowedHintLingersThenGoes() {
        var h = HintEngine()
        var t = 0.0
        _ = run(&h, &t, 4.2)
        let lingering = run(&h, &t, 0.3, state: .cocked)
        #expect(lingering == .makeGun)
        let gone = run(&h, &t, 0.4, state: .cocked)
        #expect(gone == nil)
    }

    @Test func aHintFollowedTwiceIsNotShownAgain() {
        var h = HintEngine()
        var t = 0.0
        for _ in 0..<2 {
            let shown = run(&h, &t, 4.2)
            #expect(shown == .makeGun)
            _ = run(&h, &t, 1, state: .cocked)
        }
        h.restart(shots: 0)
        let third = run(&h, &t, 10)
        #expect(third == nil)
    }

    @Test func shootingKeepsTheDropThumbHintAway() {
        var h = HintEngine()
        var t = 0.0
        for shot in 1...5 {
            let hint = run(&h, &t, 4, state: .cocked, shots: shot)
            #expect(hint == nil)
        }
    }
}

@Suite struct MagazineTests {
    @Test func sixShotsThenDryThenReload() {
        var m = Magazine()
        for remaining in stride(from: 5, through: 0, by: -1) {
            let r = m.fire()
            #expect(r == .fired(remaining: remaining))
        }
        let dry = m.fire()
        #expect(dry == .dry)
        #expect(m.rounds == 0)
        let reloaded = m.reload()
        #expect(reloaded)
        #expect(m.rounds == 6)
    }

    @Test func reloadOfAFullMagazineIsNotAnEvent() {
        var m = Magazine()
        let first = m.reload()
        _ = m.fire()
        let second = m.reload()
        let third = m.reload()
        #expect(!first)
        #expect(second)
        #expect(!third)
    }
}
