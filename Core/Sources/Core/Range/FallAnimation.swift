import Foundation

/// Targets falling when shot (docs/AIM_AND_VISUALS.md §8): keyframed tips about the target's
/// hinge, the same on every phone. A clip gives the target's tip at a time since it started.
///
/// Angles are in the target's own frame (front +Z toward the shooter, +Y up, +X to the
/// shooter's right): `backRad` > 0 tips the top away from the shooter, `sideRad` > 0 tips it
/// toward the shooter's right.
public enum FallClip: UInt8, Sendable, Equatable, CaseIterable {
    /// A hit that does not knock it down: a damped shake back and forth.
    case wobble
    /// Down on its back, two small bounces.
    case fallBack
    case fallLeft
    case fallRight
    /// Back up from where it lay, with a small overshoot.
    case rise
}

public struct FallPose: Sendable, Equatable {
    public var backRad: Float
    public var sideRad: Float

    public init(backRad: Float = 0, sideRad: Float = 0) {
        self.backRad = backRad
        self.sideRad = sideRad
    }

    public static let upright = FallPose()
}

public enum FallAnimation {
    /// Lying down: 90 degrees.
    public static let downRad = Float.pi / 2
    /// Time to hit the ground; the rest of a fall is bounces.
    public static let dropSec = 0.35
    /// A hit this far off centre (in half-widths of the target) falls to that side.
    public static let sideThreshold: Float = 0.33

    /// Seconds each clip runs; after that its last pose holds.
    public static func duration(_ clip: FallClip) -> Double {
        switch clip {
        case .wobble: 0.6
        case .fallBack, .fallLeft, .fallRight: 0.7
        case .rise: 0.5
        }
    }

    /// `hitX`: where the hit landed across the target, in half-widths (-1 left ... +1 right,
    /// seen from the shooter). A hit that does not knock it down wobbles.
    public static func pick(hitX: Float, knocksDown: Bool) -> FallClip {
        guard knocksDown else { return .wobble }
        if hitX > sideThreshold { return .fallRight }
        if hitX < -sideThreshold { return .fallLeft }
        return .fallBack
    }

    /// The pose `t` seconds into `clip`. `from` is where a rise starts (the pose a fall ended in).
    public static func pose(_ clip: FallClip, at t: Double, from: FallPose = FallPose(backRad: downRad)) -> FallPose {
        let time = max(0, min(t, duration(clip)))
        switch clip {
        case .wobble:
            // 0.20 rad, 2.5 swings a second, dying away by a factor e every 0.2 s.
            let angle = 0.20 * exp(-5 * time) * sin(2 * Double.pi * 2.5 * time)
            return FallPose(backRad: Float(angle))
        case .fallBack:
            return FallPose(backRad: fallAngle(time))
        case .fallLeft:
            return FallPose(sideRad: -fallAngle(time))
        case .fallRight:
            return FallPose(sideRad: fallAngle(time))
        case .rise:
            let f = Float(1 - easeOutBack(time / duration(.rise)))
            return FallPose(backRad: from.backRad * f, sideRad: from.sideRad * f)
        }
    }

    /// 0 -> 90 degrees with gravity's ease-in over `dropSec`, then bounces of 0.15 rad dying away.
    static func fallAngle(_ t: Double) -> Float {
        if t < dropSec {
            let f = t / dropSec
            return downRad * Float(f * f)
        }
        let after = t - dropSec
        let bounce = 0.15 * exp(-8 * after) * abs(sin(2 * Double.pi * 3 * after))
        return downRad - Float(bounce)
    }

    /// Overshoots by about 10 % near the end, then settles at 1.
    static func easeOutBack(_ x: Double) -> Double {
        let c1 = 1.70158
        let c3 = c1 + 1
        let u = min(1, max(0, x)) - 1
        return 1 + c3 * u * u * u + c1 * u * u
    }
}
