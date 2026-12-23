import Foundation

/// Score rings of PLAN.md §13.1 (P, FletchFlow `SCORE_RINGS`): distance from the centre as
/// a fraction of the radius.
public enum Scoring {
    public enum Ring: UInt8, Sendable, Equatable { case bull = 0, middle = 1, outer = 2 }

    public static func ring(offsetFraction f: Float) -> Ring? {
        if f <= 0.28 { return .bull }
        if f <= 0.60 { return .middle }
        if f <= 1.00 { return .outer }
        return nil
    }

    public static func points(_ ring: Ring?) -> Int {
        switch ring {
        case .bull: return 10
        case .middle: return 5
        case .outer: return 2
        case nil: return 0
        }
    }
}

/// SplitMix64: a small seeded generator, so a round can be replayed in a test.
public struct SplitMix64: RandomNumberGenerator, Sendable {
    private var state: UInt64

    public init(seed: UInt64) {
        state = seed
    }

    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Practice Range settings (§13.1), filled from `Tuning` keys `range...`.
public struct RangeConfig: Sendable, Equatable {
    public var roundSec: Double = 60
    public var targetRadiusM: Float = 0.25
    /// One slot per distance; three targets at a time.
    public var distancesM: [Float] = [3, 5, 8]
    /// Height of the target centre above the floor.
    public var heightMinM: Float = 1.2
    public var heightMaxM: Float = 1.8
    /// No plane detection runs, so the floor is taken this far below the phone at round
    /// start (T).
    public var eyeHeightM: Float = 1.4
    public var respawnSec: Double = 0.8
    /// New targets stand within this many degrees either side of where the player faced.
    public var bearingDeg: Float = 40
    /// Live targets stay at least this many degrees apart, seen from the player.
    public var minSeparationDeg: Float = 12
    public var limits = ShotLimits()

    public init() {}

    public init(tuning t: Tuning) {
        roundSec = t.rangeRoundS
        targetRadiusM = Float(t.rangeTargetRadiusM)
        distancesM = [Float(t.rangeNearM), Float(t.rangeMidM), Float(t.rangeFarM)]
        heightMinM = Float(t.rangeHeightMinM)
        heightMaxM = Float(t.rangeHeightMaxM)
        eyeHeightM = Float(t.rangeEyeHeightM)
        respawnSec = t.rangeRespawnS
        bearingDeg = Float(t.rangeBearingDeg)
        limits.maxRangeM = Float(t.maxRangeM)
        limits.muzzleDistM = Float(t.muzzleDistM)
    }
}

public struct RangeTarget: Sendable, Equatable {
    /// Unique within the round, wraps at 255 (254 is the last; 255 means none).
    public var id: UInt8
    /// Index into `RangeConfig.distancesM`.
    public var slot: Int
    public var disc: TargetDisc
    /// Bearing from the player's start position, radians, §5 yaw convention.
    public var bearingRad: Float
}

public enum RangeEvent: Sendable, Equatable {
    case spawned(RangeTarget)
    case removed(id: UInt8)
    case roundOver
}

public struct RangeShotOutcome: Sendable, Equatable {
    public var result: ShotResult
    public var ring: Scoring.Ring?
    public var points: Int
    /// True when this shot started the round clock (no count, GUI.md §7.1).
    public var startedRound: Bool
    /// False when the round was over and the shot was ignored.
    public var counted: Bool
}

/// One Practice Range round (PLAN.md §13.1).
///
/// | From | To | Condition |
/// |---|---|---|
/// | waiting | running | `startClock` (after a count) or the first shot (no count) |
/// | running | over | `roundSec` elapsed since the clock started (paused time excluded) |
public struct PracticeRange: Sendable {
    public enum Phase: Sendable, Equatable { case waiting, running, over }

    public let config: RangeConfig
    public let origin: Vec3
    public let forwardYaw: Float
    public private(set) var phase: Phase = .waiting
    public private(set) var targets: [RangeTarget] = []
    public private(set) var score = 0
    public private(set) var shots = 0
    public private(set) var hits = 0
    public private(set) var bulls = 0
    /// Hits in a row without a miss (docs/FEEL.md §4), and the best of the round.
    public private(set) var streak = 0
    public private(set) var bestStreak = 0

    private var rng: SplitMix64
    private var startSec: Double?
    private var pausedAt: Double?
    private var pausedTotal = 0.0
    private var respawns: [(slot: Int, atSec: Double, previousBearing: Float)] = []
    private var nextId: UInt8 = 0

    /// `origin`: the camera position at round start; `forwardYaw`: the way it looked (§5).
    public init(config: RangeConfig, origin: Vec3, forwardYaw: Float, seed: UInt64) {
        self.config = config
        self.origin = origin
        self.forwardYaw = forwardYaw
        rng = SplitMix64(seed: seed)
        for slot in config.distancesM.indices {
            targets.append(makeTarget(slot: slot, avoid: nil))
        }
    }

    public var initialEvents: [RangeEvent] { targets.map { .spawned($0) } }

    public mutating func startClock(at t: Double) {
        guard phase == .waiting else { return }
        phase = .running
        startSec = t
    }

    public mutating func pause(at t: Double) {
        guard phase == .running, pausedAt == nil else { return }
        pausedAt = t
    }

    public mutating func resume(at t: Double) {
        guard let pausedAt else { return }
        pausedTotal += max(0, t - pausedAt)
        self.pausedAt = nil
    }

    public func elapsed(at t: Double) -> Double {
        guard let startSec else { return 0 }
        let now = pausedAt ?? t
        return max(0, now - startSec - pausedTotal)
    }

    public func timeLeft(at t: Double) -> Double {
        max(0, config.roundSec - elapsed(at: t))
    }

    /// Scores a shot. In `waiting` the shot starts the clock and still counts.
    public mutating func shoot(ray: Ray, at t: Double) -> (outcome: RangeShotOutcome, events: [RangeEvent]) {
        let discs = targets.map(\.disc)
        let result = resolveShot(ray: ray, discs: discs, limits: config.limits)
        guard phase != .over, pausedAt == nil else {
            return (RangeShotOutcome(result: result, ring: nil, points: 0, startedRound: false, counted: false), [])
        }
        var started = false
        if phase == .waiting {
            startClock(at: t)
            started = true
        }
        shots += 1
        var events: [RangeEvent] = []
        var ring: Scoring.Ring?
        var points = 0
        if result.kind == .rangeTarget, let index = targets.firstIndex(where: { $0.id == result.targetId }) {
            ring = Scoring.ring(offsetFraction: result.offsetFraction)
            points = Scoring.points(ring)
            score += points
            hits += 1
            if ring == .bull { bulls += 1 }
            streak += 1
            bestStreak = max(bestStreak, streak)
            let hit = targets.remove(at: index)
            respawns.append((hit.slot, t + config.respawnSec, hit.bearingRad))
            events.append(.removed(id: hit.id))
        } else {
            streak = 0
        }
        return (RangeShotOutcome(result: result, ring: ring, points: points, startedRound: started, counted: true), events)
    }

    /// Respawns due targets and ends the round. Call a few times a second.
    public mutating func tick(at t: Double) -> [RangeEvent] {
        guard phase != .over else { return [] }
        var events: [RangeEvent] = []
        if phase == .running, pausedAt == nil, elapsed(at: t) >= config.roundSec {
            phase = .over
            events += targets.map { .removed(id: $0.id) }
            targets.removeAll()
            respawns.removeAll()
            events.append(.roundOver)
            return events
        }
        guard pausedAt == nil else { return [] }
        var due: [(slot: Int, atSec: Double, previousBearing: Float)] = []
        respawns.removeAll { entry in
            if entry.atSec <= t {
                due.append(entry)
                return true
            }
            return false
        }
        for entry in due {
            let target = makeTarget(slot: entry.slot, avoid: entry.previousBearing)
            targets.append(target)
            events.append(.spawned(target))
        }
        return events
    }

    // MARK: Placement

    private mutating func makeTarget(slot: Int, avoid previousBearing: Float?) -> RangeTarget {
        let span = config.bearingDeg * .pi / 180
        let separation = config.minSeparationDeg * .pi / 180
        var bearing = forwardYaw
        for attempt in 0..<24 {
            bearing = forwardYaw + Float.random(in: -span...span, using: &rng)
            let clearOfOthers = targets.allSatisfy { abs(Self.angleDifference($0.bearingRad, bearing)) >= separation }
            let moved = previousBearing.map { abs(Self.angleDifference($0, bearing)) >= separation } ?? true
            if (clearOfOthers && moved) || attempt == 23 { break }
        }
        let distance = config.distancesM[slot]
        let floorY = origin.y - config.eyeHeightM
        let height = Float.random(in: config.heightMinM...max(config.heightMinM, config.heightMaxM), using: &rng)
        let ground = Vec3(0, 0, -1).rotatedY(bearing) * distance
        let centre = Vec3(origin.x + ground.x, floorY + height, origin.z + ground.z)
        let toPlayer = Vec3(origin.x - centre.x, 0, origin.z - centre.z)
        let id = nextId
        nextId = nextId == 254 ? 0 : nextId + 1
        return RangeTarget(
            id: id, slot: slot,
            disc: TargetDisc(id: id, centre: centre, normal: toPlayer, radius: config.targetRadiusM),
            bearingRad: bearing)
    }

    static func angleDifference(_ a: Float, _ b: Float) -> Float {
        var d = a - b
        while d > .pi { d -= 2 * .pi }
        while d < -.pi { d += 2 * .pi }
        return d
    }
}
