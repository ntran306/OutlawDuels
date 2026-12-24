import Foundation
import Testing
@testable import Core

/// A person in front of a bot, on a clock the test moves at 60 frames a second.
private final class Player {
    let uptime = ManualTime(5000)
    let duel: BotDuel
    var pose = Pose(position: Vec3(0, 1.4, 0), rotation: .identity)
    var events: [ClientEvent] = []
    var rng = SplitMix64(seed: 11)
    /// Called every frame before the duel's own tick.
    var onFrame: (() -> Void)?

    init(useCount: Bool = false, skill: Double = 0.5, tuning: Tuning = Tuning(), seed: UInt64 = 1) {
        duel = BotDuel(uptime: uptime, player: pose, useCount: useCount, skill: skill, tuning: tuning, seed: seed)
        duel.onEvent = { [unowned self] in self.events.append($0) }
    }

    var now: Double { duel.time.nowSec }
    var botId: UInt8 { duel.bot.client.playerId! }
    var hits: [HitMsg] { events.compactMap { if case .hit(let h) = $0 { h } else { nil } } }
    var hitsOnMe: [HitMsg] { hits.filter { $0.targetId == duel.me.playerId } }
    var botShots: [ShotFxMsg] { events.compactMap { if case .shotFx(let s) = $0 { s } else { nil } } }

    func run(_ seconds: Double, until done: () -> Bool = { false }) {
        for _ in 0..<Int((seconds * 60).rounded()) {
            uptime.advance(by: 1.0 / 60)
            onFrame?()
            duel.tick(pose: pose, tracking: .normal, isAiming: false)
            if done() { return }
        }
    }

    /// Aims at the bot's head as it is drawn now, `off` metres beside it.
    @discardableResult
    func shoot(off: Float = 0) -> ShotResult? {
        guard let head = duel.me.headCentre(of: botId, atSec: now) else { return nil }
        let ray = Ray(origin: pose.position, direction: head + Vec3(0, off, 0) - pose.position)
        return duel.shoot(ray, atUptimeSec: uptime.nowSec)
    }

    /// Fires every `interval` seconds and hits with `accuracy`.
    func fight(every interval: Double, accuracy: Double) {
        var next = now + 1
        onFrame = { [unowned self] in
            guard self.now >= next, self.duel.me.mayShoot, !self.duel.me.livingEnemies.isEmpty else { return }
            next = self.now + interval
            self.shoot(off: Double.random(in: 0..<1, using: &self.rng) < accuracy ? 0 : 0.6)
        }
    }
}

@Suite struct BotPathTests {
    @Test func strafeGoesRightThenLeftAtRightAnglesToTheView() {
        let path = BotPath.strafe(centre: Vec3(0, 1, -3), facingYawRad: 0, halfWidthM: 1)
        for (s, x) in [(0, 0), (0.5, 0.5), (1, 1), (2, 0), (3, -1), (3.5, -0.5), (4, 0), (5, 1)] as [(Float, Float)] {
            #expect((path.position(afterM: s) - Vec3(x, 1, -3)).length < 1e-5, "after \(s)")
        }
        let turned = BotPath.strafe(centre: .zero, facingYawRad: .pi / 2, halfWidthM: 1).position(afterM: 1)
        #expect((turned - Vec3(0, 0, -1)).length < 1e-5)
    }

    @Test func squareIsClosedAndCoversItsLength() {
        let path = BotPath.walkSquare(centre: Vec3(1, 1.4, 1), sideM: 2)
        var length: Float = 0
        for i in 0..<800 {
            let step = (path.position(afterM: Float(i + 1) / 100) - path.position(afterM: Float(i) / 100)).length
            #expect(step < 0.0101)
            length += step
        }
        #expect(abs(length - 8) < 0.01)
        #expect((path.position(afterM: 8) - path.position(afterM: 0)).length < 1e-4)
    }
}

@Suite struct BotDirectorTests {
    @Test func skillFollowsTheKillsWithinItsLimits() {
        var d = BotDirector()
        #expect(d.skill == 0.5 && d.level == 6)
        d.botDied()
        #expect(abs(d.skill - 0.6) < 1e-9)
        d.playerDied()
        #expect(abs(d.skill - 0.45) < 1e-9)
        for _ in 0..<9 { d.botDied() }
        #expect(d.skill == 1 && d.level == 10)
        for _ in 0..<9 { d.playerDied() }
        #expect(d.skill == 0 && d.level == 1)
    }

    @Test func skillSetsTheBotOnStraightLines() {
        #expect(BotSkill(level: 0) == BotSkill(intervalSec: 2.4, hitChance: 0.25, telegraphSec: 0.80, speedMs: 0.6))
        let hard = BotSkill(level: 1)
        #expect(abs(hard.intervalSec - 0.9) < 1e-9 && abs(hard.hitChance - 0.70) < 1e-9)
        #expect(abs(BotSkill(level: 0.5).telegraphSec - 0.575) < 1e-9)
        #expect(BotSkill(level: 7) == hard)
    }

    /// A strong player meets a better bot, a weak one an easier bot.
    @Test func theDirectorMovesTowardsThePlayer() {
        let strong = Player(seed: 3)
        strong.fight(every: 0.30, accuracy: 0.9)
        strong.run(200) { strong.duel.result != nil }
        #expect(strong.duel.result?.won == true)
        #expect(strong.duel.director.skill > 0.6)

        let weak = Player(seed: 3)
        weak.fight(every: 2.0, accuracy: 0.2)
        weak.run(200) { weak.duel.result != nil }
        #expect(weak.duel.director.skill < 0.5)
        #expect(weak.duel.opponentKills > weak.duel.myKills)
    }
}

@Suite struct BotDuelTests {
    @Test func theCountHoldsBothBack() {
        let p = Player(useCount: true)
        p.run(2.3)
        #expect(p.duel.me.phase == .countdown)
        #expect(p.shoot() == nil)
        #expect(p.duel.bot.pose.position == Vec3(0, 1.4, -3))
        p.run(0.4)
        #expect(p.duel.me.phase == .live && p.botShots.isEmpty)
        #expect(p.shoot()?.kind == .player)
    }

    /// The player may draw at once; the bot waits 1.5–3.5 s.
    @Test func inAStandoffTheBotDrawsLate() {
        for seed in 1...8 as ClosedRange<UInt64> {
            let p = Player(seed: seed)
            p.run(1.4)
            #expect(p.duel.me.phase == .standoff && p.botShots.isEmpty && p.duel.secondsLeft == 180)
            p.run(2.4)
            #expect(p.duel.isRunning && p.botShots.count >= 1)
            #expect(p.duel.secondsLeft < 180)
        }
    }

    @Test func thePlayersFirstShotOpensTheRound() {
        let p = Player()
        p.run(0.5)
        #expect(p.shoot()?.kind == .player)
        p.run(0.2)
        #expect(p.duel.isRunning && p.duel.me.player(p.botId)?.hp == 90)
        #expect(p.duel.shots == 1 && p.duel.hits == 1)
    }

    /// PLAN.md §17 3a: a bot strafing at 1 m/s 3 m away, >= 8 of 10 well-aimed shots.
    @Test func wellAimedShotsAtAStrafingBotRegister() {
        let p = Player()
        p.duel.bot.skill = BotSkill(intervalSec: 60, hitChance: 0, telegraphSec: 0.1, speedMs: 1.0)
        p.run(1)
        for _ in 0..<10 {
            p.shoot()
            p.run(0.37)
        }
        #expect(p.hits.count { $0.targetId == p.botId } >= 8)
        #expect(p.duel.host.shotRejects[.rayMissesTarget] == nil)
    }

    /// What is drawn is within 0.10 m of the bot's true place, but for the turns.
    @Test func theBotIsDrawnWhereItIs() {
        let p = Player()
        p.duel.bot.skill = BotSkill(intervalSec: 60, hitChance: 0, telegraphSec: 0.1, speedMs: 1.0)
        p.run(1)
        var worst: Float = 0
        for _ in 0..<300 {
            p.run(1.0 / 60)
            let truth = p.duel.bot.pose.position
            guard abs(truth.x) < 0.65, let seen = p.duel.me.pose(of: p.botId, atSec: p.now) else { continue }
            worst = max(worst, (seen.position - truth).length)
        }
        #expect(worst <= 0.10)
    }

    /// PLAN.md §17 3a: ten kill-and-respawn cycles.
    @Test func tenKillAndRespawnCycles() {
        var t = Tuning()
        t.duelKillTarget = 10
        let p = Player(skill: 0, tuning: t)
        p.fight(every: 0.2, accuracy: 1)
        p.run(180) { p.duel.result != nil }
        p.run(0.5)                                                   // the last hit is still on its way
        #expect(p.duel.result?.won == true && p.duel.myKills == 10)
        let states = p.events.compactMap { event -> LifeState? in
            if case .life(let m) = event, m.playerId == p.botId { m.state } else { nil }
        }
        #expect(states.count { $0 == .deadKillcam } == 10)
        #expect(states.count { $0 == .protected } == 9)
    }

    /// With every shot aimed true, one who stands still is hit each time.
    @Test func standingStillGetsHit() {
        let p = Player()
        p.duel.bot.skill = BotSkill(intervalSec: 1, hitChance: 1, telegraphSec: 0.5, speedMs: 1)
        p.run(12)
        #expect(p.botShots.count >= 5)
        #expect(abs(p.hitsOnMe.count - p.botShots.count) <= 1)      // a UDP effect may be lost
        #expect(p.duel.me.me!.hp < 100)
    }

    /// The same bot misses one who steps 0.6 m aside whenever its arm comes up.
    @Test func steppingAsideDodges() {
        let p = Player()
        p.duel.bot.skill = BotSkill(intervalSec: 1, hitChance: 1, telegraphSec: 0.5, speedMs: 1)
        var goal: Float = 0
        var wasAiming = false
        p.onFrame = {
            let aiming = p.duel.bot.isAiming
            if aiming, !wasAiming { goal = goal == 0 ? 0.6 : 0 }
            wasAiming = aiming
            let gap = goal - p.pose.position.x
            p.pose.position.x += max(-2.0 / 60, min(2.0 / 60, gap))      // 2 m/s
        }
        p.run(20)
        #expect(p.botShots.count >= 10)
        #expect(p.hitsOnMe.count <= 1)
    }

    @Test func theMissesOfTheBotPassClose() {
        let p = Player()
        p.duel.bot.skill = BotSkill(intervalSec: 1, hitChance: 0, telegraphSec: 0.4, speedMs: 1)
        p.run(15)
        #expect(p.botShots.count >= 8 && p.hitsOnMe.isEmpty)
        let head = p.duel.me.config.headCentre(p.pose)
        for shot in p.botShots {
            let ray = Ray(origin: shot.origin, direction: shot.end - shot.origin)
            let t = (head - ray.origin).dot(ray.direction)
            let miss = (ray.point(at: t) - head).length
            #expect((0.40...0.95).contains(miss))
            #expect(ray.point(at: t).y > head.y - 0.05)
        }
    }

    @Test func nothingMovesWhilePaused() {
        let p = Player()
        p.fight(every: 0.5, accuracy: 0.5)
        p.run(10)
        let before = (p.duel.host.roster, p.duel.bot.pose, p.duel.secondsLeft, p.events.count)
        p.duel.pause()
        p.run(60)
        #expect(p.shoot() == nil)
        #expect(p.duel.host.roster == before.0 && p.duel.bot.pose == before.1)
        #expect(p.duel.secondsLeft == before.2 && p.events.count == before.3)
        p.duel.resume()
        p.run(1)
        #expect(p.duel.me.phase == .live && p.duel.host.roster.players.allSatisfy { $0.lifeState != .disconnected })
        #expect(abs(before.2 - p.duel.secondsLeft - 1) < 0.05)
    }

    /// The app was away for a minute without a pause: nobody is thrown out.
    @Test func aStallDoesNotCount() {
        let p = Player()
        p.run(5)
        let left = p.duel.secondsLeft
        p.uptime.advance(by: 60)
        p.run(1)
        #expect(p.duel.host.roster.players.allSatisfy { $0.lifeState != .disconnected })
        #expect(left - p.duel.secondsLeft < 1.5)
    }

    @Test func theScreenFollowsTheDuel() {
        var t = Tuning()
        t.duelKillTarget = 2
        let p = Player(tuning: t)
        p.duel.bot.skill = BotSkill(intervalSec: 0.4, hitChance: 1, telegraphSec: 0.2, speedMs: 1)
        p.run(1)
        #expect(p.duel.flowEvent(on: .match) == nil && p.duel.flowEvent(on: .countdown) == nil)
        p.run(60) { p.duel.flowEvent(on: .match) != nil }
        #expect(p.duel.flowEvent(on: .match) == .died && p.duel.flowEvent(on: .dead) == nil)
        p.run(0.1)
        #expect(p.duel.respawnInSec > 4.2 && p.duel.respawnInSec <= 4.5)
        p.run(4.3)
        #expect(p.duel.flowEvent(on: .dead) == nil)
        p.run(0.3)
        #expect(p.duel.flowEvent(on: .dead) == .respawned && p.duel.me.me?.hp == 100)
        p.duel.bot.skill = BotSkill(intervalSec: 0.4, hitChance: 1, telegraphSec: 0.2, speedMs: 1)
        p.run(60) { p.duel.flowEvent(on: .dead) == .roundEnded }
        #expect(p.duel.flowEvent(on: .match) == .roundEnded && p.duel.flowEvent(on: .results) == nil)
        p.run(20)                                                    // the results stay
        #expect(p.duel.result?.won == false && p.duel.result?.isDraw == false && p.duel.opponentKills == 2)
    }

    @Test func itKnowsWhereToTurnForTheBot() throws {
        let p = Player()
        p.duel.bot.skill = BotSkill(intervalSec: 60, hitChance: 0, telegraphSec: 0.1, speedMs: 0)
        p.run(1)
        #expect(abs(try #require(p.duel.turnToOpponentRad(from: p.pose))) < 0.01)
        p.pose.rotation = .axisAngle(Vec3(0, 1, 0), -0.8)                // turned right: the bot is to the left
        p.run(0.1)
        #expect(abs(try #require(p.duel.turnToOpponentRad(from: p.pose)) - 0.8) < 0.02)
    }
}

/// Everyone a bot: the whole multiplayer path with nobody holding a phone.
@Suite struct FullMatchTests {
    /// PLAN.md §17 3a: 5 v 5 to the kill target on a bad network; every phone agrees.
    @Test func tenPlayersFinishATeamDeathmatch() {
        let time = ManualTime(1000)
        var network = LoopbackConfig(delaySec: 0.050, jitterSec: 0.010, loss: 0.05, reorder: 0.05)
        network.retransmitSec = 0.2
        let net = LoopbackNetwork(config: network, time: time, seed: 8)
        var config = NetConfig()
        config.killcamSec = 1
        config.respawnWaitSec = 1
        let host = MatchHost(matchId: 9, transport: net.host, time: time, config: config, rules: .teamDeathmatch())
        // Red and blue join in turn: two rows 4 m apart.
        let bots = (0..<10).map { i in
            let client = MatchClient(transport: net.connect(), time: time, matchId: 9, playerGuid: UUID(), name: "B\(i)")
            let place = Vec3(Float(i / 2) * 1.5, 1.4, i % 2 == 0 ? 0 : -4)
            return BotPlayer(
                client: client, path: .still(place), facing: Vec3(0, 0, i % 2 == 0 ? -1 : 1),
                skill: BotSkill(intervalSec: 0.3, hitChance: 0.8, telegraphSec: 0.1, speedMs: 0), time: time, seed: UInt64(i))
        }
        func run(_ seconds: Double, until done: () -> Bool = { false }) {
            for _ in 0..<Int(seconds * 50) where !done() {
                time.advance(by: 0.02)
                net.poll()
                for bot in bots { bot.tick() }
                host.tick()
            }
        }
        for bot in bots {
            bot.client.join()
            run(0.4)
        }
        run(2)
        #expect(host.roster.players.count == 10)
        #expect(host.start())
        run(300) { host.phase == .end }
        #expect(host.phase == .end && max(host.scoreRed, host.scoreBlue) == 25)
        #expect(host.winner == (host.scoreRed == 25 ? .red : .blue))
        run(5)                                                       // past the last respawn: 1 + 1 + 2 s
        for bot in bots {
            #expect(bot.client.players == host.roster.players)
            #expect(bot.client.matchState?.winner == host.winner && bot.client.phase == .end)
        }
    }
}

/// `MatchClient` fed by hand, one message at a time.
@Suite struct MatchClientTests {
    private final class Wire: Transport {
        var onReceive: ((PeerId, [UInt8], Bool) -> Void)?
        var onPeerClosed: ((PeerId) -> Void)?
        var sent: [NetMessage] = []
        func send(_ frame: [UInt8], to peer: PeerId?, reliable: Bool) {
            if reliable, let m = try? MessageCodec.decode(streamFrame: frame) { sent.append(m) }
            if !reliable, let m = try? MessageCodec.decode(datagram: frame).message { sent.append(m) }
        }
        func disconnect(_ peer: PeerId) {}
        func tcp(_ m: NetMessage) { onReceive?(hostPeer, MessageCodec.streamFrame(m), true) }
        func udp(_ m: NetMessage, _ n: UInt16) { onReceive?(hostPeer, MessageCodec.datagram(m, sequence: n), false) }
    }

    private let time = ManualTime(10)
    private let wire = Wire()

    private func entry(_ id: UInt8, hp: UInt8, _ state: LifeState = .alive) -> RosterEntry {
        RosterEntry(playerId: id, team: id == 0 ? .red : .blue, colorIndex: id, lifeState: state, hp: hp, kills: 0, deaths: 0, weapon: .fingerGun, name: "")
    }

    private func hit(_ shot: UInt16, after hp: UInt8) -> NetMessage {
        .hit(HitMsg(shotId: shot, shooterId: 0, targetId: 1, damage: 10, targetHpAfter: hp, killed: hp == 0, serverTimeMs: 0, hitPoint: .zero))
    }

    private func joined() -> MatchClient {
        let client = MatchClient(transport: wire, time: time, matchId: 1, playerGuid: UUID(), name: "", sharesHostClock: true)
        wire.tcp(.welcome(WelcomeMsg(playerId: 0, team: .red, colorIndex: 0, phase: .live, serverTimeMs: 0, tuningRevision: 0)))
        wire.tcp(.roster(RosterMsg(players: [entry(0, hp: 100), entry(1, hp: 100)])))
        wire.tcp(.matchState(MatchStateMsg(phase: .live, matchId: 1, serverTimeMs: 0, phaseStartMs: 0)))
        return client
    }

    /// §1B.9 "Health flicker".
    @Test func anOlderRosterDoesNotGiveHealthBack() {
        let client = joined()
        wire.udp(hit(0, after: 90), 0)
        #expect(client.player(1)?.hp == 90)
        time.advance(by: 0.1)
        wire.tcp(.roster(RosterMsg(players: [entry(0, hp: 100), entry(1, hp: 100)])))   // sent before the hit
        #expect(client.player(1)?.hp == 90)
        time.advance(by: 0.21)
        wire.tcp(.roster(RosterMsg(players: [entry(0, hp: 100), entry(1, hp: 100)])))
        #expect(client.player(1)?.hp == 100)                                            // the roster wins again
    }

    @Test func swappedHitsKeepTheLowerHealthAndCopiesAreDropped() {
        let client = joined()
        var heard = 0
        client.onEvent = { if case .hit = $0 { heard += 1 } }
        wire.udp(hit(1, after: 80), 1)
        wire.udp(hit(0, after: 90), 0)
        wire.tcp(hit(0, after: 90))
        wire.tcp(hit(1, after: 80))
        #expect(client.player(1)?.hp == 80 && heard == 2)
    }

    @Test func aRespawnEndsTheHold() {
        let client = joined()
        wire.udp(hit(0, after: 0), 0)
        #expect(client.player(1)?.lifeState == .deadKillcam && client.livingEnemies.isEmpty)
        wire.tcp(.lifeState(LifeStateMsg(playerId: 1, state: .protected, hp: 100, serverTimeMs: 0)))
        #expect(client.player(1)?.hp == 100 && client.player(1)?.lifeState == .protected)
    }

    @Test func aDeadPlayerCannotShoot() {
        let client = joined()
        #expect(client.shoot(Ray(origin: .zero, direction: Vec3(0, 0, -1)), atSec: 10)?.kind == ImpactKind.none)
        #expect(wire.sent.count == 2)                                                   // UDP and TCP
        wire.tcp(.lifeState(LifeStateMsg(playerId: 0, state: .deadKillcam, hp: 0, serverTimeMs: 0)))
        #expect(client.shoot(Ray(origin: .zero, direction: Vec3(0, 0, -1)), atSec: 10) == nil)
        #expect(wire.sent.count == 2)
    }

    @Test func aShotIsTestedWhereTheTargetWasThen() {
        let client = joined()
        for i in 0..<10 {                                                               // 2 m/s along +X
            let ms = UInt32(9550 + i * 50)
            wire.udp(.poseBatch(PoseBatchMsg(poses: [DevicePoseMsg(
                playerId: 1, serverTimeMs: ms, pose: Pose(position: Vec3(Float(i) * 0.1, 0, -4), rotation: .identity),
                tracking: .normal, weapon: .fingerGun, isAiming: false, alignmentEpoch: 0)])), UInt16(i))
        }
        let ray = Ray(origin: .zero, direction: Vec3(0.4, 0, -3.85))
        #expect(client.shoot(ray, atSec: 9.75)?.targetId == 1)
        #expect(client.shoot(ray, atSec: 10.0)?.targetId == noPlayer)
    }

    @Test func posesGoOutTwentyTimesASecond() {
        let client = joined()
        client.setPose(.identity)
        for _ in 0..<120 {
            time.advance(by: 1.0 / 60)
            client.tick()
        }
        #expect((39...41).contains(wire.sent.count))
    }
}
