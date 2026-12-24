import Foundation

/// Any message, after decoding.
public enum NetMessage: Sendable, Equatable {
    case hello(HelloMsg)
    case welcome(WelcomeMsg)
    case joinReject(JoinRejectMsg)
    case roster(RosterMsg)
    case devicePose(DevicePoseMsg)
    case poseBatch(PoseBatchMsg)
    case shot(ShotMsg)
    case hit(HitMsg)
    case lifeState(LifeStateMsg)
    case matchState(MatchStateMsg)
    case clockPing(ClockPingMsg)
    case clockPong(ClockPongMsg)
    case killcamClipHeader(KillcamClipHeader)
    case shotFx(ShotFxMsg)
    case lobbyVote(LobbyVoteMsg)

    public var body: any WireMessage {
        switch self {
        case .hello(let m): m
        case .welcome(let m): m
        case .joinReject(let m): m
        case .roster(let m): m
        case .devicePose(let m): m
        case .poseBatch(let m): m
        case .shot(let m): m
        case .hit(let m): m
        case .lifeState(let m): m
        case .matchState(let m): m
        case .clockPing(let m): m
        case .clockPong(let m): m
        case .killcamClipHeader(let m): m
        case .shotFx(let m): m
        case .lobbyVote(let m): m
        }
    }

    public var type: MsgType { Swift.type(of: body).msgType }

    init(type: MsgType, from r: inout ByteReader) throws(CodecError) {
        switch type {
        case .hello: self = .hello(try HelloMsg(from: &r))
        case .welcome: self = .welcome(try WelcomeMsg(from: &r))
        case .joinReject: self = .joinReject(try JoinRejectMsg(from: &r))
        case .roster: self = .roster(try RosterMsg(from: &r))
        case .devicePose: self = .devicePose(try DevicePoseMsg(from: &r))
        case .poseBatch: self = .poseBatch(try PoseBatchMsg(from: &r))
        case .shot: self = .shot(try ShotMsg(from: &r))
        case .hit: self = .hit(try HitMsg(from: &r))
        case .lifeState: self = .lifeState(try LifeStateMsg(from: &r))
        case .matchState: self = .matchState(try MatchStateMsg(from: &r))
        case .clockPing: self = .clockPing(try ClockPingMsg(from: &r))
        case .clockPong: self = .clockPong(try ClockPongMsg(from: &r))
        case .killcamClipHeader: self = .killcamClipHeader(try KillcamClipHeader(from: &r))
        case .shotFx: self = .shotFx(try ShotFxMsg(from: &r))
        case .lobbyVote: self = .lobbyVote(try LobbyVoteMsg(from: &r))
        }
    }
}

/// Framing of PLAN.md §10.1 and §12, little-endian:
///
///     UDP datagram   [UInt8 type][UInt16 sequence][payload]
///     TCP frame      [UInt16 length][UInt8 type][payload]     length = 1 + payload bytes
public enum MessageCodec {
    /// Bytes added to a payload, the same on both paths.
    public static let framingBytes = 3

    public static func payload(_ message: NetMessage) -> [UInt8] {
        var w = ByteWriter()
        message.body.write(to: &w)
        return w.bytes
    }

    public static func datagram(_ message: NetMessage, sequence: UInt16) -> [UInt8] {
        var w = ByteWriter()
        w.write(message.type)
        w.write(sequence)
        message.body.write(to: &w)
        return w.bytes
    }

    public static func streamFrame(_ message: NetMessage) -> [UInt8] {
        let body = payload(message)
        var w = ByteWriter(capacity: body.count + framingBytes)
        w.write(UInt16(body.count + 1))   // the largest message here is 284 bytes
        w.write(message.type)
        w.write(raw: body)
        return w.bytes
    }

    public static func decode(datagram: [UInt8]) throws(CodecError) -> (sequence: UInt16, message: NetMessage) {
        var r = ByteReader(datagram)
        let type = try readType(&r)
        let sequence = try r.readUInt16()
        return (sequence, try finish(type, &r))
    }

    /// `frame` is one whole TCP frame, as `StreamDeframer` cuts them.
    public static func decode(streamFrame frame: [UInt8]) throws(CodecError) -> NetMessage {
        var r = ByteReader(frame)
        let length = Int(try r.readUInt16())
        guard length >= 1 else { throw .badLength }
        guard length <= r.remaining else { throw .truncated }
        guard length == r.remaining else { throw .badLength }
        let type = try readType(&r)
        return try finish(type, &r)
    }

    private static func readType(_ r: inout ByteReader) throws(CodecError) -> MsgType {
        let raw = try r.readUInt8()
        guard let type = MsgType(rawValue: raw) else { throw .unknownType(raw) }
        return type
    }

    private static func finish(_ type: MsgType, _ r: inout ByteReader) throws(CodecError) -> NetMessage {
        let message = try NetMessage(type: type, from: &r)
        guard r.remaining == 0 else { throw .trailingBytes }
        return message
    }
}

/// Cuts a TCP byte stream, which arrives in arbitrary pieces, into whole frames.
public struct StreamDeframer: Sendable {
    private var buffer: [UInt8] = []

    public init() {}

    /// Bytes held back because their frame is not complete yet.
    public var pendingBytes: Int { buffer.count }

    /// Adds received bytes and returns every frame now complete, length field included.
    /// Throws `badLength` on a zero length: the stream is out of step and must be closed.
    public mutating func append(_ bytes: some Sequence<UInt8>) throws(CodecError) -> [[UInt8]] {
        buffer.append(contentsOf: bytes)
        var frames: [[UInt8]] = []
        var start = 0
        while buffer.count - start >= 2 {
            let length = Int(buffer[start]) | Int(buffer[start + 1]) << 8
            guard length >= 1 else { throw .badLength }
            let end = start + 2 + length
            guard buffer.count >= end else { break }
            frames.append(Array(buffer[start..<end]))
            start = end
        }
        buffer.removeFirst(start)
        return frames
    }
}
