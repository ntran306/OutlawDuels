import Foundation

/// Where a bot's phone walks, by distance covered, so its speed can change on the way
/// (PLAN.md §1B.4). Shared frame, metres.
public enum BotPath: Sendable, Equatable {
    case still(Vec3)
    /// Back and forth on a horizontal line through `centre`, at right angles to the view
    /// direction `facingYawRad` (§5).
    case strafe(centre: Vec3, facingYawRad: Float, halfWidthM: Float)
    /// Around a square, starting at its corner nearest the origin of `centre`.
    case walkSquare(centre: Vec3, sideM: Float)

    public func position(afterM distance: Float) -> Vec3 {
        switch self {
        case .still(let p):
            return p
        case .strafe(let centre, let yaw, let half):
            guard half > 0 else { return centre }
            // From the centre to the right, back through it to the left, and home: 4 halves.
            let s = distance.truncatingRemainder(dividingBy: 4 * half)
            let offset = s < half ? s : s < 3 * half ? 2 * half - s : s - 4 * half
            return centre + Vec3(1, 0, 0).rotatedY(yaw) * offset
        case .walkSquare(let centre, let side):
            guard side > 0 else { return centre }
            let s = distance.truncatingRemainder(dividingBy: 4 * side)
            let h = side / 2
            switch s {
            case ..<side: return centre + Vec3(s - h, 0, -h)
            case ..<(2 * side): return centre + Vec3(h, 0, s - side - h)
            case ..<(3 * side): return centre + Vec3(h - (s - 2 * side), 0, h)
            default: return centre + Vec3(-h, 0, h - (s - 3 * side))
            }
        }
    }
}

/// How good a bot is; made from one number by `BotDirector`.
public struct BotSkill: Sendable, Equatable {
    public var intervalSec: Double
    /// Against someone who stands still.
    public var hitChance: Double
    /// From the arm coming up to the shot: the time to dodge.
    public var telegraphSec: Double
    public var speedMs: Double

    public init(intervalSec: Double, hitChance: Double, telegraphSec: Double, speedMs: Double) {
        self.intervalSec = intervalSec
        self.hitChance = hitChance
        self.telegraphSec = telegraphSec
        self.speedMs = speedMs
    }

    /// `level` 0...1 on straight lines between the two ends in `Tuning`.
    public init(level: Double, tuning t: Tuning = Tuning()) {
        let f = min(max(level, 0), 1)
        func mix(_ easy: Double, _ hard: Double) -> Double { easy + (hard - easy) * f }
        intervalSec = mix(t.botIntervalEasyS, t.botIntervalHardS)
        hitChance = mix(t.botHitEasy, t.botHitHard)
        telegraphSec = mix(t.botTelegraphEasyS, t.botTelegraphHardS)
        speedMs = mix(t.botSpeedEasyMs, t.botSpeedHardMs)
    }
}

/// Keeps a bot duel close (PLAN.md §1B.4): the bot gets better when the player wins and
/// easier when the player loses. For bots only; nothing balances people against each other.
public struct BotDirector: Sendable, Equatable {
    /// 0...1.
    public private(set) var skill: Double
    private let up: Double
    private let down: Double

    /// `skill` nil = the starting value.
    public init(skill: Double? = nil, tuning t: Tuning = Tuning()) {
        self.skill = min(max(skill ?? t.botSkillStart, 0), 1)
        up = t.botSkillUp
        down = t.botSkillDown
    }

    public mutating func botDied() { skill = min(1, skill + up) }
    public mutating func playerDied() { skill = max(0, skill - down) }

    /// What the player is shown: 1...10.
    public var level: Int { 1 + Int((skill * 9).rounded()) }
}

/// An opponent that plays through the same client as a phone (PLAN.md §1B.4). It walks its
/// path, faces the nearest enemy, raises its arm, and fires where that enemy's head was when
/// the arm came up. Whoever moves away in time is missed.
public final class BotPlayer {
    private enum Gun: Equatable {
        case idle
        case wait(dueSec: Double)
        case raise(dueSec: Double, aim: Vec3)
    }

    public let client: MatchClient
    public var skill: BotSkill
    public private(set) var pose: Pose
    /// The arm is up: a shot is coming.
    public var isAiming: Bool { if case .raise = gun { true } else { false } }

    private var path: BotPath
    private let time: any TimeSource
    private let tuning: Tuning
    private var rng: SplitMix64
    private var gun = Gun.idle
    private var rounds: Int
    private var walkedM: Float = 0
    private var lastTickSec: Double

    public init(client: MatchClient, path: BotPath, facing: Vec3, skill: BotSkill, time: any TimeSource, tuning: Tuning = Tuning(), seed: UInt64) {
        self.client = client
        self.path = path
        self.skill = skill
        self.time = time
        self.tuning = tuning
        rng = SplitMix64(seed: seed)
        rounds = max(1, tuning.gunMagSize)
        lastTickSec = time.nowSec
        pose = Pose(position: path.position(afterM: 0), rotation: .looking(along: facing))
    }

    /// Puts it somewhere else, looking along `facing`.
    public func place(on path: BotPath, facing: Vec3) {
        self.path = path
        walkedM = 0
        pose = Pose(position: path.position(afterM: 0), rotation: .looking(along: facing))
    }

    /// Call every frame.
    public func tick() {
        let now = time.nowSec
        let dt = max(0, now - lastTickSec)
        lastTickSec = now
        let isUp = client.mayShoot
        if isUp { walkedM += Float(skill.speedMs * dt) }
        pose.position = path.position(afterM: walkedM)

        let target = nearestEnemy(now)
        if isUp, let target { pose.rotation = .looking(along: target - pose.position) }
        updateGun(now, canFight: isUp && client.me?.lifeState == .alive, target: target)
        client.setPose(pose, isAiming: isAiming)
        client.tick()
    }

    private func nearestEnemy(_ now: Double) -> Vec3? {
        client.livingEnemies
            .compactMap { client.headCentre(of: $0.playerId, atSec: now) }
            .min { ($0 - pose.position).lengthSquared < ($1 - pose.position).lengthSquared }
    }

    /// The transition table of PLAN.md §1B.4.
    private func updateGun(_ now: Double, canFight: Bool, target: Vec3?) {
        guard canFight, let target else {
            gun = .idle
            return
        }
        switch gun {
        case .idle:
            rounds = max(1, tuning.gunMagSize)
            let low = max(0, tuning.botDrawMinS)
            gun = .wait(dueSec: now + Double.random(in: low...max(low, tuning.botDrawMaxS), using: &rng))
        case .wait(let due):
            if now >= due - skill.telegraphSec { gun = .raise(dueSec: due, aim: aimPoint(target)) }
        case .raise(let due, let aim):
            guard now >= due else { return }
            client.shoot(Ray(origin: pose.position, direction: aim - pose.position), atSec: now)
            rounds -= 1
            var next = now + skill.intervalSec * Double.random(in: 0.75...1.25, using: &rng)
            if rounds == 0 {
                rounds = max(1, tuning.gunMagSize)
                next += tuning.botReloadS
            }
            gun = .wait(dueSec: next)
        }
    }

    /// The head itself for a hit; for a miss, 0.45–0.90 m beside or above it, never below:
    /// a shot into the floor looks like a mistake.
    private func aimPoint(_ head: Vec3) -> Vec3 {
        guard Double.random(in: 0..<1, using: &rng) >= skill.hitChance else { return head }
        let toHead = (head - pose.position).normalized
        let right = toHead.cross(Vec3(0, 1, 0)).normalized
        let up = right.cross(toHead)
        let angle = Double.random(in: 0...Double.pi, using: &rng)
        let offset = Float.random(in: 0.45...0.90, using: &rng)
        return head + (right * Float(cos(angle)) + up * Float(sin(angle))) * offset
    }
}
