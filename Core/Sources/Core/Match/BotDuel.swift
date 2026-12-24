import Foundation

/// A whole duel on one phone (PLAN.md §1B.4): host, the player, a bot and its director over a
/// simulated network. The app calls `tick` every frame, passes shots in and draws what it
/// reads here. Everything runs on one clock that stops while the duel is paused.
///
/// The shared frame is the phone's own AR frame: there is nobody else to agree with.
public final class BotDuel {
    /// A longer pause between two ticks is a stall (the app was in the background, say) and
    /// does not count as time in the duel.
    private static let maxTickGapSec = 0.25

    public let time: PausableTime
    public let host: MatchHost
    public let me: MatchClient
    public let bot: BotPlayer
    public private(set) var director: BotDirector
    /// Everything `me` hears.
    public var onEvent: ((ClientEvent) -> Void)?

    // This round's numbers for the results screen.
    public private(set) var shots = 0
    public private(set) var hits = 0

    private let net: LoopbackNetwork
    private let useCount: Bool
    private let tuning: Tuning
    private var lastTickSec: Double
    private var wantsStart = true
    private var lastPose: Pose?

    /// `player`: where the phone is and how it looks at the start; the bot stands in front.
    /// `useCount`: the 3-2-1 count. A rematch is a new `BotDuel` with the old one's skill.
    public init(uptime: any TimeSource, player: Pose, useCount: Bool, skill: Double? = nil, tuning t: Tuning = Tuning(), seed: UInt64) {
        let clock = PausableTime(uptime)
        time = clock
        tuning = t
        self.useCount = useCount
        director = BotDirector(skill: skill, tuning: t)
        lastTickSec = clock.nowSec
        let net = LoopbackNetwork(config: LoopbackConfig(tuning: t), time: clock, seed: seed)
        self.net = net
        var config = NetConfig(tuning: t)
        config.killcamSec = t.botKillcamS
        var rules = MatchRules.duel(tuning: t)
        rules.scoreboardSec = 0         // the results stay until the player taps
        let matchId: UInt32 = 1
        host = MatchHost(
            matchId: matchId, transport: net.host, time: clock, config: config, rules: rules,
            poseConfig: PoseHistoryConfig(tuning: t))
        // Both live on the host's phone, so their clock is the host's.
        func client(_ name: String) -> MatchClient {
            MatchClient(
                transport: net.connect(), time: clock, matchId: matchId, playerGuid: UUID(), name: name,
                sharesHostClock: true, tuning: t)
        }
        me = client("YOU")
        let yaw = player.forward.yaw
        let ahead = Vec3(0, 0, -1).rotatedY(yaw)
        bot = BotPlayer(
            client: client("BOT"),
            path: .strafe(
                centre: player.position + ahead * Float(t.botDistanceM), facingYawRad: yaw,
                halfWidthM: Float(t.botStrafeHalfM)),
            facing: -ahead, skill: BotSkill(level: director.skill, tuning: t), time: clock, tuning: t, seed: seed &+ 1)
        me.onEvent = { [weak self] event in self?.handle(event) }
        me.setPose(player)
        me.join()
        bot.client.join()
    }

    /// `pose`: the phone in its AR frame. Call every frame while not paused.
    public func tick(pose: Pose, tracking: TrackingQuality, isAiming: Bool) {
        guard !time.isPaused else { return }
        let gap = time.nowSec - lastTickSec
        if gap > Self.maxTickGapSec { time.skip(gap - Self.maxTickGapSec) }
        lastTickSec = time.nowSec

        lastPose = pose
        me.setPose(pose, tracking: tracking, isAiming: isAiming)
        net.poll()
        startIfReady()
        me.tick()
        bot.tick()
        host.tick()
    }

    private func startIfReady() {
        guard wantsStart, let myId = me.playerId, let botId = bot.client.playerId else { return }
        host.setVote(wantsCount: useCount, for: myId)
        host.setVote(wantsCount: useCount, for: botId)
        wantsStart = !host.start()
    }

    public func pause() { time.pause() }
    public func resume() { time.resume() }

    /// One shot of the player's, along `ray` in the AR frame, aimed at `uptimeSec` (a time of
    /// the clock given to `init`). nil when a shot does not count now.
    public func shoot(_ ray: Ray, atUptimeSec uptimeSec: Double, surface: SurfaceHit? = nil) -> ShotResult? {
        guard !time.isPaused, let result = me.shoot(ray, atSec: time.fromBase(uptimeSec), surface: surface) else { return nil }
        shots += 1
        if result.kind == .player { hits += 1 }
        return result
    }

    // MARK: For the HUD

    public var myKills: Int { Int(me.me?.kills ?? 0) }
    public var botKills: Int { Int(me.me?.deaths ?? 0) }
    /// Someone has fired or the count is over.
    public var isRunning: Bool { me.phase == .live }

    /// Of the time limit; the full limit until the clock starts.
    public var secondsLeft: Double {
        let limit = tuning.duelTimeLimitS
        guard let state = me.matchState, state.phase == .live, let now = me.serverTimeMs(time.nowSec) else { return limit }
        return min(limit, max(0, limit - Double(ServerTime.difference(now, state.phaseStartMs)) / 1000))
    }

    /// Until the player is back in the fight, while dead.
    public private(set) var respawnAtSec: Double?
    public var respawnInSec: Double { max(0, (respawnAtSec ?? time.nowSec) - time.nowSec) }

    /// nil while the round is on.
    public var result: (won: Bool, isDraw: Bool)? {
        guard host.phase == .end else { return nil }
        return (host.winner != .none && host.winner == me.me?.team, host.winner == .none)
    }

    /// How far to turn to face the bot, radians; positive = to the left. nil while it is down.
    public var turnToBotRad: Float? {
        guard let id = bot.client.playerId, let head = me.headCentre(of: id, atSec: time.nowSec), let pose = lastPose,
              me.player(id)?.lifeState == .alive || me.player(id)?.lifeState == .protected
        else { return nil }
        let turn = (head - pose.position).yaw - pose.forward.yaw
        return turn - 2 * .pi * (turn / (2 * .pi)).rounded()
    }

    /// What the screen flow should be told, by where the duel is rather than by single events,
    /// so nothing is missed during a transition or a pause.
    ///
    /// | Screen | Duel | Event |
    /// |---|---|---|
    /// | match, dead | END | `roundEnded` |
    /// | match | the player is dead or waiting to respawn | `died` |
    /// | dead | the player is back | `respawned` |
    public func flowEvent(on screen: Screen) -> FlowEvent? {
        guard screen == .match || screen == .dead else { return nil }
        if host.phase == .end { return .roundEnded }
        let life = me.playerId.flatMap(host.lifeState)
        let isDown = life == .deadKillcam || life == .respawning
        if screen == .match { return isDown ? .died : nil }
        return isDown ? nil : .respawned
    }

    private func handle(_ event: ClientEvent) {
        if case .hit(let hit) = event, hit.killed {
            if hit.targetId == me.playerId {
                director.playerDied()
                respawnAtSec = time.nowSec + tuning.botKillcamS + tuning.respawnWaitS
            } else {
                director.botDied()
            }
            bot.skill = BotSkill(level: director.skill, tuning: tuning)
        }
        onEvent?(event)
    }
}
