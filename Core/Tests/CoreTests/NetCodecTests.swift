import Foundation
import Testing
@testable import Core

/// Random but valid messages, for round trips and truncation.
private struct MessageMaker {
    var rng: SplitMix64

    init(seed: UInt64) { rng = SplitMix64(seed: seed) }

    mutating func int<T: FixedWidthInteger>(_ range: ClosedRange<T>) -> T { T.random(in: range, using: &rng) }
    mutating func float(_ range: ClosedRange<Float> = -20...20) -> Float { Float.random(in: range, using: &rng) }
    mutating func pick<E: CaseIterable>(_: E.Type) -> E { E.allCases.randomElement(using: &rng)! }
    mutating func vec() -> Vec3 { Vec3(float(), float(), float()) }
    mutating func centimetres() -> Vec3 {
        Vec3(Float(int(Int16(-3000)...3000)) / 100, Float(int(Int16(-3000)...3000)) / 100, Float(int(Int16(-3000)...3000)) / 100)
    }
    mutating func name() -> String { ["", "Nat", "Wyatt Earp", "José", "🤠🤠🤠🤠", "sixteen bytes ok"].randomElement(using: &rng)! }
    mutating func u8() -> UInt8 { int(0...255) }
    mutating func u16() -> UInt16 { int(0...UInt16.max) }
    mutating func u32() -> UInt32 { int(0...UInt32.max) }
    mutating func flag() -> Bool { Bool.random(using: &rng) }
    mutating func id() -> UInt8 { int(0...9) }

    mutating func pose() -> DevicePoseMsg {
        DevicePoseMsg(
            playerId: id(), serverTimeMs: u32(),
            pose: Pose(position: vec(), rotation: Quat(x: float(-1...1), y: float(-1...1), z: float(-1...1), w: float(-1...1))),
            tracking: pick(TrackingQuality.self), weapon: pick(WeaponKind.self),
            isAiming: Bool.random(using: &rng), alignmentEpoch: int(0...7))
    }

    mutating func message(_ type: MsgType) -> NetMessage {
        switch type {
        case .hello:
            return .hello(HelloMsg(protocolVersion: u16(), matchId: u32(), playerGuid: UUID(), appBuild: u32(), name: name()))
        case .welcome:
            return .welcome(WelcomeMsg(playerId: id(), team: pick(Team.self), colorIndex: id(), phase: pick(MatchPhase.self), serverTimeMs: u32(), tuningRevision: u32()))
        case .joinReject:
            return .joinReject(JoinRejectMsg(reason: pick(JoinRejectReason.self)))
        case .roster:
            return .roster(RosterMsg(players: (0..<int(0...10)).map { (_: Int) in
                RosterEntry(playerId: id(), team: pick(Team.self), colorIndex: id(), lifeState: pick(LifeState.self), hp: int(0...100), kills: u8(), deaths: u8(), weapon: pick(WeaponKind.self), name: name(), wantsCount: flag(), isSynced: flag(), isBot: flag())
            }))
        case .devicePose:
            return .devicePose(pose())
        case .poseBatch:
            return .poseBatch(PoseBatchMsg(poses: (0..<int(0...10)).map { (_: Int) in pose() }))
        case .shot:
            return .shot(ShotMsg(shotId: u16(), shooterId: id(), weapon: pick(WeaponKind.self), serverTimeMs: u32(), origin: vec(), direction: vec().normalized, power: float(0...1), claimedTargetId: Bool.random(using: &rng) ? id() : noPlayer, rangeM: float(1...30), missDistanceM: float(0...1), maskFraction: u8()))
        case .hit:
            return .hit(HitMsg(shotId: u16(), shooterId: id(), targetId: id(), damage: u8(), targetHpAfter: int(0...100), killed: Bool.random(using: &rng), serverTimeMs: u32(), hitPoint: centimetres()))
        case .lifeState:
            return .lifeState(LifeStateMsg(playerId: id(), state: pick(LifeState.self), hp: int(0...100), killerId: Bool.random(using: &rng) ? id() : noPlayer, serverTimeMs: u32(), durationMs: u32()))
        case .matchState:
            return .matchState(MatchStateMsg(phase: pick(MatchPhase.self), matchId: u32(), serverTimeMs: u32(), phaseStartMs: u32(), phaseDurationMs: u32(), scoreRed: u16(), scoreBlue: u16(), killTarget: u8(), winner: pick(Team.self), endReason: pick(MatchEndReason.self), useCount: flag(), freeFrame: flag()))
        case .clockPing:
            return .clockPing(ClockPingMsg(playerId: id(), t0: Double.random(in: 0...1e6, using: &rng)))
        case .clockPong:
            return .clockPong(ClockPongMsg(t0: Double.random(in: 0...1e6, using: &rng), serverTimeSec: Double.random(in: 0...1e6, using: &rng)))
        case .killcamClipHeader:
            return .killcamClipHeader(KillcamClipHeader(clipId: u16(), ownerId: id(), victimId: id(), shotId: u16(), widthPx: 270, heightPx: 480, fps: 15, frameCount: 75, endServerTimeMs: u32(), totalBytes: u32(), chunkCount: u16()))
        case .shotFx:
            return .shotFx(ShotFxMsg(shotId: u16(), shooterId: id(), weapon: pick(WeaponKind.self), serverTimeMs: u32(), origin: vec(), end: vec()))
        case .lobbyVote:
            return .lobbyVote(LobbyVoteMsg(playerId: id(), wantsCount: flag()))
        }
    }
}

/// A transport whose incoming side the test feeds by hand.
private final class StubTransport: Transport {
    var onReceive: ((PeerId, [UInt8], Bool) -> Void)?
    var onPeerClosed: ((PeerId) -> Void)?
    var sent: [(frame: [UInt8], peer: PeerId?, reliable: Bool)] = []
    func send(_ frame: [UInt8], to peer: PeerId?, reliable: Bool) { sent.append((frame, peer, reliable)) }
    func disconnect(_ peer: PeerId) {}
}

@Suite struct NetCodecTests {
    // MARK: Sizes and round trips

    /// Payload bytes as PLAN.md states them (§10.1, §12, §1B.9).
    private func planBytes(_ message: NetMessage) -> Int {
        switch message {
        case .hello(let m): 27 + m.name.utf8.count
        case .welcome: 12
        case .joinReject: 1
        case .roster(let m): 1 + m.players.map { 10 + $0.name.utf8.count }.reduce(0, +)
        case .devicePose: 28
        case .poseBatch(let m): 4 + 28 * m.poses.count
        case .shot: 46
        case .hit: 17
        case .lifeState: 12
        case .matchState: 25
        case .clockPing: 9
        case .clockPong: 16
        case .killcamClipHeader: 22
        case .shotFx: 32
        case .lobbyVote: 2
        }
    }

    @Test(arguments: MsgType.allCases)
    func roundTripsAtThePlansSize(type: MsgType) throws {
        var make = MessageMaker(seed: UInt64(type.rawValue))
        for i in 0..<200 {
            let message = make.message(type)
            #expect(message.type == type)
            #expect(MessageCodec.payload(message).count == planBytes(message))

            let datagram = MessageCodec.datagram(message, sequence: UInt16(i))
            #expect(datagram.count == planBytes(message) + 3)
            let decoded = try MessageCodec.decode(datagram: datagram)
            #expect(decoded.message == message)
            #expect(decoded.sequence == UInt16(i))

            let frame = MessageCodec.streamFrame(message)
            #expect(frame.count == planBytes(message) + 3)
            #expect(try MessageCodec.decode(streamFrame: frame) == message)
        }
    }

    @Test func fullMessagesHaveThePlansTotals() {
        var make = MessageMaker(seed: 1)
        let entry = RosterEntry(playerId: 0, team: .red, colorIndex: 0, lifeState: .alive, hp: 100, kills: 0, deaths: 0, weapon: .fingerGun, name: "sixteen bytes ok")
        #expect(MessageCodec.payload(.roster(RosterMsg(players: Array(repeating: entry, count: 10)))).count == 261)
        let poses = (0..<10).map { _ in make.pose() }
        #expect(MessageCodec.payload(.poseBatch(PoseBatchMsg(poses: poses))).count == 284)
        // An 11th player is not sent rather than breaking the receiver.
        #expect(MessageCodec.payload(.roster(RosterMsg(players: Array(repeating: entry, count: 11)))).count == 261)
        #expect(MessageCodec.payload(.poseBatch(PoseBatchMsg(poses: poses + [poses[0]]))).count == 284)
    }

    @Test func layoutIsLittleEndianWithoutPadding() {
        let hit = NetMessage.hit(HitMsg(shotId: 0x0102, shooterId: 3, targetId: 4, damage: 10, targetHpAfter: 90, killed: true, serverTimeMs: 0x0A0B_0C0D, hitPoint: Vec3(1, -1, 2.56)))
        let payload: [UInt8] = [0x02, 0x01, 3, 4, 10, 90, 1, 0x0D, 0x0C, 0x0B, 0x0A, 100, 0, 0x9C, 0xFF, 0, 1]
        #expect(MessageCodec.datagram(hit, sequence: 0x1122) == [8, 0x22, 0x11] + payload)
        #expect(MessageCodec.streamFrame(hit) == [18, 0, 8] + payload)
    }

    @Test func enumNumbersAreThePlans() {
        #expect(PROTOCOL_VERSION == 2)
        #expect(MatchPhase.allCases.map(\.rawValue) == [0, 1, 2, 3, 4, 5, 6])
        #expect(MatchPhase.standoff.rawValue == 6)
        #expect(LifeState.disconnected.rawValue == 5)
        #expect(JoinRejectReason.allCases.map(\.rawValue) == [1, 2, 3, 4, 5])
        #expect(MsgType.hello.rawValue == 1 && MsgType.joinReject.rawValue == 3)
    }

    @Test func poseFlagsAndRotation() {
        let half = Float(0.5).squareRoot()
        let msg = DevicePoseMsg(playerId: 1, serverTimeMs: 5, pose: Pose(position: Vec3(1, 2, 3), rotation: Quat(x: 0, y: half, z: 0, w: -half)), tracking: .normal, weapon: .bow, isAiming: true, alignmentEpoch: 13)
        #expect(msg.isAiming)
        #expect(msg.alignmentEpoch == 13 % 8)
        #expect(msg.flags == 0b1011)
        #expect(abs(msg.rotation.y - half) < 1e-4 && abs(msg.rotation.w + half) < 1e-4)
    }

    @Test func longNamesAreCutAtACharacter() {
        let hello = HelloMsg(matchId: 1, playerGuid: UUID(), appBuild: 1, name: "123456789012345é")
        #expect(hello.name == "123456789012345")     // the é would end at byte 17
        #expect(HelloMsg(matchId: 1, playerGuid: UUID(), appBuild: 1, name: "🤠🤠🤠🤠🤠").name == "🤠🤠🤠🤠")
    }

    // MARK: Bad input

    @Test func badFieldsAreRefused() {
        let ping = MessageCodec.datagram(.clockPing(ClockPingMsg(playerId: 0, t0: 1)), sequence: 0)
        #expect(throws: CodecError.trailingBytes) { try MessageCodec.decode(datagram: ping + [0]) }
        #expect(throws: CodecError.unknownType(200)) { try MessageCodec.decode(datagram: [200, 0, 0]) }
        #expect(throws: CodecError.truncated) { try MessageCodec.decode(datagram: []) }
        #expect(throws: CodecError.badLength) { try MessageCodec.decode(streamFrame: [0, 0]) }
        #expect(throws: CodecError.badLength) { try MessageCodec.decode(streamFrame: [2, 0, 3, 1, 1]) }

        var slot10 = ping
        slot10[3] = 10
        #expect(throws: CodecError.invalidValue) { try MessageCodec.decode(datagram: slot10) }
        let nan = MessageCodec.datagram(.clockPing(ClockPingMsg(playerId: 0, t0: .nan)), sequence: 0)
        #expect(throws: CodecError.invalidValue) { try MessageCodec.decode(datagram: nan) }

        var hello = MessageCodec.streamFrame(.hello(HelloMsg(matchId: 1, playerGuid: UUID(), appBuild: 1, name: "ab")))
        hello[hello.count - 1] = 0xFF
        #expect(throws: CodecError.invalidString) { try MessageCodec.decode(streamFrame: hello) }
        hello[hello.count - 3] = 17
        #expect(throws: CodecError.invalidString) { try MessageCodec.decode(streamFrame: hello) }
    }

    /// 10,000 random buffers through both decoders: no crash, and every one is either counted
    /// as dropped or is, byte for byte, a valid message (a few short ones are, by luck).
    @Test func randomBuffersNeverCrash() {
        var rng = SplitMix64(seed: 99)
        let transport = StubTransport()
        let link = MessageLink(transport: transport)
        var current: [UInt8] = []
        var delivered = 0
        link.onMessage = { _, message in
            delivered += 1
            let datagram = MessageCodec.datagram(message, sequence: 0)
            #expect(datagram[0] == current[0] && datagram[3...] == current[3...])
        }
        for i in 0..<10_000 {
            current = (0..<Int.random(in: 0...300, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) }
            // Half of them get a known type and short length, to reach the field checks.
            if i % 2 == 0 {
                current = [UInt8.random(in: 1...14, using: &rng)] + current.prefix(Int.random(in: 0...60, using: &rng))
            }
            transport.onReceive?(1, current, false)
            // The same bytes as a TCP frame with a true length, so decoding gets past it.
            let frame = [UInt8(truncatingIfNeeded: current.count), UInt8(current.count >> 8)] + current
            _ = try? MessageCodec.decode(streamFrame: frame)
            _ = try? MessageCodec.decode(streamFrame: current)
        }
        #expect(delivered + link.drops.values.reduce(0, +) == 10_000)
        #expect(link.drops[.malformed, default: 0] > 9_500)
    }

    @Test func truncatedMessagesAreAllDroppedAndCounted() {
        var make = MessageMaker(seed: 7)
        let transport = StubTransport()
        let link = MessageLink(transport: transport)
        link.onMessage = { _, message in Issue.record("decoded a cut-off \(message.type)") }
        for i in 0..<1000 {
            let message = make.message(MsgType.allCases[i % MsgType.allCases.count])
            let reliable = i % 2 == 0
            let whole = reliable ? MessageCodec.streamFrame(message) : MessageCodec.datagram(message, sequence: 1)
            transport.onReceive?(1, Array(whole.prefix(make.int(0...(whole.count - 1)))), reliable)
        }
        #expect(link.drops == [.malformed: 1000])
    }

    @Test func messagesOnTheWrongPathAreDropped() {
        let transport = StubTransport()
        let link = MessageLink(transport: transport)
        link.onMessage = { _, _ in Issue.record("delivered") }
        transport.onReceive?(1, MessageCodec.datagram(.joinReject(JoinRejectMsg(reason: .full)), sequence: 0), false)
        #expect(link.drops == [.wrongPath: 1])
    }

    // MARK: Stream, sequence, dedupe

    @Test func deframerCutsAnyPieces() throws {
        var make = MessageMaker(seed: 3)
        let messages = (0..<60).map { make.message(MsgType.allCases[$0 % 13]) }
        let stream = messages.flatMap(MessageCodec.streamFrame)
        for size in [1, 2, 7, 1000, stream.count] {
            var deframer = StreamDeframer()
            var decoded: [NetMessage] = []
            for start in stride(from: 0, to: stream.count, by: size) {
                for frame in try deframer.append(stream[start..<min(start + size, stream.count)]) {
                    decoded.append(try MessageCodec.decode(streamFrame: frame))
                }
            }
            #expect(decoded == messages)
            #expect(deframer.pendingBytes == 0)
        }
        var broken = StreamDeframer()
        #expect(throws: CodecError.badLength) { try broken.append([0, 0, 1]) }
    }

    @Test func sequenceRuleSurvivesTheWrap() {
        var filter = SequenceFilter()
        func accept(_ seq: UInt16, _ sender: PeerId = 1, _ type: MsgType = .devicePose) -> Bool {
            filter.accept(sender: sender, type: type, sequence: seq)
        }
        #expect(accept(65_534))
        #expect(!accept(65_534))
        #expect(accept(65_535))
        #expect(accept(0))
        #expect(!accept(65_535))
        #expect(accept(5))
        #expect(!accept(3))
        // Other senders and types count separately, and a closed connection is forgotten.
        #expect(accept(3, 2))
        #expect(accept(3, 1, .poseBatch))
        filter.reset(sender: 1)
        #expect(accept(0))
        #expect(!accept(2, 2))
    }

    @Test func dedupeRemembersTheLast64PerShooter() {
        var dedupe = ReliableDedupe()
        func isFirst(_ shooter: UInt8, _ shot: UInt16) -> Bool { dedupe.isFirst(shooterId: shooter, shotId: shot) }
        for id in 0..<64 { #expect(isFirst(1, UInt16(id))) }
        #expect(!isFirst(1, 0))
        #expect(isFirst(2, 0))
        #expect(isFirst(1, 64))      // pushes out 0
        #expect(!isFirst(1, 1))
        #expect(isFirst(1, 0))
        dedupe.reset(shooterId: 1)
        #expect(isFirst(1, 64))
    }
}

@Suite struct LoopbackTransportTests {
    /// Sends `count` numbered frames 50 ms apart; returns (number, arrival time) in order.
    private func run(_ config: LoopbackConfig, count: Int = 2000, reliable: Bool, seed: UInt64 = 5) -> [(n: Int, at: Double)] {
        let time = ManualTime(100)
        let net = LoopbackNetwork(config: config, time: time, seed: seed)
        let client = net.connect()
        var got: [(Int, Double)] = []
        net.host.onReceive = { peer, frame, path in
            #expect(peer == client.peerOnHost && path == reliable)
            got.append((Int(frame[0]) | Int(frame[1]) << 8, time.nowSec))
        }
        for step in 0..<(count * 10 + 200) {
            if step % 10 == 0, step / 10 < count {
                let n = step / 10
                client.send([UInt8(n & 255), UInt8(n >> 8)], to: nil, reliable: reliable)
            }
            time.advance(by: 0.005)
            net.poll()
        }
        #expect(net.inFlight == 0)
        return got
    }

    @Test func delayIsKept() {
        let got = run(LoopbackConfig(delaySec: 0.020), count: 50, reliable: false)
        #expect(got.map(\.n) == Array(0..<50))
        for (n, at) in got { #expect(abs(at - (100 + Double(n) * 0.05 + 0.020)) < 0.0051) }
    }

    @Test func datagramsAreLostAndReordered() {
        let got = run(LoopbackConfig(delaySec: 0.050, loss: 0.05, reorder: 0.05), reliable: false)
        #expect((1860...1940).contains(got.count))              // 5 % of 2000 = 100 +/- 4 sigma
        let overtaken = zip(got, got.dropFirst()).count { $0.n > $1.n }
        #expect((50...140).contains(overtaken))
        #expect(Set(got.map(\.n)).count == got.count)
    }

    @Test func reliableFramesAllArriveInOrder() {
        let got = run(LoopbackConfig(delaySec: 0.050, jitterSec: 0.040, loss: 0.05, reorder: 0.05), reliable: true)
        #expect(got.map(\.n) == Array(0..<2000))
        #expect(got.contains { $0.at - (100 + Double($0.n) * 0.05) > 0.2 })   // some were retransmitted
    }

    @Test func sameSeedSameRun() {
        let config = LoopbackConfig(delaySec: 0.05, jitterSec: 0.02, loss: 0.1, reorder: 0.1)
        let a = run(config, count: 300, reliable: false, seed: 1)
        let b = run(config, count: 300, reliable: false, seed: 1)
        let c = run(config, count: 300, reliable: false, seed: 2)
        #expect(a.elementsEqual(b) { $0 == $1 })
        #expect(!a.elementsEqual(c) { $0 == $1 })
    }

    @Test func closingDeliversWhatWasSentFirst() {
        let time = ManualTime()
        let net = LoopbackNetwork(config: LoopbackConfig(delaySec: 0.05, jitterSec: 0.04), time: time, seed: 1)
        let client = net.connect()
        var events: [String] = []
        client.onReceive = { _, frame, _ in events.append("frame \(frame[0])") }
        client.onPeerClosed = { events.append("closed \($0)") }
        net.host.onPeerClosed = { _ in events.append("host told of its own close") }
        for i in 0..<5 { net.host.send([UInt8(i)], to: client.peerOnHost, reliable: true) }
        net.host.disconnect(client.peerOnHost)
        net.host.send([9], to: client.peerOnHost, reliable: true)
        time.advance(by: 1)
        net.poll()
        #expect(events == ["frame 0", "frame 1", "frame 2", "frame 3", "frame 4", "closed 255"])
        client.send([1], to: nil, reliable: true)
        #expect(net.inFlight == 0)
    }
}

@Suite struct ServerClockTests {
    /// Runs a clock against a host whose uptime is `offset` ahead. `rtt` gives the way there
    /// and back per ping, nil = lost.
    private func run(_ clock: inout ServerClock, time: ManualTime, offset: (Double) -> Double, seconds: Double, trip: (Int) -> (Double, Double)?) -> Int {
        var pings = 0
        var pongs: [(due: Double, msg: ClockPongMsg)] = []
        let end = time.nowSec + seconds
        while time.nowSec < end {
            let now = time.nowSec
            for pong in pongs where pong.due <= now { clock.receive(pong.msg, nowSec: now) }
            pongs.removeAll { $0.due <= now }
            if let t0 = clock.poll(nowSec: now) {
                if let (there, back) = trip(pings) {
                    pongs.append((now + there + back, ClockPongMsg(t0: t0, serverTimeSec: now + there + offset(now + there))))
                }
                pings += 1
            }
            time.advance(by: 0.001)
        }
        return pings
    }

    @Test func burstOfEightTakesTheMedian() throws {
        let time = ManualTime(50)
        var clock = ServerClock()
        #expect(clock.serverTimeMs(localSec: 50) == nil)
        // Two very lopsided trips do not move the median.
        let pings = run(&clock, time: time, offset: { _ in 1234.5 }, seconds: 1.0) { $0 == 2 || $0 == 5 ? (0.150, 0.005) : (0.010, 0.010) }
        #expect(pings == 8)
        let offset = try #require(clock.offsetSec)
        #expect(abs(offset - 1234.5) < 0.0015)
        let ms = try #require(clock.serverTimeMs(localSec: 60))
        #expect(abs(ServerTime.difference(ms, 1_294_500)) <= 2)
    }

    @Test func lostPingsDoNotBlockTheSync() throws {
        let time = ManualTime()
        var clock = ServerClock()
        _ = run(&clock, time: time, offset: { _ in -20 }, seconds: 2) { $0 % 2 == 0 ? nil : (0.01, 0.01) }
        #expect(abs(try #require(clock.offsetSec) + 20) < 0.0015)

        // A whole burst lost: it starts over.
        var unlucky = ServerClock()
        let start = ManualTime()
        let pings = run(&unlucky, time: start, offset: { _ in 3 }, seconds: 3) { $0 < 8 ? nil : (0.01, 0.01) }
        #expect(pings == 16)
        #expect(abs(try #require(unlucky.offsetSec) - 3) < 0.0015)
    }

    @Test func laterPingsSlewByAtMostTwoMilliseconds() throws {
        let time = ManualTime()
        var clock = ServerClock()
        // The host's clock jumps 1 s after the burst; the estimate follows 2 ms per 5 s.
        _ = run(&clock, time: time, offset: { $0 < 2 ? 10 : 11 }, seconds: 2) { _ in (0.01, 0.01) }
        let before = try #require(clock.offsetSec)
        let pings = run(&clock, time: time, offset: { $0 < 2 ? 10 : 11 }, seconds: 20) { _ in (0.01, 0.01) }
        #expect(pings == 4)
        #expect(abs(try #require(clock.offsetSec) - before - 0.008) < 1e-6)
    }

    @Test func strayPongsAreIgnored() {
        var clock = ServerClock()
        clock.receive(ClockPongMsg(t0: 1, serverTimeSec: 99), nowSec: 2)
        let t0 = clock.poll(nowSec: 5)
        #expect(t0 == 5)
        for _ in 0..<20 { clock.receive(ClockPongMsg(t0: 5, serverTimeSec: 1e300), nowSec: 5.01) }
        #expect(clock.offsetSec == nil)
    }

    @Test func serverTimeWraps() {
        #expect(ServerTime.ms(fromSec: 4_294_967.296) == 0)
        #expect(ServerTime.ms(fromSec: 4_294_967.396) == 100)
        #expect(ServerTime.difference(100, UInt32.max - 99) == 200)
        #expect(ServerTime.difference(UInt32.max - 99, 100) == -200)
        #expect(ServerTime.ms(fromSec: .infinity) == 0 && ServerTime.ms(fromSec: .nan) == 0 && ServerTime.ms(fromSec: 1e300) == 0)
    }
}
