import Foundation

/// Shape measures of one hand (PLAN.md §7.2); ratios of distances, so unit-free.
public struct GunMeasures: Sendable, Equatable {
    /// Thumb tip to the index segment, over the palm length. Cocked ~0.68, pulled ~0.18.
    public var trigger: Float
    /// Index finger straightness; 1.0 = straight.
    public var straight: Float
    /// Ring and pinky curl; curled ~0.9, open ~1.9.
    public var curl: Float

    public init(trigger: Float, straight: Float, curl: Float) {
        self.trigger = trigger
        self.straight = straight
        self.curl = curl
    }
}

public enum GunGesture {
    /// Returns nil when the sample has no 21 points or the palm length is below 1e-4.
    public static func measure(_ sample: HandPoseSample) -> GunMeasures? {
        let w = sample.worldM
        guard w.count == HandLandmark.count else { return nil }
        let wrist = w[HandLandmark.wrist]
        let ref = (wrist - w[HandLandmark.middleMcp]).length
        guard ref >= 1e-4 else { return nil }

        let mcp = w[HandLandmark.indexMcp]
        let pip = w[HandLandmark.indexPip]
        let dip = w[HandLandmark.indexDip]
        let tip = w[HandLandmark.indexTip]
        let trigger = distance(w[HandLandmark.thumbTip], toSegmentFrom: mcp, to: tip) / ref

        let chain = (pip - mcp).length + (dip - pip).length + (tip - dip).length
        guard chain >= 1e-6 else { return nil }
        let straight = (tip - mcp).length / chain

        let ringBase = (w[HandLandmark.ringMcp] - wrist).length
        let pinkyBase = (w[HandLandmark.pinkyMcp] - wrist).length
        guard ringBase >= 1e-6, pinkyBase >= 1e-6 else { return nil }
        let curl = ((w[HandLandmark.ringTip] - wrist).length / ringBase
            + (w[HandLandmark.pinkyTip] - wrist).length / pinkyBase) / 2

        return GunMeasures(trigger: trigger, straight: straight, curl: curl)
    }

    /// Distance from `p` to the segment a-b, with the parameter clamped to [0, 1].
    static func distance(_ p: Vec3, toSegmentFrom a: Vec3, to b: Vec3) -> Float {
        let ab = b - a
        let lengthSquared = ab.lengthSquared
        guard lengthSquared > 0 else { return (p - a).length }
        let t = max(0, min(1, (p - a).dot(ab) / lengthSquared))
        return (p - (a + ab * t)).length
    }
}

/// Constants of PLAN.md §7.3 (ported from FletchFlow `config.py`). The tracker runs at
/// 30 Hz, and at 60 Hz while the gun is up (docs/FEEL.md §2.2), so `pullFrames` and
/// `recockFrames` confirm twice as fast there; losing the shape also needs its 30 Hz time.
public struct GunTriggerConfig: Sendable, Equatable {
    public var triggerPull: Float = 0.30
    public var triggerReset: Float = 0.42
    public var triggerGlitch: Float = 2.0
    public var straightOn: Float = 0.85
    public var straightOff: Float = 0.72
    public var curlOn: Float = 1.40
    public var curlOff: Float = 1.65
    public var armFrames = 3
    public var pullFrames = 2
    public var recockFrames = 2
    public var minRefireSec = 0.150
    public var shapeLostFrames = 6
    public var handLostSec = 0.300
    public var aimHistory = 30
    public var aimLookbackMaxSec = 0.250
    /// One frame fires when the trigger fell by at least this since the previous frame
    /// (at most 100 ms earlier). 9 = off.
    public var fastPullDrop: Float = 9
    static let fastPullMaxGapSec = 0.100
    /// Deep pull (docs/AIM_AND_VISUALS.md §3.2 #3): one frame fires when the trigger is at or
    /// below this, well under `triggerPull`. 0 = off.
    public var deepPull: Float = 0.22
    /// Near pull (§3.2 #5): while cocked, the trigger stays above `triggerPull` but within
    /// this band of it for `nearPullSec` without a shot. Reported, never fired.
    public var nearPullBand: Float = 0.08
    public var nearPullSec = 0.100
    /// While cocked, this many rejected frames in a row are reported once (§3.2 #5).
    public var rejectRunFrames = 5
    /// Pull grace (docs/AIM_AND_VISUALS.md §3.2 #6): once a pull has begun, this many frames
    /// that bounce back above `triggerPull` (but stay under `triggerReset`) keep the count.
    public var pullGraceFrames = 1
    /// Flick (§3.2 #6): a pull that reached `triggerPull` but came back to `triggerReset`
    /// before it was confirmed still fires, on the frame it came back.
    public var flickFire = true
    /// Slow frames (§3.2 #6): when the gap to the previous frame is at least this, one pulled
    /// frame fires (at 20 Hz and below two frames would take 100 ms). 0 = off.
    public var slowFrameSec = 0.045
    /// Shortest time `shapeLostFrames` may span: its length at 30 Hz, less 5 %.
    var shapeLostMinSec: Double { Double(shapeLostFrames - 1) / 30 * 0.95 }

    public init() {}

    /// The live-tunable values (`Tuning` keys `gun...`).
    public init(tuning t: Tuning) {
        triggerPull = Float(t.gunTriggerPull)
        triggerReset = Float(t.gunTriggerReset)
        triggerGlitch = Float(t.gunTriggerGlitch)
        straightOn = Float(t.gunStraightOn)
        straightOff = Float(t.gunStraightOff)
        curlOn = Float(t.gunCurlOn)
        curlOff = Float(t.gunCurlOff)
        armFrames = max(1, t.gunArmFrames)
        pullFrames = max(1, t.gunPullFrames)
        recockFrames = max(1, t.gunRecockFrames)
        minRefireSec = t.gunMinRefireMs / 1000
        shapeLostFrames = max(1, t.gunShapeLostFrames)
        handLostSec = t.gunHandLostMs / 1000
        aimHistory = max(1, t.gunAimHistory)
        aimLookbackMaxSec = t.gunAimLookbackMaxMs / 1000
        fastPullDrop = Float(t.gunFastPullDrop)
        deepPull = Float(t.gunDeepPull)
        nearPullBand = Float(t.gunNearPullBand)
        nearPullSec = t.gunNearPullMs / 1000
        rejectRunFrames = max(1, t.gunRejectRunFrames)
        pullGraceFrames = max(0, t.gunPullGraceFrames)
        flickFire = t.gunFlickFire
        slowFrameSec = t.gunSlowFrameMs / 1000
    }

    /// `flat`: the hand points come from Apple Vision (2D, docs/AIM_AND_VISUALS.md §3.2 #7),
    /// whose thumb distances run larger; pull and reset then come from `gunVision...`.
    public init(tuning t: Tuning, flat: Bool) {
        self.init(tuning: t)
        if flat {
            triggerPull = Float(t.gunVisionTriggerPull)
            triggerReset = Float(t.gunVisionTriggerReset)
        }
    }
}

public enum GunState: UInt8, Sendable, Equatable { case none, cocked, fired }

public enum GunEvent: UInt8, Sendable, Equatable { case cock, shot, lost }

/// Things worth logging that change nothing (docs/AIM_AND_VISUALS.md §3.2 #5): they show why
/// a thumb drop did not fire.
public enum GunNote: UInt8, Sendable, Equatable {
    /// Cocked, the trigger sat just above the pull threshold for `nearPullSec` with no shot.
    case nearPull
    /// Dropped from cocked to none because the gun shape was lost.
    case lostCockedShape
    /// Dropped from cocked to none because the hand was not seen for `handLostSec`.
    case lostCockedHand
    /// Cocked, `rejectRunFrames` frames in a row were rejected (low confidence or a spike).
    case rejectedRun
}

/// Which rule fired a shot (docs/AIM_AND_VISUALS.md §3.2), for the log.
public enum ShotRule: UInt8, Sendable, Equatable {
    /// `pullFrames` pulled frames (grace frames allowed between them).
    case confirmed
    /// One frame at or below `deepPull`.
    case deep
    /// One frame that fell by `fastPullDrop`.
    case fast
    /// One pulled frame after a gap of `slowFrameSec` or more.
    case slow
    /// The pull came back up before it was confirmed.
    case flick
}

/// What `GunTrigger.update` reports for one tracker frame.
public struct GunSnapshot: Sendable, Equatable {
    public var state: GunState
    /// Events of this frame, in order; usually empty.
    public var events: [GunEvent]
    /// Measures of this frame; nil when there was no hand or the frame was rejected.
    public var measures: GunMeasures?
    /// Trigger travel for the HUD, 0 (cocked) ... 1 (pulled).
    public var triggerTravel: Float
    /// True when no hand has been seen for more than `handLostSec` (also before the first
    /// hand). The magazine reloads on this (PLAN.md §1A.3).
    public var handAbsent: Bool
    /// On a `shot` event: the aim point chosen by the lookback rule. Otherwise nil.
    public var shotAim: Vec2?
    /// On a `shot` event: the time of that aim point, when the target must have been there.
    public var shotAimSec: Double?
    /// On a `shot` event: time of the first pulled frame, so latency measured from it
    /// includes the confirmation frames.
    public var pullStartSec: Double?
    /// Notes of this frame, for the log; usually empty.
    public var notes: [GunNote] = []
    /// On a `shot` event: true when it fired on one frame by the deep-pull rule.
    public var deepPullShot = false
    /// On a `shot` event: the rule that fired it.
    public var shotRule: ShotRule?
}

/// Thumb-drop trigger state machine (PLAN.md §7.3).
public struct GunTrigger: Sendable {
    public var config: GunTriggerConfig
    public private(set) var state: GunState = .none

    private var armCount = 0
    private var pullCount = 0
    private var graceUsed = 0
    private var recockCount = 0
    private var shapeLostCount = 0
    private var shapeLostSince = 0.0
    private var pullStart = 0.0
    private var lastSeenSec: Double?
    private var lastShotSec = -Double.infinity
    private var nearSince: Double?
    private var nearReported = false
    private var rejectRun = 0
    /// Lowest trigger seen since the gun last cocked; logged with a near pull.
    public private(set) var lowestSinceCock: Float = .infinity
    private var history: [(timeSec: Double, aim: Vec2, trigger: Float)] = []

    public init(config: GunTriggerConfig = GunTriggerConfig()) {
        self.config = config
    }

    /// Call once per tracker result. `sample` is nil when the tracker saw no hand.
    /// `aim` is the (filtered) fingertip to remember for the lookback rule; it defaults
    /// to the sample's raw index fingertip.
    public mutating func update(_ sample: HandPoseSample?, nowSec: Double, aim: Vec2? = nil) -> GunSnapshot {
        var events: [GunEvent] = []

        guard let sample else {
            let absent = lastSeenSec.map { nowSec - $0 > config.handLostSec } ?? true
            var notes: [GunNote] = []
            if absent, state != .none {
                if state == .cocked { notes.append(.lostCockedHand) }
                toNone()
                events.append(.lost)
            }
            return GunSnapshot(
                state: state, events: events, measures: nil, triggerTravel: 0, handAbsent: absent, shotAim: nil,
                notes: notes)
        }
        lastSeenSec = nowSec

        guard let m = GunGesture.measure(sample), m.trigger <= config.triggerGlitch else {
            // Rejected frame or tracking spike: the hand counts as seen, no counter moves.
            var notes: [GunNote] = []
            if state == .cocked {
                rejectRun += 1
                if rejectRun == config.rejectRunFrames { notes.append(.rejectedRun) }
            }
            return GunSnapshot(
                state: state, events: [], measures: nil, triggerTravel: 0, handAbsent: false, shotAim: nil,
                notes: notes)
        }
        rejectRun = 0
        var notes: [GunNote] = []

        let fingertip = aim ?? (sample.viewport.count == HandLandmark.count ? sample.viewport[HandLandmark.indexTip] : .zero)
        let previous = history.last
        history.append((nowSec, fingertip, m.trigger))
        if history.count > config.aimHistory { history.removeFirst(history.count - config.aimHistory) }

        let shapeOn = m.straight >= config.straightOn && m.curl <= config.curlOn
        let shapeOff = m.straight < config.straightOff || m.curl > config.curlOff
        var shotAim: Vec2?
        var shotAimSec: Double?
        var pullStartSec: Double?
        var deepPullShot = false
        var shotRule: ShotRule?

        if state != .none {
            shapeLostCount = shapeOff ? shapeLostCount + 1 : 0
            if shapeLostCount == 1 { shapeLostSince = nowSec }
            if shapeLostCount >= config.shapeLostFrames, nowSec - shapeLostSince >= config.shapeLostMinSec {
                if state == .cocked { notes.append(.lostCockedShape) }
                toNone()
                events.append(.lost)
            }
        }

        switch state {
        case .none:
            if events.isEmpty {
                armCount = (shapeOn && m.trigger >= config.triggerReset) ? armCount + 1 : 0
                if armCount >= config.armFrames {
                    state = .cocked
                    resetCounters()
                    events.append(.cock)
                }
            }
        case .cocked:
            lowestSinceCock = min(lowestSinceCock, m.trigger)
            let pulled = m.trigger <= config.triggerPull
            var flick = false
            if pulled {
                pullCount += 1
                graceUsed = 0
                if pullCount == 1 { pullStart = nowSec }
            } else if pullCount > 0, m.trigger < config.triggerReset, graceUsed < config.pullGraceFrames {
                graceUsed += 1
            } else {
                flick = pullCount > 0 && config.flickFire && m.trigger >= config.triggerReset
                pullCount = 0
                graceUsed = 0
            }
            let firstPulled = pulled && pullCount == 1
            let gap = previous.map { nowSec - $0.timeSec }
            let fastPull = firstPulled && previous.map {
                nowSec - $0.timeSec <= GunTriggerConfig.fastPullMaxGapSec && $0.trigger - m.trigger >= config.fastPullDrop
            } ?? false
            let deepPull = firstPulled && config.deepPull > 0 && m.trigger <= config.deepPull
            let slowPull = firstPulled && config.slowFrameSec > 0 && (gap ?? 0) >= config.slowFrameSec
            let confirmed = pulled && pullCount >= config.pullFrames
            let isNear = m.trigger > config.triggerPull && m.trigger <= config.triggerPull + config.nearPullBand
            if isNear {
                if nearSince == nil { nearSince = nowSec }
                if !nearReported, let since = nearSince, nowSec - since >= config.nearPullSec {
                    nearReported = true
                    notes.append(.nearPull)
                }
            } else {
                nearSince = nil
            }
            if confirmed || fastPull || deepPull || slowPull || flick {
                let rule: ShotRule = confirmed ? .confirmed : fastPull ? .fast : deepPull ? .deep : slowPull ? .slow : .flick
                deepPullShot = rule == .deep
                shotRule = rule
                state = .fired
                let startedAt = pullStart
                resetCounters()
                lastShotSec = nowSec
                pullStartSec = startedAt
                (shotAim, shotAimSec) = lookbackAim(nowSec: nowSec, before: startedAt, current: fingertip)
                events.append(.shot)
            }
        case .fired:
            recockCount = m.trigger >= config.triggerReset ? recockCount + 1 : 0
            if recockCount >= config.recockFrames, nowSec - lastShotSec >= config.minRefireSec {
                state = .cocked
                resetCounters()
                events.append(.cock)
            }
        }

        let span = config.triggerReset - config.triggerPull
        let travel = span > 0 ? max(0, min(1, (config.triggerReset - m.trigger) / span)) : 0
        return GunSnapshot(
            state: state, events: events, measures: m, triggerTravel: state == .none ? 0 : travel,
            handAbsent: false, shotAim: shotAim, shotAimSec: shotAimSec, pullStartSec: pullStartSec,
            notes: notes, deepPullShot: deepPullShot, shotRule: shotRule)
    }

    /// Lookback rule: the newest sample in the last 250 ms, from before the pull began, whose
    /// trigger is fully cocked (in [reset, glitch]); failing that the oldest sample in the
    /// window; failing that the current one. Dropping the thumb jerks the hand, so the firing
    /// frame is not used (nor, after a flick, the frame the thumb came back up on).
    private func lookbackAim(nowSec: Double, before pullStart: Double, current: Vec2) -> (Vec2, Double) {
        let window = history.filter { nowSec - $0.timeSec <= config.aimLookbackMaxSec && $0.timeSec < pullStart }
        if let cocked = window.last(where: { $0.trigger >= config.triggerReset && $0.trigger <= config.triggerGlitch }) {
            return (cocked.aim, cocked.timeSec)
        }
        return window.first.map { ($0.aim, $0.timeSec) } ?? (current, nowSec)
    }

    private mutating func toNone() {
        state = .none
        resetCounters()
        history.removeAll()
    }

    private mutating func resetCounters() {
        nearSince = nil
        nearReported = false
        rejectRun = 0
        lowestSinceCock = .infinity
        armCount = 0
        pullCount = 0
        graceUsed = 0
        recockCount = 0
        shapeLostCount = 0
    }
}

/// Six-round magazine (PLAN.md §1A.3). Taking the hand out of view reloads it.
public struct Magazine: Sendable, Equatable {
    public enum FireResult: Sendable, Equatable {
        /// A shot left; `remaining` rounds are loaded afterwards (0 = now empty).
        case fired(remaining: Int)
        /// Empty: no shot, click.
        case dry
    }

    public let size: Int
    public private(set) var rounds: Int

    public init(size: Int = 6) {
        self.size = max(1, size)
        rounds = self.size
    }

    public mutating func fire() -> FireResult {
        guard rounds > 0 else { return .dry }
        rounds -= 1
        return .fired(remaining: rounds)
    }

    /// Fills the magazine. Returns false when it was already full (no reload event).
    public mutating func reload() -> Bool {
        guard rounds < size else { return false }
        rounds = size
        return true
    }
}
