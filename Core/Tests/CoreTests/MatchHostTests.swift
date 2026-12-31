import Foundation
import Testing
@testable import Core

/// A phone without a game: joins, keeps what it hears, fires on command.
private final class FakePhone {
    let end: LoopbackTransport
    let link: MessageLink
    let guid: UUID
    let time: ManualTime
    private(set) var welcomes: [WelcomeMsg] = []
    private(set) var reject: JoinRejectReason?
    private(set) var isClosed = false
    private(set) var roster: RosterMsg?
    private(set) var matchState: MatchStateMsg?
    /// Hits applied: the first copy of each, with its arrival time.
    private(set) var hits: [(msg: HitMsg, at: Double)] = []
    private(set) var hitCopies = 0
    private(set) var lifeStates: [LifeStateMsg] = []
    /// Message types in order of arrival.
    private(set) var log: [MsgType] = []
    private(set) var clock = ServerClock()
    private var dedupe = ReliableDedupe()
    private var nextShot: UInt16 = 0
    /// Where this phone is; every test shot passes through the head behind it. nil = no poses.
    var pose: Pose? = Pose(position: Vec3(0, 1.5, -3), rotation: .identity)
    var tracking = TrackingQuality.normal
    private(set) var effects: [ShotFxMsg] = []
    private(set) var batches: [PoseBatchMsg] = []
    private var nextPose = 0.0

    init(_ net: LoopbackNetwork, time: ManualTime, guid: UUID = UUID()) {
        self.time = time
        self.guid = guid
        end = net.connect()
        link = MessageLink(transport: end)
        link.onMessage = { [unowned self] _, message in self.receive(message) }
        link.onPeerClosed = { [unowned self] _ in self.isClosed = true }
    }

    var id: UInt8 { welcomes.last!.playerId }

    func send(_ message: NetMessage) { link.send(message, to: [hostPeer]) }

    func hello(matchId: UInt32 = 42, version: UInt16 = PROTOCOL_VERSION, name: String = "P") {
        send(.hello(HelloMsg(protocolVersion: version, matchId: matchId, playerGuid: guid, appBuild: 1, name: name)))
    }

    func leave() { end.disconnect(hostPeer) }

    /// Host and phones share one clock here, so a shot's server time is `time`.
    @discardableResult
    func shoot(_ target: UInt8, ageMs: Int = 0, shotId: UInt16? = nil, as shooter: UInt8? = nil, weapon: WeaponKind = .fingerGun) -> UInt16 {
        let shotId = shotId ?? nextShot
        if shotId == nextShot { nextShot += 1 }
        send(.shot(ShotMsg(
            shotId: shotId, shooterId: shooter ?? id, weapon: weapon,
            serverTimeMs: ServerTime.ms(fromSec: time.nowSec) &- UInt32(truncatingIfNeeded: ageMs),
            origin: Vec3(0, 1.5, 0), direction: Vec3(0, 0, -1), power: 1, claimedTargetId: target,
            rangeM: 3, missDistanceM: 0.1, maskFraction: 200)))
        return shotId
    }

    private func receive(_ message: NetMessage) {
        if message.type != .poseBatch, message.type != .shotFx { log.append(message.type) }
        switch message {
        case .welcome(let m): welcomes.append(m)
        case .joinReject(let m): reject = m.reason
        case .roster(let m): roster = m
        case .matchState(let m): matchState = m
        case .lifeState(let m): lifeStates.append(m)
        case .clockPong(let m): clock.receive(m, nowSec: time.nowSec)
        case .hit(let m):
            hitCopies += 1
            if dedupe.isFirst(shooterId: m.shooterId, shotId: m.shotId) { hits.append((m, time.nowSec)) }
        case .poseBatch(let m): batches.append(m)
        case .shotFx(let m): effects.append(m)
        default: Issue.record("a phone got \(message.type)")
        }
    }

    func tick() {
        if !welcomes.isEmpty, let t0 = clock.poll(nowSec: time.nowSec) {
            send(.clockPing(ClockPingMsg(playerId: id, t0: t0)))
        }
        if !welcomes.isEmpty, let pose, time.nowSec >= nextPose {
            nextPose = time.nowSec + 0.05
            send(.devicePose(DevicePoseMsg(
                playerId: id, serverTimeMs: ServerTime.ms(fromSec: time.nowSec), pose: pose, tracking: tracking,
                weapon: .fingerGun, isAiming: false, alignmentEpoch: 0)))
        }
    }
}

private final class Match {
    let time = ManualTime(1000)
    let net: LoopbackNetwork
    let host: MatchHost
    var phones: [FakePhone] = []
    var verdicts: [ShotVerdict] = []

    init(_ config: LoopbackConfig = LoopbackConfig(delaySec: 0.010), seed: UInt64 = 1, netConfig: NetConfig = NetConfig(), rules: MatchRules = MatchRules()) {
        net = LoopbackNetwork(config: config, time: time, seed: seed)
        host = MatchHost(matchId: 42, transport: net.host, time: time, config: netConfig, rules: rules, tuningRevision: 7)
        host.onShot = { [unowned self] _, verdict in self.verdicts.append(verdict) }
    }

    func phone(guid: UUID = UUID()) -> FakePhone {
        let phone = FakePhone(net, time: time, guid: guid)
        phones.append(phone)
        return phone
    }

    func join(_ count: Int) -> [FakePhone] {
        (0..<count).map { i in
            let p = phone()
            p.hello(name: "P\(i)")
            run(0.05)
            return p
        }
    }

    func run(_ seconds: Double) {
        for _ in 0..<Int((seconds / 0.005).rounded()) {
            time.advance(by: 0.005)
            net.poll()
            host.tick()
            for phone in phones { phone.tick() }
        }
    }

    func hp(_ id: UInt8) -> Int { Int(host.roster.players.first { $0.playerId == id }!.hp) }
    func state(_ id: UInt8) -> LifeState { host.roster.players.first { $0.playerId == id }!.lifeState }
    /// Verdicts without the expected second copy of every shot.
    var judged: [ShotVerdict] { verdicts.filter { $0 != .rejected(.duplicate) } }
}

@Suite struct HandshakeTests {
    @Test func joiningGetsWelcomeRosterAndMatchState() throws {
        let match = Match()
        let phones = match.join(3)
        #expect(phones.map(\.id) == [0, 1, 2])
        let welcome = try #require(phones[2].welcomes.first)
        #expect(welcome.colorIndex == 2 && welcome.phase == .lobby && welcome.tuningRevision == 7)
        #expect(phones.map { $0.welcomes[0].team } == [.red, .blue, .red])
        #expect(Array(phones[2].log.prefix(3)) == [.welcome, .roster, .matchState])
        for phone in phones {
            #expect(phone.roster == match.host.roster)
            #expect(phone.roster?.players.map(\.name) == ["P0", "P1", "P2"])
            #expect(phone.roster?.players.map(\.colorIndex) == [0, 1, 2])
        }
    }

    @Test func versionMismatchIsRefused() {
        let match = Match()
        let phone = match.phone()
        phone.hello(version: PROTOCOL_VERSION + 1)
        match.run(0.1)
        #expect(phone.reject == .versionMismatch && phone.isClosed && phone.welcomes.isEmpty)
        #expect(match.host.roster.players.isEmpty)
        #expect(match.host.joinRejects == [.versionMismatch: 1])
    }

    /// A newer hello may be longer; only its first field is certain.
    @Test func versionMismatchIsReportedEvenWhenTheHelloHasAnotherLayout() {
        let match = Match()
        let phone = match.phone()
        let payload: [UInt8] = [UInt8(PROTOCOL_VERSION) + 1, 0] + Array(repeating: 0xEE, count: 40)
        phone.end.send([UInt8(payload.count + 1), 0, MsgType.hello.rawValue] + payload, to: nil, reliable: true)
        match.run(0.1)
        #expect(phone.reject == .versionMismatch && phone.isClosed)
    }

    @Test func wrongMatchIdIsRefused() {
        let match = Match()
        let phone = match.phone()
        phone.hello(matchId: 43)
        match.run(0.1)
        #expect(phone.reject == .wrongMatch && phone.isClosed)
    }

    @Test func eleventhPlayerIsRefused() {
        let match = Match()
        let ten = match.join(10)
        #expect(ten.map(\.id) == Array(0...9))
        #expect(ten.count { $0.welcomes[0].team == .red } == 5)
        let extra = match.join(1)[0]
        #expect(extra.reject == .full && extra.isClosed)
        #expect(match.host.roster.players.count == 10)
        #expect(ten.allSatisfy { !$0.isClosed })
    }

    @Test(arguments: [MatchPhase.sync, .countdown, .standoff, .live, .end])
    func newPlayersJoinInTheLobbyOnly(phase: MatchPhase) {
        let match = Match()
        _ = match.join(2)
        match.host.setPhase(phase)
        let late = match.join(1)[0]
        #expect(late.reject == .matchInProgress && late.isClosed)
        #expect(match.host.roster.players.count == 2)
    }

    @Test func knownGuidReconnectsDuringLive() throws {
        let match = Match()
        let phones = match.join(3)
        match.host.setPhase(.live)
        phones[1].shoot(0)
        phones[1].leave()
        match.run(10)
        #expect(match.state(1) == .disconnected)
        #expect(phones[0].roster == match.host.roster)

        let back = match.phone(guid: phones[1].guid)
        back.hello(name: "P1")
        match.run(0.1)
        #expect(back.reject == nil)
        let welcome = try #require(back.welcomes.first)
        #expect(welcome.playerId == 1 && welcome.team == .blue && welcome.phase == .live)
        #expect(back.roster == match.host.roster && back.matchState?.phase == .live)
        #expect(match.state(1) == .respawning)
        #expect(match.host.roster.players.count == 3)
    }

    /// The relaunched app numbers its shots from 0 again; they are not copies.
    @Test func shotsCountAfterAReconnect() {
        let match = Match()
        let phones = match.join(2)
        match.host.setPhase(.live)
        match.run(0.1)
        phones[1].shoot(0)
        match.run(0.5)
        // Force-quit: the old connection never closed, the new one replaces it.
        let back = match.phone(guid: phones[1].guid)
        back.hello()
        match.run(0.1)
        #expect(phones[1].isClosed && match.state(1) == .respawning)
        match.host.setLifeState(.protected, for: 1)
        match.host.setLifeState(.alive, for: 1)
        match.run(0.1)
        back.shoot(0)
        match.run(0.1)
        #expect(match.hp(0) == 80)
    }

    @Test func slotIsFreedAfterThirtySeconds() {
        let match = Match()
        let phones = match.join(2)
        phones[0].leave()
        match.run(29.5)
        #expect(match.host.roster.players.count == 2)
        match.run(1)
        #expect(match.host.roster.players.map(\.playerId) == [1])
        #expect(phones[1].roster == match.host.roster)
        #expect(match.join(1)[0].id == 0)                       // lowest free slot
        match.host.setPhase(.live)
        let late = match.phone(guid: phones[0].guid)
        late.hello()
        match.run(0.1)
        #expect(late.reject == .matchInProgress)                // forgotten by now
    }

    @Test func messagesAreCheckedAgainstTheirSender() {
        let match = Match()
        let phones = match.join(2)
        match.host.setPhase(.live)
        let stranger = match.phone()
        stranger.shoot(1, as: 0)
        phones[1].shoot(1, as: 0)                               // claims to be player 0
        phones[1].send(.welcome(phones[1].welcomes[0]))
        phones[1].hello()
        match.run(0.2)
        #expect(match.verdicts.isEmpty && match.hp(1) == 100)
        // Shots come twice, by UDP and TCP.
        #expect(match.host.drops == [.notJoined: 2, .wrongSender: 2, .unexpected: 2])
        #expect(!stranger.log.contains(.roster))
    }

    @Test func posesAreKeptBySequence() {
        let match = Match(LoopbackConfig(delaySec: 0.020, reorder: 0.3))
        let phone = match.join(1)[0]
        phone.pose = nil
        match.host.setPhase(.live)                             // the lobby takes no poses
        match.run(0.2)
        var newest: UInt32 = 0
        for i in 2_000_001...2_000_200 {
            phone.send(.devicePose(DevicePoseMsg(playerId: 0, serverTimeMs: UInt32(i), pose: .identity, tracking: .normal, weapon: .fingerGun, isAiming: false, alignmentEpoch: 0)))
            match.run(0.05)
            let kept = match.host.latestPose(of: 0)?.serverTimeMs ?? 0
            #expect(kept >= newest)
            newest = kept
        }
        #expect(match.host.link.drops[.stale, default: 0] > 30)
        #expect(newest >= 2_000_199)
    }

    @Test func rosterRepairsItselfEverySecondInLive() {
        let match = Match()
        let phone = match.join(1)[0]
        func rosters(_ phase: MatchPhase) -> Int {
            match.host.setPhase(phase)
            match.run(0.05)
            let before = phone.log.count { $0 == .roster }
            match.run(5)
            return phone.log.count { $0 == .roster } - before
        }
        #expect(rosters(.lobby) == 0)
        #expect((4...6).contains(rosters(.live)))
    }

    @Test func phonesLearnTheHostsClock() throws {
        let match = Match(LoopbackConfig(delaySec: 0.020, jitterSec: 0.010, loss: 0.05))
        let phone = match.join(1)[0]
        match.run(3)
        #expect(abs(try #require(phone.clock.offsetSec)) <= 0.010)
    }
}

@Suite struct ShotValidityTests {
    /// Two or more players in a running match.
    private func live(_ players: Int = 2, _ config: LoopbackConfig = LoopbackConfig(delaySec: 0.010)) -> (Match, [FakePhone]) {
        let match = Match(config)
        let phones = match.join(players)
        match.host.setPhase(.live)
        match.run(1.5)
        return (match, phones)
    }

    /// Gun hits until `target` has `hp` left at most.
    private func wear(_ match: Match, _ shooter: FakePhone, _ target: UInt8, to hp: Int) {
        while match.hp(target) > hp {
            shooter.shoot(target)
            match.run(0.2)
        }
    }

    @Test func aHitTakesResistedDamageAndReachesEveryone() throws {
        let (match, phones) = live(3)
        phones[0].shoot(1)
        match.run(0.1)
        #expect(match.judged.count == 1)
        for phone in phones {
            let hit = try #require(phone.hits.first?.msg)
            #expect(phone.hits.count == 1 && phone.hitCopies == 2)
            #expect(hit.damage == 10 && hit.targetHpAfter == 90 && !hit.killed)
            #expect(hit.shooterId == 0 && hit.targetId == 1)
            #expect((hit.hitPoint - Vec3(0, 1.5, -3)).length < 0.01)
            #expect(phone.roster?.players[1].hp == 90)
        }
    }

    @Test func fourteenHitsKill() throws {
        let (match, phones) = live()
        var damage: [UInt8] = []
        for _ in 0..<14 {
            #expect(match.state(1) == .alive)
            phones[0].shoot(1)
            match.run(0.2)
            damage.append(try #require(phones[1].hits.last?.msg.damage))
        }
        #expect(damage == [10, 10, 9, 9, 8, 8, 7, 7, 7, 6, 6, 6, 5, 5])   // §1A.3
        #expect(phones[1].hits.last?.msg.killed == true)
        #expect(match.state(1) == .deadKillcam)
        #expect(phones[1].lifeStates.last?.killerId == 0 && phones[1].lifeStates.last?.durationMs == 5000)
        #expect(phones[1].matchState?.scoreRed == 1)
        #expect(match.host.roster.players.map(\.kills) == [1, 0])
        #expect(match.host.roster.players.map(\.deaths) == [0, 1])
        phones[0].shoot(1)
        match.run(0.2)
        #expect(match.judged.last == .rejected(.targetNotAlive))
    }

    @Test func theHitIsSentBeforeTheStateItChanges() {
        let match = Match()
        let phones = match.join(2)
        match.host.setPhase(.standoff)
        match.run(0.1)
        let before = phones[1].log.count
        phones[0].shoot(1)
        match.run(0.03)
        #expect(phones[1].log.dropFirst(before).first == .hit)
    }

    /// docs/FEEL.md §2.2 #6: TCP held back 200 ms, the hit applies from the UDP copies.
    @Test func aDelayedTcpCopyDoesNotDelayTheHit() throws {
        let (match, phones) = live()
        match.net.config.reliableExtraDelaySec = 0.200
        let fired = match.time.nowSec
        phones[0].shoot(1)
        match.run(1)
        let hit = try #require(phones[1].hits.first)
        #expect(hit.at - fired <= 0.031)                         // 2 x 10 ms, 5 ms steps
        #expect(phones[1].hits.count == 1 && phones[1].hitCopies == 2)
        #expect(match.hp(1) == 90)
        #expect(match.host.shotRejects == [.duplicate: 1])
    }

    @Test func aLostUdpCopyIsCoveredByTcp() {
        let (match, phones) = live()
        match.net.config.loss = 1                                // every datagram; TCP is only later
        phones[0].shoot(1)
        match.run(1)
        #expect(phones[1].hits.count == 1 && phones[1].hitCopies == 1)
        #expect(match.hp(1) == 90)
    }

    @Test func aRepeatedShotIdIsAppliedOnce() {
        let (match, phones) = live()
        let id = phones[0].shoot(1)
        match.run(0.3)
        phones[0].shoot(1, shotId: id)
        match.run(0.3)
        #expect(match.hp(1) == 90)
        #expect(match.host.shotRejects == [.duplicate: 3])
    }

    /// The path takes 10 ms, so the age on arrival is `ageMs` + 10.
    @Test(arguments: [(-55, true), (-65, false), (0, true), (580, true), (600, false), (900, false)])
    func onlyRecentShotsCount(ageMs: Int, accepted: Bool) {
        let (match, phones) = live()
        phones[0].shoot(1, ageMs: ageMs)
        match.run(0.1)
        #expect(match.hp(1) == (accepted ? 90 : 100))
        if !accepted { #expect(match.judged == [.rejected(ageMs > 0 ? .tooOld : .fromTheFuture)]) }
    }

    @Test func shotsFromBeforeTheShootersDeathCount() {
        let (match, phones) = live()
        wear(match, phones[0], 1, to: 5)
        phones[0].shoot(1)
        match.run(0.1)
        #expect(match.state(1) == .deadKillcam)
        // Died about 90 ms ago.
        phones[1].shoot(0, ageMs: 200)
        match.run(0.05)
        #expect(match.hp(0) == 90)
        phones[1].shoot(0, ageMs: 0)
        match.run(0.05)
        #expect(match.hp(0) == 90)
        #expect(match.judged.last == .rejected(.shooterNotAlive))
    }

    @Test func twoPlayersCanKillEachOther() {
        let (match, phones) = live()
        wear(match, phones[0], 1, to: 5)
        wear(match, phones[1], 0, to: 5)
        phones[0].shoot(1)
        phones[1].shoot(0)
        match.run(0.1)
        #expect(match.state(0) == .deadKillcam && match.state(1) == .deadKillcam)
        #expect(match.host.scoreRed == 1 && match.host.scoreBlue == 1)
        #expect(match.host.roster.players.map(\.deaths) == [1, 1])
    }

    @Test func nobodyDiesTwiceFromTwoShooters() {
        let (match, phones) = live(3)                            // 0 and 2 red, 1 blue
        wear(match, phones[0], 1, to: 5)
        phones[0].shoot(1)
        phones[2].shoot(1)
        match.run(0.1)
        #expect(match.host.scoreRed == 1)
        #expect(match.host.roster.players[1].deaths == 1)
        #expect(match.judged.last == .rejected(.targetNotAlive))
    }

    @Test func otherRulesOfTheHostCheck() {
        let (match, phones) = live(3)
        func verdict(_ target: UInt8) -> ShotVerdict? {
            match.run(0.2)
            phones[0].shoot(target)
            match.run(0.1)
            return match.judged.last
        }
        #expect(verdict(2) == .rejected(.friendlyFire))
        #expect(verdict(0) == .rejected(.friendlyFire))
        #expect(verdict(7) == .rejected(.unknownTarget))
        #expect(verdict(noPlayer) == .miss)
        for state in [LifeState.deadKillcam, .respawning, .protected, .untracked] {
            match.host.setLifeState(state, for: 1)
            #expect(verdict(1) == .rejected(.targetNotAlive))
        }
        match.host.setLifeState(.untracked, for: 0)
        #expect(verdict(noPlayer) == .rejected(.shooterNotAlive))
        match.host.setLifeState(.alive, for: 0)
        for phase in [MatchPhase.lobby, .countdown, .end] {
            match.host.setPhase(phase)
            #expect(verdict(noPlayer) == .rejected(.notLive))
        }
    }

    @Test func refireUnder150MsIsRefused() {
        let (match, phones) = live()
        phones[0].shoot(1)
        match.run(0.145)
        phones[0].shoot(1)
        match.run(0.010)
        phones[0].shoot(1)                                       // 155 ms after the first
        match.run(0.1)
        #expect(match.judged.count { $0 == .rejected(.tooFast) } == 1)
        #expect(match.hp(1) == 80)
    }

    @Test func firingEndsSpawnProtection() {
        let (match, phones) = live()
        match.host.setLifeState(.protected, for: 0)
        match.run(0.1)
        phones[0].shoot(1)
        match.run(0.1)
        #expect(match.state(0) == .alive && match.hp(1) == 90)
    }

    @Test func protectionRestoresHealth() {
        let (match, phones) = live()
        phones[0].shoot(1)
        match.run(0.1)
        for state in [LifeState.deadKillcam, .respawning] {
            match.host.setLifeState(state, for: 1)
            #expect(match.hp(1) == 90)
        }
        match.host.setLifeState(.protected, for: 1)
        #expect(match.hp(1) == 100)
    }

    @Test func theFirstShotOpensAStandoff() throws {
        let match = Match()
        let phones = match.join(2)
        match.host.setPhase(.standoff)
        match.run(2)
        let fired = ServerTime.ms(fromSec: match.time.nowSec)
        phones[0].shoot(1)
        match.run(0.1)
        #expect(match.host.phase == .live && match.hp(1) == 90)
        let state = try #require(phones[1].matchState)
        #expect(state.phase == .live && state.phaseStartMs == fired)
    }

    @Test func bowDamageFollowsPower() {
        let (match, phones) = live()
        phones[0].shoot(1, weapon: .bow)                         // power 1: 100
        match.run(0.1)
        #expect(match.state(1) == .deadKillcam)
    }

    /// Ten phones shooting at random on a bad network end with the host's exact roster.
    @Test func tenPlayersAgreeOnABadNetwork() {
        let match = Match(LoopbackConfig(delaySec: 0.050, jitterSec: 0.010, loss: 0.05, reorder: 0.05), seed: 3)
        for i in 0..<10 {
            match.phone().hello(name: "P\(i)")
            match.run(0.4)
        }
        match.host.setPhase(.live)
        match.run(0.5)
        var rng = SplitMix64(seed: 4)
        for _ in 0..<150 {
            for shooter in match.phones where Bool.random(using: &rng) {
                shooter.shoot(UInt8.random(in: 0...9, using: &rng))
            }
            match.run(0.2)
        }
        match.run(1.5)
        let hits = match.judged.count { if case .hit = $0 { true } else { false } }
        #expect(hits > 100 && match.host.scoreRed > 0 && match.host.scoreBlue > 0)
        for phone in match.phones {
            #expect(phone.roster == match.host.roster)
            #expect(phone.hits.count == hits)
        }
        #expect(match.host.link.drops.keys.allSatisfy { $0 == .stale })   // reordered poses
    }
}

/// The host with its state machines (§10.2–§10.4), on a network with 50 ms delay, 5 % loss
/// and 5 % reordering unless a test needs exact times.
@Suite struct HostFlowTests {
    private let bad = LoopbackConfig(delaySec: 0.050, jitterSec: 0.010, loss: 0.05, reorder: 0.05)

    private func joined(_ count: Int, _ config: LoopbackConfig, rules: MatchRules = .duel(), seed: UInt64 = 2) -> (Match, [FakePhone]) {
        let match = Match(config, seed: seed, rules: rules)
        let phones = (0..<count).map { i in
            let p = match.phone()
            p.pose = nil
            p.hello(name: "P\(i)")
            match.run(0.6)
            return p
        }
        return (match, phones)
    }

    private let there = Pose(position: Vec3(0, 1.5, -3), rotation: .identity)

    @Test func aWholeMatch() throws {
        var rules = MatchRules.duel()
        rules.killTarget = 1
        let (match, phones) = joined(2, bad, rules: rules)
        #expect(match.host.start() && match.host.phase == .sync)
        match.run(1)
        phones[0].pose = there
        match.run(1)
        #expect(match.host.phase == .sync)                       // one has not scanned yet
        phones[1].pose = there
        match.run(1)
        #expect(match.host.phase == .standoff && phones[0].matchState?.phase == .standoff)
        for _ in 0..<20 where match.host.phase != .end {
            phones[0].shoot(1)
            match.run(0.3)
        }
        #expect(match.host.phase == .end && match.host.winner == .red)
        match.run(1)
        let state = try #require(phones[1].matchState)
        #expect(state.phase == .end && state.winner == .red && state.endReason == .killTarget && state.scoreRed == 1)
        match.run(8)
        #expect(match.host.phase == .lobby)
        // The rematch needs no new scan and starts clean.
        #expect(match.host.start())
        match.run(0.5)
        #expect(match.host.phase == .standoff && match.host.scoreRed == 0)
        #expect(match.host.roster.players.allSatisfy { $0.hp == 100 && $0.kills == 0 && $0.lifeState == .alive })
    }

    @Test func whoeverNeverScansOnlyWatches() {
        let (match, phones) = joined(3, bad)                     // 0 and 2 red, 1 blue
        phones[0].pose = there
        phones[1].pose = there
        #expect(match.host.start())
        match.run(61)
        #expect(match.host.phase == .standoff)
        #expect(match.host.roster.players.map(\.team) == [.red, .blue, .none])
        phones[1].shoot(2)
        match.run(0.5)
        phones[2].shoot(1)
        match.run(0.5)
        #expect(match.judged == [.rejected(.friendlyFire), .rejected(.shooterNotAlive)])
        #expect(phones[2].isClosed == false)                     // a spectator sends no poses
    }

    @Test func aDeadPlayerComesBackByItself() {
        let match = Match()
        let phones = match.join(2)
        match.host.setPhase(.live)
        match.run(0.2)
        for _ in 0..<14 {
            phones[0].shoot(1)
            match.run(0.2)
        }
        #expect(match.state(1) == .deadKillcam)
        match.run(10.1)
        #expect(match.state(1) == .alive && match.hp(1) == 100)
        #expect(phones[0].lifeStates.map(\.state) == [.deadKillcam, .respawning, .protected, .alive])
        #expect(phones[0].lifeStates.map(\.durationMs) == [5000, 3000, 2000, 0])
        #expect(phones[0].roster == match.host.roster)
    }

    /// §10.4: no pose for 3.0 s in a round, though its clock pings still come.
    @Test func aPhoneWithoutPosesIsDropped() {
        let match = Match()
        let phones = match.join(2)
        match.host.setPhase(.live)
        match.run(2)
        phones[1].pose = nil
        match.run(2.9)
        #expect(match.state(1) == .alive)
        match.run(0.3)
        #expect(match.state(1) == .disconnected && phones[1].isClosed)
        let back = match.phone(guid: phones[1].guid)
        back.hello()
        match.run(0.2)
        #expect(match.state(1) == .respawning)
        match.run(5.1)
        #expect(match.state(1) == .alive)
    }

    /// §10.4 pose sanity check: a pose more than 20 m from the origin is not taken, so that
    /// phone counts as silent and has to come back and scan again.
    @Test func aPoseOutsideTheRoomIsNotTaken() {
        let match = Match()
        let phones = match.join(2)
        phones[1].pose = Pose(position: Vec3(0, 1.5, -19.5), rotation: .identity)
        match.host.setPhase(.live)
        match.run(1)
        #expect(match.host.latestPose(of: 1)?.position.z == -19.5)
        #expect(match.host.drops[.poseOutOfRoom, default: 0] == 0)

        phones[1].pose = Pose(position: Vec3(0, 1.5, -25), rotation: .identity)
        match.run(2.9)
        #expect(match.host.latestPose(of: 1)?.position.z == -19.5)
        #expect(match.host.drops[.poseOutOfRoom, default: 0] > 50)
        #expect(match.state(1) == .alive)
        match.run(0.3)
        #expect(match.state(1) == .disconnected && phones[1].isClosed)
        #expect(match.state(0) == .alive)
    }

    @Test func aSilentPhoneLeavesTheLobbyAfterFifteenSeconds() {
        let match = Match()
        let phones = match.join(2)
        match.phones.removeAll { $0 === phones[1] }              // no longer ticks: no pings, no poses
        match.run(14)
        #expect(match.state(1) == .alive)
        match.run(1.5)
        #expect(match.state(1) == .disconnected && match.state(0) == .alive)
    }

    @Test func lostTrackingTakesAPlayerOut() {
        let match = Match()
        let phones = match.join(2)
        match.host.setPhase(.live)
        match.run(0.5)
        phones[1].tracking = .limited
        match.run(0.9)
        #expect(match.state(1) == .alive)
        match.run(0.3)
        #expect(match.state(1) == .untracked)
        phones[0].shoot(1)
        match.run(0.1)
        #expect(match.judged.last == .rejected(.targetNotAlive))
        phones[1].tracking = .normal
        match.run(0.7)
        #expect(match.state(1) == .alive && match.hp(1) == 100)
    }

    /// §8: the claimed target must be near the ray in the host's own poses too.
    @Test(arguments: [(1.2, true), (1.3, false)])
    func theHostRepeatsTheHitTest(sideways: Float, accepted: Bool) {
        let match = Match()
        let phones = match.join(2)
        phones[1].pose = Pose(position: Vec3(sideways, 1.5, -3), rotation: .identity)
        match.host.setPhase(.live)
        match.run(1)
        phones[0].shoot(1)
        match.run(0.1)
        #expect(match.hp(1) == (accepted ? 90 : 100))
        if !accepted { #expect(match.judged == [.rejected(.rayMissesTarget)]) }
    }

    @Test func othersSeeEveryAcceptedShotAndAllPoses() throws {
        let match = Match()
        let phones = match.join(3)
        match.host.setPhase(.live)
        match.run(2)
        let before = phones[1].batches.count
        phones[0].shoot(noPlayer)
        phones[0].shoot(1)                                       // too fast: refused, so no effect
        match.run(2)
        #expect(phones.map(\.effects.count) == [0, 1, 1])
        let fx = try #require(phones[1].effects.first)
        #expect(fx.origin == Vec3(0, 1.5, 0) && fx.end == Vec3(0, 1.5, -3) && fx.shooterId == 0)
        #expect((38...42).contains(phones[1].batches.count - before))
        #expect(phones[1].batches.last?.poses.map(\.playerId) == [0, 1, 2])
    }

    @Test func anEmptyTeamEndsTheMatch() {
        let match = Match(rules: .duel())
        let phones = match.join(2)
        match.host.setPhase(.standoff)
        match.run(1)
        phones[1].leave()
        match.run(14.5)
        #expect(match.host.phase == .standoff)
        match.run(1)
        #expect(match.host.phase == .end && match.host.matchState.winner == .red && match.host.matchState.endReason == .teamEmpty)
    }
}
