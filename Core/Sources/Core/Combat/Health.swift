import Foundation

/// A player's health with the resistance rule of PLAN.md §1A.3.
public struct Health: Sendable, Equatable {
    public let maxHp: Int
    public private(set) var hp: Int

    public init(maxHp: Int = 100) {
        self.maxHp = max(1, maxHp)
        hp = self.maxHp
    }

    public var isDead: Bool { hp <= 0 }

    /// `damage = max(1, round_half_up(base * multiplier))`,
    /// `multiplier = floor + (1 - floor) * hpBefore / maxHp` (1.0 at full health, `floor` at 0).
    public static func damage(base: Double, hpBefore: Int, maxHp: Int = 100, resistFloor: Double = 0.5) -> Int {
        let fraction = Double(max(0, min(hpBefore, maxHp))) / Double(max(1, maxHp))
        let multiplier = resistFloor + (1 - resistFloor) * fraction
        // The small epsilon keeps exact halves (9.5) rounding up despite binary floating point.
        return max(1, Int((base * multiplier + 0.5 + 1e-9).rounded(.down)))
    }

    /// Applies one hit and returns the damage dealt. A dead player takes no damage.
    @discardableResult
    public mutating func takeHit(base: Double, resistFloor: Double = 0.5) -> Int {
        guard !isDead else { return 0 }
        let dealt = Health.damage(base: base, hpBefore: hp, maxHp: maxHp, resistFloor: resistFloor)
        hp = max(0, hp - dealt)
        return dealt
    }

    public mutating func restore() {
        hp = maxHp
    }
}

/// Opacity and haptic formulas of the hit-taken effects (docs/GUI.md §5.1, PLAN.md §1A.5, §1A.6).
public enum HitEffects {
    private static func missing(_ hp: Int, _ maxHp: Int) -> Double {
        1 - Double(max(0, min(hp, maxHp))) / Double(max(1, maxHp))
    }

    /// Held red edge at low health: `maxOpacity * (1 - hp / maxHp)^2`.
    public static func lowHealthOpacity(hp: Int, maxHp: Int = 100, maxOpacity: Double = 0.6) -> Double {
        let m = missing(hp, maxHp)
        return maxOpacity * m * m
    }

    /// Peak of the pulse on a hit: `base + lowBoost * (1 - hpAfter / maxHp)`.
    public static func hitPulsePeak(hpAfter: Int, maxHp: Int = 100, base: Double = 0.35, lowBoost: Double = 0.25) -> Double {
        min(1, base + lowBoost * missing(hpAfter, maxHp))
    }

    /// Hit-taken haptic intensity: `0.6 + 0.4 * (1 - hpAfter / maxHp)`.
    public static func hitHapticIntensity(hpAfter: Int, maxHp: Int = 100) -> Double {
        0.6 + 0.4 * missing(hpAfter, maxHp)
    }
}
