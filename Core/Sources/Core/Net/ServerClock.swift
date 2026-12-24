import Foundation

/// Seconds of uptime on this device (`ProcessInfo.systemUptime`, §5). Injected, so tests run
/// on a `ManualTime` and never sleep.
public protocol TimeSource: AnyObject {
    var nowSec: Double { get }
}

public final class SystemTime: TimeSource {
    public init() {}
    #if os(Windows)
    // `systemUptime` moves in steps of 16 ms there, too coarse for a host's clock.
    private static let start = (clock: SuspendingClock().now, uptime: ProcessInfo.processInfo.systemUptime)
    public var nowSec: Double {
        let start = Self.start
        let gone = start.clock.duration(to: SuspendingClock().now).components
        return start.uptime + Double(gone.seconds) + Double(gone.attoseconds) * 1e-18
    }
    #else
    /// The clock of `ARFrame.timestamp`.
    public var nowSec: Double { ProcessInfo.processInfo.systemUptime }
    #endif
}

/// Time that moves only when told to.
public final class ManualTime: TimeSource {
    public private(set) var nowSec: Double

    public init(_ startSec: Double = 0) { nowSec = startSec }
    public func advance(by seconds: Double) { nowSec += max(0, seconds) }
}

/// Another clock that can be stopped: everything that runs on it stands still while the game
/// is paused, and no time has passed for it afterwards.
public final class PausableTime: TimeSource {
    private let base: any TimeSource
    private var behindSec = 0.0
    private var pausedAt: Double?

    public init(_ base: any TimeSource) { self.base = base }

    public var isPaused: Bool { pausedAt != nil }
    public var nowSec: Double { fromBase(pausedAt ?? base.nowSec) }

    /// A time of the base clock, e.g. a camera frame's timestamp, on this one.
    public func fromBase(_ seconds: Double) -> Double { seconds - behindSec }

    public func pause() { pausedAt = pausedAt ?? base.nowSec }

    public func resume() {
        guard let since = pausedAt else { return }
        pausedAt = nil
        skip(base.nowSec - since)
    }

    /// Makes `seconds` that have passed not count, e.g. while the app was in the background.
    public func skip(_ seconds: Double) { behindSec += max(0, seconds) }
}

/// `serverTimeMs`: host uptime in milliseconds as `UInt32`, wrapping after 49.7 days (§5).
public enum ServerTime {
    /// 0 for a time that is not finite or beyond +/- 1e12 s.
    public static func ms(fromSec seconds: Double) -> UInt32 {
        guard abs(seconds) < 1e12 else { return 0 }
        return UInt32(truncatingIfNeeded: Int64((seconds * 1000).rounded()))
    }

    /// `a - b` across the wrap; right while they are less than 24.8 days apart.
    public static func difference(_ a: UInt32, _ b: UInt32) -> Int {
        Int(Int32(truncatingIfNeeded: a &- b))
    }
}

/// A client's estimate of `serverTime = localUptime + offset` (§5). On join a burst of 8 pings
/// 100 ms apart, whose median offset is used; then one ping every 5 s, each moving the offset
/// by at most 2 ms. The host needs none: its offset is 0.
///
/// Call `poll(nowSec:)` every frame and send a `ClockPingMsg` when it returns a time. Pings go
/// over UDP, so some may be lost: the burst ends when all 8 are answered or 0.5 s after the
/// last one, with the answers it has; with none, it starts over.
public struct ServerClock: Sendable {
    private let config: NetConfig
    private var outstanding: [Double] = []     // t0 of unanswered pings
    private var burstOffsets: [Double] = []
    private var burstSent = 0
    private var nextPingSec: Double?
    private var lastPingSec = 0.0

    /// The newest round trip; nil before the first answer.
    public private(set) var roundTripSec: Double?
    /// nil until the first burst is done.
    public private(set) var offsetSec: Double?

    public init(config: NetConfig = NetConfig()) {
        self.config = config
    }

    public var isSynced: Bool { offsetSec != nil }

    /// The `t0` of a ping to send now, or nil.
    public mutating func poll(nowSec: Double) -> Double? {
        if offsetSec == nil, burstSent >= config.clockBurstPings {
            guard nowSec - lastPingSec >= config.clockBurstTimeoutSec else { return nil }
            finishBurst(nowSec: nowSec)
            if offsetSec != nil { return nil }
        }
        if let nextPingSec, nowSec < nextPingSec { return nil }

        if offsetSec == nil {
            burstSent += 1
            nextPingSec = nowSec + config.clockBurstIntervalSec
        } else {
            outstanding.removeAll()
            nextPingSec = nowSec + config.clockRefreshSec
        }
        lastPingSec = nowSec
        outstanding.append(nowSec)
        return nowSec
    }

    /// Ignores a pong that answers no outstanding ping (a duplicate, or from before a reset).
    public mutating func receive(_ pong: ClockPongMsg, nowSec: Double) {
        guard let index = outstanding.firstIndex(of: pong.t0), nowSec >= pong.t0,
              abs(pong.serverTimeSec) < 1e12
        else { return }
        outstanding.remove(at: index)
        roundTripSec = nowSec - pong.t0
        let offset = pong.serverTimeSec - (pong.t0 + (nowSec - pong.t0) / 2)
        if let current = offsetSec {
            let limit = config.clockMaxSlewSec
            offsetSec = current + min(max(offset - current, -limit), limit)
        } else {
            burstOffsets.append(offset)
            if burstOffsets.count == config.clockBurstPings { finishBurst(nowSec: nowSec) }
        }
    }

    private mutating func finishBurst(nowSec: Double) {
        if !burstOffsets.isEmpty {
            let sorted = burstOffsets.sorted()
            let mid = sorted.count / 2
            offsetSec = sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
            nextPingSec = nowSec + config.clockRefreshSec
        } else {
            nextPingSec = nil
        }
        outstanding.removeAll()
        burstOffsets.removeAll()
        burstSent = 0
    }

    public func serverTimeSec(localSec: Double) -> Double? {
        offsetSec.map { localSec + $0 }
    }

    public func serverTimeMs(localSec: Double) -> UInt32? {
        serverTimeSec(localSec: localSec).map(ServerTime.ms(fromSec:))
    }

    /// For a new connection, whose host may be another device.
    public mutating func reset() {
        self = ServerClock(config: config)
    }
}
