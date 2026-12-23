import Foundation

/// Live hints of docs/FEEL.md §5: one short line telling a stuck player what to do next.
///
/// | Priority | Hint | Condition | Held for | Followed when |
/// |---|---|---|---|---|
/// | 1 | `.reload` | magazine empty | 1.5 s | the magazine refills |
/// | 2 | `.showHand` | no hand seen | 3.0 s | a hand is seen |
/// | 3 | `.makeGun` | hand seen, gun state none | 4.0 s | the gun cocks |
/// | 4 | `.dropThumb` | cocked, no shot | 6.0 s | a shot leaves |
///
/// A hint disappears 0.5 s after its condition ends. Followed twice, it is not shown again.
public enum GunHint: UInt8, Sendable, Equatable, CaseIterable {
    case reload, showHand, makeGun, dropThumb

    var holdSec: Double {
        switch self {
        case .reload: return 1.5
        case .showHand: return 3.0
        case .makeGun: return 4.0
        case .dropThumb: return 6.0
        }
    }
}

public struct HintEngine: Sendable {
    public static let lingerSec = 0.5
    public static let timesToLearn = 2

    public private(set) var shown: GunHint?
    private var condition: GunHint?
    private var conditionSince = 0.0
    private var clearedAt: Double?
    private var followed: [GunHint: Int] = [:]
    private var lastShots = 0

    public init() {}

    /// Forgets the running timers but not what the player has learned. Call when play
    /// starts, or resumes after a pause.
    public mutating func restart(shots: Int) {
        shown = nil
        condition = nil
        clearedAt = nil
        lastShots = shots
    }

    /// Call once per tracker frame while weapons are live. `shots` is a running total.
    public mutating func update(
        nowSec: Double, handVisible: Bool, state: GunState, rounds: Int, shots: Int
    ) -> GunHint? {
        let fired = shots != lastShots
        lastShots = shots

        let current: GunHint?
        if rounds == 0 {
            current = .reload
        } else if !handVisible {
            current = .showHand
        } else if state == .none {
            current = .makeGun
        } else if state == .cocked {
            current = .dropThumb
        } else {
            current = nil
        }

        // A shot restarts the wait even though the gun may already be cocked again.
        if current != condition || fired {
            condition = current
            conditionSince = nowSec
        }

        if let hint = shown {
            if wasFollowed(hint, handVisible: handVisible, state: state, rounds: rounds, fired: fired), clearedAt == nil {
                followed[hint, default: 0] += 1
                clearedAt = nowSec
            } else if current != hint, clearedAt == nil {
                clearedAt = nowSec
            }
            if let clearedAt, nowSec - clearedAt >= Self.lingerSec {
                shown = nil
                self.clearedAt = nil
            }
        }

        if shown == nil, let hint = condition, followed[hint, default: 0] < Self.timesToLearn,
           nowSec - conditionSince >= hint.holdSec {
            shown = hint
        }
        return shown
    }

    private func wasFollowed(_ hint: GunHint, handVisible: Bool, state: GunState, rounds: Int, fired: Bool) -> Bool {
        switch hint {
        case .reload: return rounds > 0
        case .showHand: return handVisible
        case .makeGun: return state != .none
        case .dropThumb: return fired
        }
    }
}
