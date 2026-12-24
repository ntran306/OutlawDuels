import Foundation

/// A duel as the app sees it: against the bot (`BotDuel`) or another phone (`MatchSession`).
/// Everything here is in this phone's own AR frame and on its own clock. The readings come
/// from the client alone, so they are the same on the host's phone and on every other.
public protocol DuelRun: AnyObject {
    var me: MatchClient { get }
    var clock: any TimeSource { get }
    /// Everything `me` hears.
    var onEvent: ((ClientEvent) -> Void)? { get set }
    var shots: Int { get }
    var hits: Int { get }
    /// AR frame -> shared frame; nil until the phones are aligned (PLAN.md §6).
    var toShared: FrameAlignment? { get }
    var opponentId: UInt8? { get }
    var opponentIsAiming: Bool { get }
    var timeLimitSec: Double { get }

    var isPaused: Bool { get }
    /// Stops the clock where that is possible: between people it is not.
    func pause()
    func resume()

    /// `pose`: the phone in its AR frame. Call every frame.
    func tick(pose: Pose, tracking: TrackingQuality, isAiming: Bool)
    /// One shot along `ray` (AR frame), aimed at a time of the system's uptime. nil when a
    /// shot does not count now.
    func shoot(_ ray: Ray, atUptimeSec: Double, surface: SurfaceHit?) -> ShotResult?
    func flowEvent(on screen: Screen) -> FlowEvent?
}

extension DuelRun {
    public var opponent: RosterEntry? { opponentId.flatMap(me.player) }
    public var myKills: Int { Int(me.me?.kills ?? 0) }
    public var opponentKills: Int { Int(opponent?.kills ?? 0) }
    /// Someone has fired or the count is over.
    public var isRunning: Bool { me.phase == .live }

    /// Of the time limit; the full limit until the clock starts.
    public var secondsLeft: Double {
        guard let state = me.matchState, state.phase == .live, let now = me.serverTimeMs(clock.nowSec) else { return timeLimitSec }
        return min(timeLimitSec, max(0, timeLimitSec - Double(ServerTime.difference(now, state.phaseStartMs)) / 1000))
    }

    /// Until the player is back in the fight; 0 when it is not down.
    public var respawnInSec: Double { me.respawnAtSec.map { max(0, $0 - clock.nowSec) } ?? 0 }

    /// nil while the round is on.
    public var result: (won: Bool, isDraw: Bool)? {
        guard let state = me.matchState, state.phase == .end else { return nil }
        return (state.winner != .none && state.winner == me.me?.team, state.winner == .none)
    }

    /// Where the opponent's phone is.
    public var opponentPose: Pose? {
        guard let id = opponentId, let toShared else { return nil }
        return me.pose(of: id, atSec: clock.nowSec).map(toShared.inverse.apply)
    }

    /// A point of a message, in this phone's frame.
    public func local(_ point: Vec3) -> Vec3? { toShared?.inverse.apply(point) }

    /// How far to turn to face the opponent, radians; positive = to the left. nil while it is
    /// down or its place is unknown.
    public func turnToOpponentRad(from pose: Pose) -> Float? {
        guard let there = opponentPose, opponent?.lifeState == .alive || opponent?.lifeState == .protected else { return nil }
        let turn = (me.config.headCentre(there) - pose.position).yaw - pose.forward.yaw
        return turn - 2 * .pi * (turn / (2 * .pi)).rounded()
    }

    /// The part every duel shares. By where the duel is, not by single events, so nothing is
    /// missed during a transition or a pause.
    ///
    /// | Screen | Duel | Event |
    /// |---|---|---|
    /// | match, dead | END | `roundEnded` |
    /// | match | the player is dead or waiting to respawn | `died` |
    /// | dead | the player is back | `respawned` |
    func roundEvent(on screen: Screen) -> FlowEvent? {
        guard screen == .match || screen == .dead else { return nil }
        if me.phase == .end { return .roundEnded }
        let isDown = me.me?.lifeState == .deadKillcam || me.me?.lifeState == .respawning
        if screen == .match { return isDown ? .died : nil }
        return isDown || me.me == nil ? nil : .respawned
    }

    public func flowEvent(on screen: Screen) -> FlowEvent? { roundEvent(on: screen) }
}
