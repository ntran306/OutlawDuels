import Foundation

/// Constants of the network and the match host, with the plan's values. Values that are
/// also live-tunable come from `Tuning`, so there is one source for each number.
/// Units are in the names: Ms milliseconds, Sec seconds, Pct percent.
public struct NetConfig: Sendable, Equatable {
    // §1B.8
    public var maxPlayers: Int = 10

    // §1B.9 shot validity: accepted when `now - shot.serverTimeMs` is in this range.
    public var shotMinAgeMs: Int = -50
    /// 250 ms lookback + 350 ms network.
    public var shotMaxAgeMs: Int = 600
    /// How many of a shooter's last shot ids are remembered.
    public var dedupeDepth: Int = 64
    /// How far back a player's life states are kept: past `shotMaxAgeMs` (§8 keeps 1.0 s).
    public var lifeHistoryMs: Int = 1000

    // §1B.9 state repair, §10.1
    public var rosterResendSec: Double = 1.0
    public var matchStateResendSec: Double = 1.0

    // §10.3, §10.4
    public var killcamSec: Double = 5.0
    public var respawnWaitSec: Double
    public var spawnProtectSec: Double
    /// Tracking `limited` this long means UNTRACKED; `none` means it at once.
    public var trackingLostSec: Double = 1.0
    /// Tracking `normal` this long ends UNTRACKED.
    public var trackingBackSec: Double = 0.5
    /// DISCONNECTED longer than this frees the slot.
    public var slotKeepSec: Double = 30
    /// A client is silent after this long without a pose (COUNTDOWN, STANDOFF, LIVE)...
    public var poseSilentSec: Double = 3.0
    /// ...or without any message (LOBBY, SYNC).
    public var lobbySilentSec: Double = 15
    /// §10.4 pose sanity check: a pose farther than this from the shared frame's origin (the
    /// host phone where it scanned) is not taken. A room is far smaller (T).
    public var poseMaxRadiusM: Float = 20

    // §10.7 the client's side of a connection
    /// Without a welcome this long after `join`, the host is unreachable. Long enough for the
    /// player to read and answer iOS's question about the local network (§10.8).
    public var joinTimeoutSec: Double = 20
    /// An attempt without an answer is given up for a new one after this long.
    public var joinAttemptSec: Double = 3.0
    /// Joining this long is worth a word of advice.
    public var joinSlowSec: Double = 4.0
    public var joinRedialSec: Double = 1.0
    public var hostSilentSec: Double = 3.0
    /// With `hostSilentSec` about 23 s, less than `slotKeepSec`.
    public var reconnectAttempts: Int = 10
    public var reconnectIntervalSec: Double = 2.0

    // §10.1 pose stream, both directions
    public var poseIntervalSec: Double = 0.050
    /// §1B.9 health flicker: how long a hit outranks a roster that says more health.
    public var healthHoldSec: Double = 0.300

    // §8 the shooter's hit test and the host's looser repeat of it
    public var hitSphereRadiusM: Float
    public var headBackOffsetM: Float
    public var hostCheckRadiusM: Float
    public var shotLimits: ShotLimits

    // §5 clock sync
    public var clockBurstPings: Int = 8
    public var clockBurstIntervalSec: Double = 0.100
    /// Wait after the last ping of the burst for late pongs. Not in the plan (T).
    public var clockBurstTimeoutSec: Double = 0.5
    public var clockRefreshSec: Double = 5.0
    /// Joined, but no ping answered for this long: UDP does not get through (§10.8).
    public var datagramTrialSec: Double = 2.0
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
        respawnWaitSec = t.respawnWaitS
        spawnProtectSec = t.spawnProtectS
        hitSphereRadiusM = Float(t.hitSphereRadiusM)
        headBackOffsetM = Float(t.headBackOffsetM)
        hostCheckRadiusM = Float(t.hostCheckRadiusM)
        var limits = ShotLimits()
        limits.minRangeM = Float(t.minRangeM)
        limits.maxRangeM = Float(t.maxRangeM)
        limits.muzzleDistM = Float(t.muzzleDistM)
        shotLimits = limits
    }

    /// Centre of the sphere that covers a player's phone and head (§8).
    public func headCentre(_ phone: Pose) -> Vec3 { phone.position - phone.forward * headBackOffsetM }

    /// Damage before resistance: the gun's constant (§1A.3), the bow's `50 + 50 * power` (§9.3).
    public func baseDamage(weapon: WeaponKind, power: Float) -> Double {
        switch weapon {
        case .fingerGun: gunBaseDamage
        case .bow: bowBaseDamage + bowPowerDamage * Double(min(max(power, 0), 1))
        }
    }
}
