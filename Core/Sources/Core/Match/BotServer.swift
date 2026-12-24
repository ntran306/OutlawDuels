import Foundation

/// A host with a bot and no person: a phone joins it over the network and plays the same duel
/// as against another phone (PLAN.md §10.7). `odhost` runs it on the laptop.
///
/// There is no marker to scan, so the player's own AR frame is the shared one; that allows one
/// player only.
public final class BotServer {
    public let host: MatchHost
    public let bot: BotPlayer
    public private(set) var director: BotDirector
    /// One line for the console about each thing that happens.
    public var onLog: ((String) -> Void)?

    /// From the player's joining to the start: time to put the phone in position.
    private static let startDelaySec = 3.0
    private static let scoreboardSec = 8.0

    private let network: any PolledTransport
    private let local: LoopbackNetwork
    private let time: any TimeSource
    private let tuning: Tuning
    private var startAtSec: Double?
    private var isPlaced = false

    public init(network: any PolledTransport, matchId: UInt32, skill: Double? = nil, time: any TimeSource, tuning t: Tuning = Tuning(), seed: UInt64) {
        self.network = network
        self.time = time
        tuning = t
        director = BotDirector(skill: skill, tuning: t)
        let local = LoopbackNetwork(config: LoopbackConfig(delaySec: 0), time: time, seed: seed)
        self.local = local
        host = MatchHost(
            matchId: matchId, transport: MergedTransport(remote: network, local: local.host), time: time,
            config: MatchSession.config(t), rules: MatchSession.rules(t), poseConfig: PoseHistoryConfig(tuning: t),
            freeFrame: true)
        let client = MatchClient(
            transport: local.connect(), time: time, matchId: matchId, playerGuid: UUID(), name: "BOT",
            sharesHostClock: true, tuning: t)
        bot = BotPlayer(
            client: client, path: .still(Vec3(0, 0, -Float(t.botDistanceM))), facing: Vec3(0, 0, 1),
            skill: BotSkill(level: director.skill, tuning: t), time: time, tuning: t, seed: seed &+ 1)
        client.onEvent = { [weak self] event in self?.handle(event) }
        client.join()
        local.poll()
        local.poll()
        if let id = client.playerId { host.setBot(id) }
    }

    /// Call at least 60 times a second.
    public func tick() {
        network.poll()
        local.poll()
        placeBot()
        bot.tick()
        startWhenReady()
        host.tick()
        local.poll()
    }

    private var player: RosterEntry? {
        host.roster.players.first { !$0.isBot && $0.lifeState != .disconnected }
    }

    /// 3 m in front of the player's first pose in each match.
    private func placeBot() {
        guard let player, host.phase != .lobby else { return isPlaced = false }
        guard !isPlaced, let pose = host.latestPose(of: player.playerId)?.pose else { return }
        isPlaced = true
        let yaw = pose.forward.yaw
        let ahead = Vec3(0, 0, -1).rotatedY(yaw)
        bot.place(
            on: .strafe(
                centre: pose.position + ahead * Float(tuning.botDistanceM), facingYawRad: yaw,
                halfWidthM: Float(tuning.botStrafeHalfM)),
            facing: -ahead)
    }

    /// Nobody is there to tap Start or Again.
    private func startWhenReady() {
        guard host.phase == .lobby || host.phase == .end, player != nil else { return startAtSec = nil }
        let now = time.nowSec
        let due = startAtSec ?? now + (host.phase == .end ? Self.scoreboardSec : Self.startDelaySec)
        startAtSec = due
        if now >= due, host.start() { startAtSec = nil }
    }

    private func handle(_ event: ClientEvent) {
        switch event {
        case .hit(let hit) where hit.killed:
            if hit.targetId == bot.client.playerId { director.botDied() } else { director.playerDied() }
            bot.skill = BotSkill(level: director.skill, tuning: tuning)
            onLog?("player \(hit.targetId) is down; bot level now \(director.level)")
        case .hit(let hit):
            onLog?("player \(hit.shooterId) hit player \(hit.targetId) for \(hit.damage), \(hit.targetHpAfter) left")
        case .phase(let state):
            onLog?("\(state.phase)  \(state.scoreRed) : \(state.scoreBlue)")
        case .life(let life) where life.state == .disconnected || life.state == .untracked:
            onLog?("player \(life.playerId) \(life.state)")
        default:
            break
        }
    }
}
