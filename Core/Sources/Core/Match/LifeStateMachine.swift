import Foundation

/// One player's life state on the host (PLAN.md §10.3).
///
/// ALIVE, DEAD_KILLCAM, RESPAWNING and PROTECTED form a cycle with timers. UNTRACKED and
/// DISCONNECTED lie over it: they decide what everyone sees while the timers run on
/// underneath, so a player comes back into the state the clock has reached.
///
/// Times are host milliseconds. Call `update` at least every 100 ms.
public struct LifeStateMachine: Sendable, Equatable {
    public struct Timings: Sendable, Equatable {
        public var killcamMs: Int64
        public var respawnWaitMs: Int64
        public var spawnProtectMs: Int64
        public var trackingLostMs: Int64
        public var trackingBackMs: Int64

        public init(config: NetConfig) {
            func ms(_ seconds: Double) -> Int64 { Int64((max(0, seconds) * 1000).rounded()) }
            killcamMs = ms(config.killcamSec)
            respawnWaitMs = ms(config.respawnWaitSec)
            spawnProtectMs = ms(config.spawnProtectSec)
            trackingLostMs = ms(config.trackingLostSec)
            trackingBackMs = ms(config.trackingBackSec)
        }
    }

    public let timings: Timings
    /// The state of the cycle, whatever lies over it.
    public private(set) var life = LifeState.alive
    public private(set) var isUntracked = false
    public private(set) var isDisconnected = false
    private var lifeSinceMs: Int64
    private var overlaySinceMs: Int64
    /// Since when tracking has been bad, or good again, without a break.
    private var badSinceMs: Int64?
    private var goodSinceMs: Int64?

    public init(timings: Timings, atMs now: Int64) {
        self.timings = timings
        lifeSinceMs = now
        overlaySinceMs = now
    }

    /// What everyone sees.
    public var state: LifeState {
        if isDisconnected { return .disconnected }
        return isUntracked ? .untracked : life
    }

    /// When `state` began.
    public var stateSinceMs: Int64 { isDisconnected || isUntracked ? overlaySinceMs : lifeSinceMs }

    /// How long `state` lasts by its timer; 0 = no timer.
    public var stateDurationMs: Int64 { isDisconnected || isUntracked ? 0 : duration(of: life) }

    private func duration(of life: LifeState) -> Int64 {
        switch life {
        case .deadKillcam: timings.killcamMs
        case .respawning: timings.respawnWaitMs
        case .protected: timings.spawnProtectMs
        default: 0
        }
    }

    /// | From | To | Condition |
    /// |---|---|---|
    /// | DEAD_KILLCAM | RESPAWNING | `killcamMs` passed |
    /// | RESPAWNING | PROTECTED | `respawnWaitMs` passed |
    /// | PROTECTED | ALIVE | `spawnProtectMs` passed |
    /// | any | UNTRACKED | tracking limited for more than `trackingLostMs` |
    /// | UNTRACKED | the cycle's state | tracking normal for `trackingBackMs` |
    ///
    /// Each state starts where the one before it ended, so late calls add no time.
    public mutating func update(atMs now: Int64) {
        while life != .alive {
            let end = lifeSinceMs + duration(of: life)
            guard now >= end else { break }
            switch life {
            case .deadKillcam: life = .respawning
            case .respawning: life = .protected
            default: life = .alive
            }
            lifeSinceMs = end
        }
        if !isUntracked, let bad = badSinceMs, now - bad > timings.trackingLostMs { setUntracked(true, now) }
        if isUntracked, let good = goodSinceMs, now - good >= timings.trackingBackMs { setUntracked(false, now) }
    }

    /// HP reached 0.
    public mutating func kill(atMs now: Int64) {
        set(.deadKillcam, atMs: now)
    }

    /// Firing gives the protection up.
    public mutating func fired(atMs now: Int64) {
        if life == .protected { set(.alive, atMs: now) }
    }

    /// The tracking quality of a pose that just arrived.
    public mutating func tracking(_ quality: TrackingQuality, atMs now: Int64) {
        if quality == .normal {
            badSinceMs = nil
            goodSinceMs = goodSinceMs ?? now
        } else {
            goodSinceMs = nil
            badSinceMs = badSinceMs ?? now
            if quality == .none { setUntracked(true, now) }
        }
        update(atMs: now)
    }

    public mutating func disconnect(atMs now: Int64) {
        guard !isDisconnected else { return }
        isDisconnected = true
        overlaySinceMs = now
    }

    /// Back within the 30 s: to RESPAWNING in a running round, to ALIVE before one (§10.4).
    public mutating func reconnect(inRound: Bool, atMs now: Int64) {
        isDisconnected = false
        isUntracked = false
        badSinceMs = nil
        goodSinceMs = nil
        set(inRound ? .respawning : .alive, atMs: now)
    }

    /// A new round: everyone alive. Tracking and connection stay as they are.
    public mutating func newRound(atMs now: Int64) {
        set(.alive, atMs: now)
    }

    /// Any state at once; for tests and debugging.
    mutating func force(_ state: LifeState, atMs now: Int64) {
        isDisconnected = state == .disconnected
        isUntracked = state == .untracked
        badSinceMs = nil
        goodSinceMs = nil
        overlaySinceMs = now
        if !isDisconnected, !isUntracked { set(state, atMs: now) }
    }

    private mutating func set(_ state: LifeState, atMs now: Int64) {
        life = state
        lifeSinceMs = now
    }

    private mutating func setUntracked(_ value: Bool, _ now: Int64) {
        guard isUntracked != value else { return }
        isUntracked = value
        if !isDisconnected { overlaySinceMs = now }
    }
}
