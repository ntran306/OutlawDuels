import Foundation

/// Keeps the crosshair up through short hand dropouts (docs/AIM_AND_VISUALS.md §4.4): a
/// blurred or half-hidden hand often goes missing for a frame or two, and a crosshair that
/// blinks off reads as the game losing the finger. Shots still need a real hand frame.
public struct AimCoast: Sendable, Equatable {
    public struct Held: Sendable, Equatable {
        public var aim: Vec2
        public var fingertip: Vec2?
        /// Time of the hand frame these came from.
        public var timeSec: Double
    }

    /// How long to hold after the last hand frame; 0 = off. `Tuning.aimCoastMs`.
    public var holdSec: Double
    public private(set) var last: Held?

    public init(holdSec: Double = 0.25) {
        self.holdSec = holdSec
    }

    /// A hand frame: remembers its crosshair, or forgets it when the frame had none.
    public mutating func seen(aim: Vec2?, fingertip: Vec2?, timeSec: Double) {
        last = aim.map { Held(aim: $0, fingertip: fingertip, timeSec: timeSec) }
    }

    /// A frame without a hand: what to keep showing, or nil once the hold ran out.
    public func hold(nowSec: Double) -> Held? {
        guard holdSec > 0, let last, nowSec - last.timeSec <= holdSec else { return nil }
        return last
    }

    public mutating func reset() {
        last = nil
    }
}

/// Measures hand dropouts (§4.4) for the log: how long the hand was missing each time it came
/// back, and how many dropouts of at least `minGapSec` there were.
public struct HandGapMeter: Sendable, Equatable {
    /// Shorter gaps are normal frame spacing (15 Hz = 67 ms), not dropouts.
    public var minGapSec: Double
    /// Longer gaps are the hand leaving the picture, not a dropout.
    public var maxGapSec: Double
    public private(set) var count = 0
    private var lastSeenSec: Double?

    public init(minGapSec: Double = 0.08, maxGapSec: Double = 1.0) {
        self.minGapSec = minGapSec
        self.maxGapSec = maxGapSec
    }

    /// One tracker result. Returns the dropout's length when a hand comes back after one.
    public mutating func update(handSeen: Bool, nowSec: Double) -> Double? {
        guard handSeen else { return nil }
        defer { lastSeenSec = nowSec }
        guard let last = lastSeenSec else { return nil }
        let gap = nowSec - last
        guard gap >= minGapSec, gap <= maxGapSec else { return nil }
        count += 1
        return gap
    }

    /// Returns the dropouts counted since the last call and starts counting again.
    public mutating func takeCount() -> Int {
        defer { count = 0 }
        return count
    }
}
