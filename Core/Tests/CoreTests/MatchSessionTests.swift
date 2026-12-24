import Foundation
import Testing
@testable import Core

/// A client's end of a `LoopbackNetwork` that can connect again, with a cable to pull.
final class LoopbackDialer: DialingTransport {
    var onReceive: ((PeerId, [UInt8], Bool) -> Void)?
    var onPeerClosed: ((PeerId) -> Void)?
    var isCut = false
    /// Datagrams to this side are lost: a host whose player has not allowed the local network.
    var hearsNoDatagrams = false
    private(set) var dials = 1
    private let net: LoopbackNetwork
    private var line: LoopbackTransport

    init(_ net: LoopbackNetwork) {
        self.net = net
        line = net.connect()
        attach()
    }

    private func attach() {
        line.onReceive = { [weak self] peer, frame, reliable in
            guard let self, !isCut, reliable || !hearsNoDatagrams else { return }
            onReceive?(peer, frame, reliable)
        }
        line.onPeerClosed = { [weak self] peer in
            if self?.isCut == false { self?.onPeerClosed?(peer) }
        }
    }

    func redial() {
        line.onReceive = nil
        line.onPeerClosed = nil
        dials += 1
        line = net.connect()
        attach()
    }

    func send(_ frame: [UInt8], to peer: PeerId?, reliable: Bool) {
        if !isCut { line.send(frame, to: peer, reliable: reliable) }
    }
    func disconnect(_ peer: PeerId) { if !isCut { line.disconnect(peer) } }
    func poll() {}
}

/// The host's end, polled by the test.
private final class HostEnd: PolledTransport {
    private let line: LoopbackTransport
    init(_ line: LoopbackTransport) { self.line = line }
    var onReceive: ((PeerId, [UInt8], Bool) -> Void)? { get { line.onReceive } set { line.onReceive = newValue } }
    var onPeerClosed: ((PeerId) -> Void)? { get { line.onPeerClosed } set { line.onPeerClosed = newValue } }
    func send(_ frame: [UInt8], to peer: PeerId?, reliable: Bool) { line.send(frame, to: peer, reliable: reliable) }
    func disconnect(_ peer: PeerId) { line.disconnect(peer) }
    func poll() {}
}

/// Two phones in one room. The guest's AR frame is turned and shifted against the host's.
private final class Room {
    let time = ManualTime(500)
    let guestTime: ManualTime
    let net: LoopbackNetwork
    let host: MatchSession
    var guest: MatchSession
    var cable: LoopbackDialer
    let guid = UUID()
    /// Guest's frame -> the room, which is the host's frame.
    let truth = FrameAlignment(yawRad: 2.1, translationM: Vec3(1.5, 0.05, -0.7))
    /// In the room.
    var hostPose = Pose(position: Vec3(0, 1.4, 0), rotation: .identity)
    var guestPose = Pose(position: Vec3(0, 1.4, 0.55), rotation: .identity)
    var guestSeesMarker = false
    var hostTicks = true
    var guestEvents: [ClientEvent] = []

    init() {
        guestTime = ManualTime(90_000)          // another device, another uptime
        net = LoopbackNetwork(config: LoopbackConfig(delaySec: 0.02, jitterSec: 0.005, loss: 0.02), time: time, seed: 5)
        host = MatchSession(hostingOn: HostEnd(net.host), matchId: 9, playerGuid: UUID(), name: "HOST", time: time)
        cable = LoopbackDialer(net)
        guest = MatchSession(joiningOver: cable, matchId: 9, playerGuid: guid, name: "GUEST", time: guestTime)
        guest.onEvent = { [weak self] in self?.guestEvents.append($0) }
    }

    /// The guest's app starts again.
    func relaunchGuest() {
        cable.isCut = true
        cable = LoopbackDialer(net)
        guest = MatchSession(joiningOver: cable, matchId: 9, playerGuid: guid, name: "GUEST", time: guestTime)
        guest.onEvent = { [weak self] in self?.guestEvents.append($0) }
    }

    /// Where ARKit on the guest's phone would report the marker.
    var markerInGuestFrame: MarkerPose {
        let m = MarkerPose(onScreenOf: hostPose, rightM: -0.022, upM: -0.045)
        let back = truth.inverse
        return MarkerPose(centre: back.apply(m.centre), normal: back.apply(direction: m.normal))
    }

    func run(_ seconds: Double, until done: () -> Bool = { false }) {
        for _ in 0..<Int((seconds * 60).rounded(.up)) {
            time.advance(by: 1.0 / 60)
            guestTime.advance(by: 1.0 / 60)
            net.poll()
            if hostTicks { host.tick(pose: hostPose, tracking: .normal, isAiming: false) }
            let local = truth.inverse.apply(guestPose)
            guest.markerSeen(guestSeesMarker ? markerInGuestFrame : nil, eye: local.position, atUptimeSec: guestTime.nowSec)
            guest.tick(pose: local, tracking: .normal, isAiming: false)
            if done() { return }
        }
    }

    /// Through lobby and scan into the standoff, 3 m apart, facing each other.
    func start() {
        run(2)
        host.host?.start()
        guestSeesMarker = true
        run(4) { guest.me.phase == .standoff }
        guestSeesMarker = false
        guestPose = Pose(position: Vec3(0, 1.4, -3), rotation: .looking(along: Vec3(0, 0, 1)))
        run(1)
    }

    func guestShootsHost() -> ShotResult? {
        let eye = truth.inverse.apply(guestPose).position
        guard let there = guest.opponentPose else { return nil }
        return guest.shoot(Ray(origin: eye, direction: guest.me.config.headCentre(there) - eye), atUptimeSec: guestTime.nowSec)
    }

    func hostShootsGuest() -> ShotResult? {
        guard let there = host.opponentPose else { return nil }
        return host.shoot(Ray(origin: hostPose.position, direction: host.me.config.headCentre(there) - hostPose.position), atUptimeSec: time.nowSec)
    }
}

@Suite struct MatchSessionTests {
    @Test func aWholeDuelBetweenTwoPhones() throws {
        let room = Room()
        #expect(room.host.me.playerId == 0)
        #expect(room.host.flowEvent(on: .lobby) == nil)
        room.run(2)
        #expect(room.host.me.players.count == 2 && room.guest.me.players.count == 2)
        #expect(room.guest.flowEvent(on: .lobby) == nil)

        let started = room.host.host?.start()
        #expect(started == true)
        room.run(0.5)
        #expect(room.guest.flowEvent(on: .lobby) == .matchStarted)
        #expect(room.guest.flowEvent(on: .sync) == nil)
        #expect(room.guest.needsMarker && !room.host.needsMarker)
        #expect(room.host.othersNeedMarker)

        room.guestSeesMarker = true
        room.run(4) { room.guest.flowEvent(on: .sync) == .allSynced }
        let found = try #require(room.guest.toShared)
        #expect(abs(found.yawRad - room.truth.yawRad) < 0.01)
        #expect((found.translationM - room.truth.translationM).length < 0.01)
        room.run(0.5)
        #expect(room.guest.me.phase == .standoff)
        #expect(!room.host.othersNeedMarker)
        #expect(room.host.flowEvent(on: .sync) == .allSynced)
        #expect(!room.guest.startsWithCount)

        room.guestPose = Pose(position: Vec3(0, 1.4, -3), rotation: .looking(along: Vec3(0, 0, 1)))
        room.run(1)
        // Each sees the other where it is, in its own frame.
        let host = try #require(room.guest.opponentPose)
        #expect((room.truth.apply(host).position - room.hostPose.position).length < 0.02)
        let turn = try #require(room.guest.turnToOpponentRad(from: room.truth.inverse.apply(room.guestPose)))
        #expect(abs(turn) < 0.02)

        for _ in 0..<200 where room.guest.result == nil {
            _ = room.guestShootsHost()
            room.run(0.2)
        }
        room.run(0.5)
        #expect(room.guest.result?.won == true && room.host.result?.won == false)
        #expect(room.guest.myKills == 5 && room.host.opponentKills == 5)
        #expect(room.guest.flowEvent(on: .match) == .roundEnded)
        #expect(room.guest.flowEvent(on: .pause) == .roundEnded)

        // Again: nobody scans, and the score starts over.
        let again = room.host.host?.start()
        #expect(again == true)
        room.run(1)
        #expect(room.guest.flowEvent(on: .results) == .allSynced)
        #expect(room.guest.me.phase == .standoff && room.guest.myKills == 0 && room.guest.shots == 0)
        #expect(room.guest.toShared == found)
    }

    @Test func bothVotesMakeTheCount() {
        let room = Room()
        room.run(2)
        room.host.me.vote(wantsCount: true)
        room.guest.me.vote(wantsCount: true)
        room.run(0.5)
        #expect(room.guest.me.players.allSatisfy { $0.wantsCount })
        room.host.host?.start()
        room.guestSeesMarker = true
        room.run(4) { room.guest.me.phase == .countdown }
        #expect(room.guest.startsWithCount && room.guest.flowEvent(on: .sync) == .allSynced)
        room.run(3)
        #expect(room.guest.me.phase == .live)
    }

    @Test func aMovingHostIsNotAccepted() {
        let room = Room()
        room.run(2)
        room.host.host?.start()
        room.guestSeesMarker = true
        for _ in 0..<120 {
            room.hostPose.position.x += 0.2 / 60
            room.run(1.0 / 60)
        }
        #expect(room.guest.toShared == nil && room.guest.solver.problem == .hostMoving)
        room.run(3)
        #expect(room.guest.toShared != nil)
    }

    @Test func aPulledCableIsMendedWithTheScoreKept() {
        let room = Room()
        room.start()
        for _ in 0..<60 where room.guest.myKills == 0 {
            _ = room.guestShootsHost()
            room.run(0.2)
        }
        #expect(room.guest.myKills == 1)
        room.cable.isCut = true
        room.run(3.5)
        #expect(room.guest.me.isReconnecting && !room.guest.me.mayShoot)
        #expect(room.guestEvents.contains(.reconnecting(1)))
        room.cable.isCut = false
        room.run(4)
        #expect(!room.guest.me.isReconnecting && !room.guest.me.isClosed)
        #expect(room.guest.myKills == 1 && room.host.opponentKills == 1)
        room.run(6)
        #expect(room.guest.me.me?.lifeState == .alive)
        #expect(room.guestShootsHost()?.kind == .player)
    }

    @Test func aHostThatStaysAwayEndsTheMatchBeforeTheSlotIsGone() {
        let room = Room()
        room.start()
        room.cable.isCut = true
        room.run(22)
        #expect(!room.guest.me.isClosed && room.guest.me.health == .lost)
        #expect(room.cable.dials == 11)
        room.run(2)
        #expect(room.guest.me.isClosed && room.guestEvents.last == .closed)
        #expect(room.guest.flowEvent(on: .match) == .hostLost)
    }

    /// Longer than most people wait for Wi-Fi, and still the same duel.
    @Test func fifteenSecondsWithoutWifiCostNothing() {
        let room = Room()
        room.start()
        room.cable.isCut = true
        room.run(15)
        #expect(room.guest.me.isReconnecting)
        room.cable.isCut = false
        room.run(4)
        #expect(!room.guest.me.isReconnecting && room.guest.me.playerId == 1)
        #expect(room.guest.toShared != nil)
        room.run(6)
        #expect(room.guestShootsHost()?.kind == .player)
    }

    /// The whole duel works by TCP alone, both ways.
    @Test func aNetworkWithoutDatagramsStillPlays() {
        let room = Room()
        room.cable.hearsNoDatagrams = true
        room.run(1)
        #expect(room.guest.me.health == .checking)
        room.run(3)
        guard case .ready = room.guest.me.health else { Issue.record("not ready"); return }
        #expect(room.guest.me.link.streamOnly == [hostPeer] && room.host.host?.link.streamOnly.count == 1)
        room.start()
        #expect(room.guest.me.phase == .standoff && room.guest.opponentPose != nil)
        #expect(room.guestShootsHost()?.kind == .player)
        room.run(0.5)
        #expect((room.host.me.me?.hp ?? 100) < 100)
        #expect(room.hostShootsGuest()?.kind == .player)
        room.run(0.5)
        #expect((room.guest.me.me?.hp ?? 100) < 100)
    }

    @Test func aGoodNetworkUsesDatagramsAndSaysHowFast() {
        let room = Room()
        #expect(room.guest.me.health == .connecting(isSlow: false))
        room.run(3)
        #expect(room.guest.me.link.streamOnly.isEmpty && room.host.host?.link.streamOnly.isEmpty == true)
        guard case .ready(let ms) = room.guest.me.health else { Issue.record("not ready"); return }
        #expect((25...80).contains(ms))
        #expect(room.host.me.health == .ready(pingMs: 0))
    }

    /// iOS holds everything back until the player has allowed the local network.
    @Test func tenSecondsToAnswerTheQuestionAreFine() {
        let room = Room()
        room.cable.isCut = true
        room.run(5)
        #expect(room.guest.me.health == .connecting(isSlow: true))
        room.run(5)
        room.cable.isCut = false
        room.run(4)
        #expect(room.guest.me.playerId == 1 && room.guestEvents.count { if case .joined = $0 { true } else { false } } == 1)
        #expect(room.host.me.players.count == 2)
    }

    @Test func namesReachBothPhones() {
        let room = Room()
        room.run(2)
        #expect(room.guest.opponent?.name == "HOST" && room.host.opponent?.name == "GUEST")
    }

    /// The guest's camera, upright, seeing one person at the host's place or a wall instead.
    private func picture(of room: Room, wall: Bool) -> PeopleView {
        let eye = room.truth.inverse.apply(room.guestPose)
        let camera = Pose(position: eye.position, rotation: eye.rotation * .axisAngle(Vec3(0, 0, 1), -.pi / 2))
        return PeopleView(
            camera: CameraInfo(fx: 930, fy: 930, cx: 640, cy: 360, width: 1280, height: 720), pose: camera,
            timeSec: room.guestTime.nowSec, width: 256, height: 144, personDepthM: { _, _ in wall ? nil : 3 })
    }

    @Test func aWallStopsTheShot() throws {
        let room = Room()
        room.start()
        #expect(room.guest.wantsPeople)
        #expect(room.guest.opponentCover == nil)
        // Nobody can be seen where the host is.
        for _ in 0..<12 {
            room.run(1.0 / 60)
            room.guest.look(at: picture(of: room, wall: true))
        }
        #expect(room.guest.opponentCover?.cover == .hidden)
        let blocked = try #require(room.guestShootsHost())
        #expect(blocked.kind == .surface && blocked.coveredId == 0 && blocked.rangeM < 2)
        room.run(0.3)
        #expect(room.host.me.me?.hp == 100 && room.guest.hits == 0 && room.guest.shots == 1)

        // Steps out: the next frame is enough.
        room.guest.look(at: picture(of: room, wall: false))
        #expect(room.guestShootsHost()?.kind == .player)
        room.run(0.3)
        #expect((room.host.me.me?.hp ?? 100) < 100)
        // Without people data the check stands aside.
        room.run(1)
        #expect(room.guestShootsHost()?.kind == .player)
    }

    @Test func aHostThatLeavesSaysSo() {
        let room = Room()
        room.start()
        room.host.leave()
        room.run(0.5)
        #expect(room.guestEvents.last == .rejected(.hostLeft))
        #expect(room.guest.flowEvent(on: .match) == .hostLost)
        #expect(room.host.flowEvent(on: .match) == .hostLost)
    }

    @Test func nobodyAnsweringIsUnreachableAfterTwentySeconds() {
        let time = ManualTime(10)
        let net = LoopbackNetwork(config: LoopbackConfig(delaySec: 0.02), time: time, seed: 1)
        let cable = LoopbackDialer(net)
        cable.isCut = true
        let session = MatchSession(joiningOver: cable, matchId: 1, playerGuid: UUID(), name: "", time: time)
        var events: [ClientEvent] = []
        session.onEvent = { events.append($0) }
        for _ in 0..<199 { time.advance(by: 0.1); session.tick() }
        #expect(events.isEmpty && cable.dials == 7)
        for _ in 0..<2 { time.advance(by: 0.1); session.tick() }
        #expect(events == [.unreachable])
        #expect(session.flowEvent(on: .lobby) == .hostLost)
    }

    @Test func aClosedConnectionIsDialledAgainWhileJoining() {
        let time = ManualTime(10)
        let net = LoopbackNetwork(config: LoopbackConfig(delaySec: 0.02), time: time, seed: 1)
        let cable = LoopbackDialer(net)
        let session = MatchSession(joiningOver: cable, matchId: 1, playerGuid: UUID(), name: "", time: time)
        cable.onPeerClosed?(hostPeer)
        for _ in 0..<9 { time.advance(by: 0.1); session.tick() }
        #expect(cable.dials == 1)
        for _ in 0..<2 { time.advance(by: 0.1); session.tick() }
        #expect(cable.dials == 2)
    }

    @Test func aRelaunchedAppComesBackAndScansAgain() {
        let room = Room()
        room.start()
        for _ in 0..<60 where room.guest.myKills == 0 {
            _ = room.guestShootsHost()
            room.run(0.2)
        }
        room.relaunchGuest()
        room.run(2)
        #expect(room.guest.me.me?.kills == 1)
        #expect(room.guest.flowEvent(on: .lobby) == .matchStarted)
        #expect(room.guest.flowEvent(on: .sync) == nil && room.guest.needsMarker)
        #expect(room.host.othersNeedMarker)
        room.run(5)
        #expect(room.guest.me.me?.lifeState != .disconnected)         // scanning is not being silent
        room.guestPose = Pose(position: Vec3(0, 1.4, 0.55), rotation: .identity)
        room.guestSeesMarker = true
        room.run(3)
        #expect(room.guest.toShared != nil && room.guest.flowEvent(on: .sync) == .allSynced)
        room.run(1)
        #expect(!room.host.othersNeedMarker)
    }

    @Test func leavingTheAppCostsTheFrameButNotTheSlot() {
        let room = Room()
        room.start()
        room.guest.loseFrame()
        #expect(room.guest.flowEvent(on: .match) == .realign)
        #expect(room.guestShootsHost() == nil)
        room.run(4)
        #expect(room.host.opponent?.lifeState == .untracked && room.host.othersNeedMarker)
        room.guestPose = Pose(position: Vec3(0, 1.4, 0.55), rotation: .identity)
        room.guestSeesMarker = true
        room.run(3)
        #expect(room.guest.flowEvent(on: .match) == nil)
        #expect(room.host.opponent?.lifeState != .untracked && !room.host.othersNeedMarker)
    }

    @Test func aScanThatNeverComesLeadsBackToTheLobby() {
        let room = Room()
        room.run(2)
        room.host.host?.start()
        room.run(61)
        #expect(room.guest.flowEvent(on: .sync) == .backToLobby)
        #expect(room.host.flowEvent(on: .sync) == .backToLobby)
        #expect(room.host.me.players.allSatisfy { !$0.isSynced && $0.team != .none })
    }
}

@Suite struct BotServerTests {
    @Test func onePhoneAgainstALaptop() throws {
        let time = ManualTime(500)
        let net = LoopbackNetwork(config: LoopbackConfig(delaySec: 0.02, loss: 0.02), time: time, seed: 3)
        let server = BotServer(network: HostEnd(net.host), matchId: 4, skill: 0, time: time, seed: 8)
        let phoneTime = ManualTime(20)
        let phone = MatchSession(joiningOver: LoopbackDialer(net), matchId: 4, playerGuid: UUID(), name: "P", time: phoneTime)
        // Anywhere in its own frame, looking anywhere.
        let pose = Pose(position: Vec3(4, 0.3, 2), rotation: .looking(along: Vec3(1, 0, 0)))
        func run(_ seconds: Double, until done: () -> Bool = { false }) {
            for _ in 0..<Int(seconds * 60) {
                time.advance(by: 1.0 / 60)
                phoneTime.advance(by: 1.0 / 60)
                net.poll()
                server.tick()
                phone.tick(pose: pose, tracking: .normal, isAiming: false)
                if done() { return }
            }
        }
        run(6) { phone.me.phase == .standoff }
        #expect(phone.me.phase == .standoff && !phone.needsMarker)
        #expect(phone.opponent?.isBot == true)
        run(1)
        let bot = try #require(phone.opponentPose)
        #expect(abs((bot.position - pose.position).length - 3) < 0.3)
        let turn = try #require(phone.turnToOpponentRad(from: pose))
        #expect(abs(turn) < 0.36)                                // it strafes 1 m to each side at 3 m

        var sawArm = false
        for _ in 0..<400 where phone.result == nil {
            if let there = phone.opponentPose {
                _ = phone.shoot(Ray(origin: pose.position, direction: phone.me.config.headCentre(there) - pose.position), atUptimeSec: phoneTime.nowSec)
            }
            run(0.25) { sawArm = sawArm || phone.opponentIsAiming; return false }
        }
        #expect(phone.result?.won == true)
        #expect(sawArm)
        #expect(server.director.skill > 0)
        // The laptop starts the next one by itself.
        run(10) { phone.me.phase == .standoff }
        #expect(phone.me.phase == .standoff)
    }

    @Test func aSecondPhoneIsRefused() {
        let time = ManualTime(500)
        let net = LoopbackNetwork(config: LoopbackConfig(delaySec: 0.01), time: time, seed: 3)
        let server = BotServer(network: HostEnd(net.host), matchId: 4, time: time, seed: 8)
        let phones = (0..<2).map { _ in
            MatchSession(joiningOver: LoopbackDialer(net), matchId: 4, playerGuid: UUID(), name: "", time: time)
        }
        var events: [ClientEvent] = []
        phones[1].onEvent = { events.append($0) }
        for _ in 0..<60 {
            time.advance(by: 1.0 / 60)
            net.poll()
            server.tick()
            for phone in phones { phone.tick() }
        }
        #expect(phones[0].me.playerId != nil)
        #expect(events == [.rejected(.full)])
    }
}

@Suite struct FrameAlignmentTests {
    private let truth = FrameAlignment(yawRad: -2.9, translationM: Vec3(0.4, -0.1, 2.2))

    /// 60 Hz samples of a marker 0.5 m away, with noise.
    private func solve(yawNoiseDeg: Double, posNoiseM: Double, seconds: Double = 3, seed: UInt64 = 1) -> AlignmentSolver {
        var rng = SplitMix64(seed: seed)
        func noise(_ s: Double) -> Float {                              // normal, by the central limit
            Float((0..<12).reduce(-6.0) { sum, _ in sum + Double.random(in: 0..<1, using: &rng) } * s)
        }
        var solver = AlignmentSolver()
        let local = MarkerPose(centre: Vec3(0.1, 0, -0.5), normal: Vec3(0, 0.1, 1))
        for i in 0..<Int(seconds * 60) where solver.result == nil {
            let jitter = Vec3(noise(posNoiseM), noise(posNoiseM), noise(posNoiseM))
            let seen = MarkerPose(
                centre: local.centre + jitter, normal: local.normal.rotatedY(noise(yawNoiseDeg * .pi / 180)))
            solver.add(
                inLocal: seen, inHost: MarkerPose(centre: truth.apply(local.centre), normal: truth.apply(direction: local.normal)),
                eye: .zero, hostSpeedMs: 0.01, atSec: Double(i) / 60)
        }
        return solver
    }

    @Test func thereAndBack() {
        let p = Vec3(1, 2, 3)
        #expect((truth.inverse.apply(truth.apply(p)) - p).length < 1e-5)
        let pose = Pose(position: p, rotation: .looking(along: Vec3(1, 0, 1)))
        #expect((truth.apply(pose).forward - truth.apply(direction: pose.forward)).length < 1e-5)
    }

    @Test func findsTheFrameThroughNoise() throws {
        for seed in 1...20 {
            let solver = solve(yawNoiseDeg: 0.3, posNoiseM: 0.003, seed: UInt64(seed))
            let found = try #require(solver.result)
            let yawError = (found.yawRad - truth.yawRad + .pi).truncatingRemainder(dividingBy: 2 * .pi) - .pi
            #expect(abs(yawError) < 0.5 * .pi / 180)
            let marker = Vec3(0.1, 0, -0.5)
            #expect((found.apply(marker) - truth.apply(marker)).length < 0.01)
            #expect(solver.progress == 1)
        }
    }

    @Test func tooMuchNoiseIsRefused() {
        #expect(solve(yawNoiseDeg: 2, posNoiseM: 0.003).result == nil)
        #expect(solve(yawNoiseDeg: 0.3, posNoiseM: 0.015).result == nil)
        #expect(solve(yawNoiseDeg: 2, posNoiseM: 0.003).problem == .shaky)
    }

    @Test func aSecondIsNeeded() {
        #expect(solve(yawNoiseDeg: 0, posNoiseM: 0, seconds: 0.7).result == nil)
        #expect(solve(yawNoiseDeg: 0, posNoiseM: 0, seconds: 1).result != nil)
    }

    @Test func saysWhatIsWrong() {
        func problem(distance: Float, tilt: Float = 0, speed: Double = 0) -> AlignmentProblem {
            var solver = AlignmentSolver()
            let m = MarkerPose(centre: Vec3(0, 0, -distance), normal: Vec3(0, Float(sin(Double(tilt))), Float(cos(Double(tilt)))))
            solver.add(inLocal: m, inHost: m, eye: .zero, hostSpeedMs: speed, atSec: 0)
            return solver.problem
        }
        #expect(problem(distance: 1.2) == .tooFar)
        #expect(problem(distance: 0.2) == .tooClose)
        #expect(problem(distance: 0.5, tilt: 0.6) == .tilted)
        #expect(problem(distance: 0.5, speed: 0.2) == .hostMoving)
        #expect(problem(distance: 0.5) == .shaky)
        var solver = AlignmentSolver()
        solver.notSeen(atSec: 0)
        #expect(solver.problem == .notSeen)
    }

    @Test func theMarkerFacesOutOfTheScreen() {
        // An upright phone whose rear camera looks along -Z. ARKit's camera axes: +X down.
        let upright = Quat.axisAngle(Vec3(0, 0, 1), -.pi / 2)
        let phone = Pose(position: Vec3(0, 1.4, 0), rotation: upright)
        #expect((phone.forward - Vec3(0, 0, -1)).length < 1e-5)
        let marker = MarkerPose(onScreenOf: phone, rightM: -0.022, upM: -0.045)
        #expect((marker.normal - Vec3(0, 0, 1)).length < 1e-5)
        // Seen from the front, from +Z, right is +X.
        #expect((marker.centre - Vec3(-0.022, 1.355, 0)).length < 1e-5)
    }

    @Test func markerSizeOnTheIPhone12() {
        #expect(abs(DisplayTable.points(millimetres: 60, model: "iPhone13,2", nativeScale: 3) - 362.2) < 0.1)
    }
}
