import Foundation

/// Constants of the network and the match host, with the plan's values. Values that are
/// also live-tunable come from `Tuning`, so there is one source for each number.
/// Units are in the names: Ms milliseconds, Sec seconds, Pct percent.
public struct NetConfig: Sendable, Equatable {
    // §1B.8
    public var maxPlayers: Int = 10

    // §1B.9 shot validity: accepted when `now - shot.serverTimeMs` is in this range.
    public var shotMinAgeMs: Int = -50
    public var shotMaxAgeMs: Int = 400
    /// How many of a shooter's last shot ids are remembered.
    public var dedupeDepth: Int = 64
    /// How far back a player's life states are kept: past `shotMaxAgeMs` (§8 keeps 1.0 s).
    public var lifeHistoryMs: Int = 1000

    // §1B.9 state repair, §10.1
    public var rosterResendSec: Double = 1.0
    public var matchStateResendSec: Double = 1.0

    // §10.3, §10.4
    public var killcamSec: Double = 5.0
    /// DISCONNECTED longer than this frees the slot.
    public var slotKeepSec: Double = 30

    // §5 clock sync
    public var clockBurstPings: Int = 8
    public var clockBurstIntervalSec: Double = 0.100
    /// Wait after the last ping of the burst for late pongs. Not in the plan (T).
    public var clockBurstTimeoutSec: Double = 0.5
    public var clockRefreshSec: Double = 5.0
    public var clockMaxSlewSec: Double = 0.002

    // From `Tuning`: §1A.3, §7.3, §9.3
    public var maxHp: Int
    public var resistFloor: Double
    public var gunBaseDamage: Double
    public var minRefireMs: Int
    public var bowBaseDamage: Double = 50
    public var bowPowerDamage: Double = 50

    public init(tuning t: Tuning = Tuning()) {
        maxHp = min(100, max(1, Int(t.maxHp)))   // the wire carries hp as 0...100
        resistFloor = t.resistFloor
        gunBaseDamage = t.gunBaseDamage
        minRefireMs = Int(t.gunMinRefireMs)
    }

    /// Damage before resistance: the gun's constant (§1A.3), the bow's `50 + 50 * power` (§9.3).
    public func baseDamage(weapon: WeaponKind, power: Float) -> Double {
        switch weapon {
        case .fingerGun: gunBaseDamage
        case .bow: bowBaseDamage + bowPowerDamage * Double(min(max(power, 0), 1))
        }
    }
}
