import Foundation

/// A whole duel on one phone (PLAN.md §1B.4): host, the player, a bot and its director over a
/// simulated network. The app calls `tick` every frame, passes shots in and draws what it
/// reads here. Everything runs on one clock that stops while the duel is paused.
///
/// The shared frame is the phone's own AR frame: there is nobody else to agree with.
public final class BotDuel: DuelRun {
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

    // MARK: `DuelRun`

    public var clock: any TimeSource { time }
    public var isPaused: Bool { time.isPaused }
    public var toShared: FrameAlignment? { .identity }
    public var opponentId: UInt8? { bot.client.playerId }
    public var opponentIsAiming: Bool { bot.isAiming }
    public var timeLimitSec: Double { tuning.duelTimeLimitS }

    private func handle(_ event: ClientEvent) {
        if case .hit(let hit) = event, hit.killed {
            if hit.targetId == me.playerId {
                director.playerDied()
            } else {
                director.botDied()
            }
            bot.skill = BotSkill(level: director.skill, tuning: tuning)
        }
        onEvent?(event)
    }
}
