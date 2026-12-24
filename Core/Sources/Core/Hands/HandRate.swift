/// `ProcessInfo.ThermalState`, for `Core`.
public enum Heat: Int, Sendable, CaseIterable {
    case nominal, fair, serious, critical
}

/// How often to look for the hand (PLAN.md §1B.5): often only while it matters.
public enum HandRate {
    /// Without a hand for this long, nobody is about to shoot.
    public static let searchAfterSec = 1.0

    /// Per second. `full`: `Tuning.handFullRateWhenArmed`.
    public static func hz(gunIsUp: Bool, sinceHandSec: Double, heat: Heat, full: Bool) -> Double {
        let wanted: Double = gunIsUp && full ? 60 : sinceHandSec <= searchAfterSec || gunIsUp ? 30 : 15
        switch heat {
        case .nominal, .fair: return wanted
        case .serious: return min(wanted, 20)
        case .critical: return min(wanted, 15)
        }
    }
}
