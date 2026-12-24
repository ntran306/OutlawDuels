import Core
import Foundation
import Testing
@testable import CoreSockets

private let home = IPv4(127, 0, 0, 1)

/// Real sockets take real time: polls until `done`, at most `seconds`.
private func wait(_ tick: () -> Void, seconds: Double = 5, until done: () -> Bool) -> Bool {
    let end = ProcessInfo.processInfo.systemUptime + seconds
    while ProcessInfo.processInfo.systemUptime < end {
        tick()
        if done() { return true }
        Thread.sleep(forTimeInterval: 0.002)
    }
    return done()
}

private final class Inbox {
    var frames: [(peer: PeerId, frame: [UInt8], reliable: Bool)] = []
    var closed: [PeerId] = []
    func listen(to t: SocketTransport) {
        t.onReceive = { [unowned self] in frames.append(($0, $1, $2)) }
        t.onPeerClosed = { [unowned self] in closed.append($0) }
    }
}

/// Each test has its own ports; the tests run one after another all the same, because they
/// share the machine's time.
@Suite(.serialized) struct SocketTransportTests {
    @Test func framesGoBothWaysOnBothPaths() throws {
        let host = try SocketTransport(hostingOn: 41_100)
        let client = SocketTransport(joining: home, port: 41_100)
        let atHost = Inbox(), atClient = Inbox()
        atHost.listen(to: host)
        atClient.listen(to: client)
        let tick = { client.poll(); host.poll() }

        // Sent before the connection stands; waits for it.
        client.send([3, 0, 1, 2, 3], to: hostPeer, reliable: true)
        #expect(wait(tick) { atHost.frames.count == 1 })
        #expect(atHost.frames.first?.frame == [3, 0, 1, 2, 3] && atHost.frames.first?.reliable == true)
        let peer = try #require(atHost.frames.first?.peer)

        client.send([9, 9], to: nil, reliable: false)
        #expect(wait(tick) { atHost.frames.count == 2 })
        #expect(atHost.frames.last?.frame == [9, 9] && atHost.frames.last?.reliable == false && atHost.frames.last?.peer == peer)

        host.send([7], to: peer, reliable: false)
        host.send([1, 0, 5], to: nil, reliable: true)
        #expect(wait(tick) { atClient.frames.count == 2 })
        #expect(atClient.frames.allSatisfy { $0.peer == hostPeer })
    }

    @Test func aLongStreamArrivesWholeAndInOrder() throws {
        let host = try SocketTransport(hostingOn: 41_110)
        let client = SocketTransport(joining: home, port: 41_110)
        let atHost = Inbox(), atClient = Inbox()
        atHost.listen(to: host)
        atClient.listen(to: client)
        var sent = 0
        let ok = wait({
            // 200 kB in frames of 1 kB, 50 at once: more than the system's buffers take, and
            // few enough turns for a busy machine, whose short sleeps are long.
            for _ in 0..<50 where sent < 200 {
                client.send([0xE8, 0x03] + [UInt8](repeating: UInt8(sent), count: 1000), to: hostPeer, reliable: true)
                sent += 1
            }
            client.poll()
            host.poll()
        }) { atHost.frames.count == 200 }
        #expect(ok, "\(atHost.frames.count) of \(sent) arrived, closed at the client: \(atClient.closed)")
        #expect(atHost.frames.enumerated().allSatisfy { $1.frame.count == 1002 && $1.frame[2] == UInt8($0) })
    }

    @Test func theLastWordArrivesBeforeTheClose() throws {
        let host = try SocketTransport(hostingOn: 41_120)
        let client = SocketTransport(joining: home, port: 41_120)
        let atHost = Inbox(), atClient = Inbox()
        atHost.listen(to: host)
        atClient.listen(to: client)
        let tick = { client.poll(); host.poll() }
        client.send([1, 0, 1], to: hostPeer, reliable: true)
        #expect(wait(tick) { !atHost.frames.isEmpty })
        // Unread bytes at the host must not turn its close into a reset.
        client.send([1, 0, 2], to: hostPeer, reliable: true)
        host.send([1, 0, 3], to: atHost.frames[0].peer, reliable: true)
        host.disconnect(atHost.frames[0].peer)
        #expect(wait(tick) { !atClient.closed.isEmpty })
        #expect(atClient.frames.map(\.frame) == [[1, 0, 3]])
        #expect(atHost.closed.isEmpty)
        #expect(atHost.frames.count == 1)
    }

    @Test func aStrangersDatagramIsDropped() throws {
        let host = try SocketTransport(hostingOn: 41_130)
        let atHost = Inbox()
        atHost.listen(to: host)
        let stranger = try Socket(datagram: true)
        defer { stranger.close() }
        stranger.send([1, 2, 3], to: Endpoint(home, port: 41_130))
        #expect(wait({ host.poll() }) { host.strangers == 1 })
        #expect(atHost.frames.isEmpty)
    }

    @Test func nobodyListeningIsReported() {
        let client = SocketTransport(joining: home, port: 41_140)
        let inbox = Inbox()
        inbox.listen(to: client)
        #expect(wait({ client.poll() }) { inbox.closed == [hostPeer] })
    }

    @Test func aPortInUseIsAnError() throws {
        let first = try SocketTransport(hostingOn: 41_150)
        #expect(throws: SocketError.self) { try SocketTransport(hostingOn: 41_150) }
        first.shutDown()
        _ = try SocketTransport(hostingOn: 41_150)
    }

    @Test func nonsenseOnTheStreamClosesIt() throws {
        let host = try SocketTransport(hostingOn: 41_160)
        let client = SocketTransport(joining: home, port: 41_160)
        let atHost = Inbox(), atClient = Inbox()
        atHost.listen(to: host)
        atClient.listen(to: client)
        client.send([0, 0, 0, 0], to: hostPeer, reliable: true)          // a frame of length 0
        #expect(wait({ client.poll(); host.poll() }) { !atClient.closed.isEmpty })
        #expect(atHost.closed.count == 1)
    }
}

/// Two whole phones over the machine's own network, faster than play but in real time.
@Suite(.serialized) struct NetworkDuelTests {
    private func tuning() -> Tuning {
        var t = Tuning()
        t.respawnWaitS = 0.1
        t.spawnProtectS = 0.1
        t.botKillcamS = 0.1
        return t
    }

    /// Runs both phones; the guest scans, then they stand 3 m apart.
    private final class Duel {
        let host: MatchSession
        var guest: MatchSession
        let port: UInt16
        let guid = UUID()
        let t: Tuning
        var hostPose = Pose(position: Vec3(0, 1.4, 0), rotation: .identity)
        var guestPose = Pose(position: Vec3(0, 1.4, 0.55), rotation: .identity)
        var scans = true
        var events: [ClientEvent] = []

        init(port: UInt16, _ t: Tuning) throws {
            self.port = port
            self.t = t
            host = MatchSession(hostingOn: try SocketTransport(hostingOn: port), matchId: 3, playerGuid: UUID(), name: "H", tuning: t)
            guest = MatchSession(joiningOver: SocketTransport(joining: home, port: port), matchId: 3, playerGuid: guid, name: "G", tuning: t)
            guest.onEvent = { [unowned self] in events.append($0) }
        }

        func tick() {
            host.tick(pose: hostPose, tracking: .normal, isAiming: false)
            guest.markerSeen(
                scans ? MarkerPose(onScreenOf: hostPose, rightM: -0.022, upM: -0.045) : nil,
                eye: guestPose.position, atUptimeSec: guest.clock.nowSec)
            guest.tick(pose: guestPose, tracking: .normal, isAiming: false)
        }

        func toTheStandoff() -> Bool {
            guard wait(tick, until: { host.me.players.count == 2 && guest.me.players.count == 2 }) else { return false }
            host.host?.start()
            guard wait(tick, until: { guest.me.phase == .standoff }) else { return false }
            guestPose = Pose(position: Vec3(0, 1.4, -3), rotation: .looking(along: Vec3(0, 0, 1)))
            return wait(tick, seconds: 1) { false } || true
        }

        func guestShoots() -> ShotResult? {
            guard let there = guest.opponentPose else { return nil }
            return guest.shoot(
                Ray(origin: guestPose.position, direction: guest.me.config.headCentre(there) - guestPose.position),
                atUptimeSec: guest.clock.nowSec)
        }
    }

    @Test func aDuelToFive() throws {
        var t = tuning()
        t.gunBaseDamage = 60
        let duel = try Duel(port: 41_200, t)
        #expect(duel.toTheStandoff())
        var next = 0.0
        let ended = wait({
            duel.tick()
            let now = duel.guest.clock.nowSec
            if now >= next, duel.guestShoots() != nil { next = now + 0.16 }
        }, seconds: 25) { duel.guest.result != nil && duel.host.result != nil }
        #expect(ended)
        #expect(duel.guest.result?.won == true && duel.host.result?.won == false)
        #expect(duel.guest.myKills == 5 && duel.host.opponentKills == 5)
        // Every shot was sent twice; the host counted one.
        #expect(duel.host.host?.shotRejects[.rayMissesTarget] == nil)
        #expect((duel.host.host?.shotRejects[.duplicate] ?? 0) > 0)
    }

    @Test func aRelaunchedPhoneIsBackInThreeSeconds() throws {
        let duel = try Duel(port: 41_210, tuning())
        #expect(duel.toTheStandoff())
        var next = 0.0
        #expect(wait({
            duel.tick()
            let now = duel.guest.clock.nowSec
            if now >= next, duel.guestShoots() != nil { next = now + 0.16 }
        }, seconds: 20) { duel.guest.myKills == 1 })

        // The app dies: its sockets go, nothing is said.
        duel.guest = MatchSession(
            joiningOver: SocketTransport(joining: home, port: duel.port), matchId: 3, playerGuid: duel.guid, name: "G", tuning: duel.t)
        #expect(wait(duel.tick, seconds: 3) { duel.guest.me.me?.kills == 1 && duel.guest.me.matchState?.phase == .live })
        #expect(duel.host.opponentKills == 1)
    }

    @Test func aWrongMatchNumberIsToldWhy() throws {
        let network = try SocketTransport(hostingOn: 41_220)
        let host = MatchSession(hostingOn: network, matchId: 3, playerGuid: UUID(), name: "H")
        let guest = MatchSession(joiningOver: SocketTransport(joining: home, port: 41_220), matchId: 4, playerGuid: UUID(), name: "G")
        var events: [ClientEvent] = []
        guest.onEvent = { events.append($0) }
        #expect(wait({ host.tick(); guest.tick() }) { !events.isEmpty })
        #expect(events == [.rejected(.wrongMatch)])
    }

    @Test func aHostThatLeavesIsNotWaitedFor() throws {
        let duel = try Duel(port: 41_230, tuning())
        #expect(duel.toTheStandoff())
        duel.host.leave()
        #expect(wait(duel.tick, seconds: 2) { duel.guest.me.isClosed })
        #expect(duel.events.last == .rejected(.hostLeft))
    }
}

@Suite struct LocalNetworkTests {
    @Test func theNeighbourIsAnotherDevice() {
        #expect(LocalNetwork.neighbour(of: IPv4(192, 168, 1, 20)) == IPv4(192, 168, 1, 19))
        #expect(LocalNetwork.neighbour(of: IPv4(172, 20, 10, 1)) == IPv4(172, 20, 10, 2))
    }

    /// Port 9 of this very machine, as its neighbour: nothing may arrive there.
    @Test func askingSendsNothing() throws {
        let listener = try Socket(datagram: true)
        defer { listener.close() }
        guard (try? listener.bind(Endpoint(home, port: 9), reuse: false)) != nil else { return }   // needs rights on Linux
        LocalNetwork.ask(from: IPv4(127, 0, 0, 2))
        Thread.sleep(forTimeInterval: 0.05)
        var buffer = [UInt8](repeating: 0, count: 16)
        #expect(listener.receiveDatagram(into: &buffer) == nil)
    }
}
