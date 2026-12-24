import Foundation

/// One connection, numbered by the transport. On the host it is **not** the player id: a
/// phone has a connection before it has a slot, and an 11th phone never gets one. `MatchHost`
/// maps peers to slots. On a client the only peer is the host, `hostPeer`.
public typealias PeerId = UInt8

public let hostPeer: PeerId = 255

/// `Core` talks to the network only through this (PLAN.md §12). It carries whole frames of
/// `MessageCodec`: reliable = a TCP frame, otherwise a UDP datagram. An implementation
///
/// - cuts the TCP stream into frames with `StreamDeframer`;
/// - delivers a UDP datagram only from the address of an open TCP connection, as that peer (§1B.9);
/// - calls every handler on one thread or actor, the one `send` is called on.
///
/// Changed from the shape in §12: `onReceive` says which path a frame came by, because the two
/// framings differ, and a connection can be closed from either side.
public protocol Transport: AnyObject {
    /// `peer` nil = every open connection. Sending to a closed peer does nothing.
    func send(_ frame: [UInt8], to peer: PeerId?, reliable: Bool)
    /// Closes the connection after what was already sent reliably has gone out. The closing
    /// side gets no `onPeerClosed`.
    func disconnect(_ peer: PeerId)
    var onReceive: ((_ from: PeerId, _ frame: [UInt8], _ reliable: Bool) -> Void)? { get set }
    var onPeerClosed: ((_ peer: PeerId) -> Void)? { get set }
}

/// A transport that works only while its owner calls it, every frame.
public protocol PolledTransport: Transport {
    /// Sends what is waiting and delivers what has arrived.
    func poll()
}

/// The client end of a real network: it can connect again (§10.4).
public protocol DialingTransport: PolledTransport {
    /// Drops the connection, with nothing in `onPeerClosed`, and opens a new one. What is
    /// sent reliably before that is open waits for it.
    func redial()
}

/// Which path a message takes (§10.1).
public enum Delivery: Sendable, Equatable {
    case reliable
    case unreliable
    /// UDP, and dropped by the receiver when not newer than the last one of its type (§10).
    case sequenced
    /// UDP and TCP; the receiver applies the first copy (docs/FEEL.md §2.2 #6).
    case both

    public func allows(reliable: Bool) -> Bool {
        switch self {
        case .reliable: reliable
        case .unreliable, .sequenced: !reliable
        case .both: true
        }
    }
}

extension MsgType {
    public var delivery: Delivery {
        switch self {
        case .hello, .welcome, .joinReject, .roster, .lifeState, .matchState, .killcamClipHeader, .lobbyVote: .reliable
        case .devicePose, .poseBatch: .sequenced
        case .clockPing, .clockPong, .shotFx: .unreliable
        // Not sequenced: a late shot is a different shot, not an old version of the newest.
        case .shot, .hit: .both
        }
    }
}

/// The UDP sequence rule of §10: per sender and message type, a message is applied only
/// if `Int16(truncatingIfNeeded: seq &- last) > 0`.
public struct SequenceFilter: Sendable {
    private struct Key: Hashable { var sender: PeerId; var type: MsgType }
    private var last: [Key: UInt16] = [:]

    public init() {}

    public static func isNewer(_ seq: UInt16, than last: UInt16) -> Bool {
        Int16(truncatingIfNeeded: seq &- last) > 0
    }

    /// The first message of a sender and type is always accepted.
    public mutating func accept(sender: PeerId, type: MsgType, sequence: UInt16) -> Bool {
        let key = Key(sender: sender, type: type)
        if let last = last[key], !Self.isNewer(sequence, than: last) { return false }
        last[key] = sequence
        return true
    }

    /// Call when the sender's connection closes: its next one counts from 0 again.
    public mutating func reset(sender: PeerId) {
        last = last.filter { $0.key.sender != sender }
    }
}

/// Applies the first copy of a `ShotMsg` or `HitMsg` and drops later ones (docs/FEEL.md §2.2 #6).
/// `shotId` counts per shooter, so the key is (shooter, shotId). The last `depth` ids of each
/// shooter are remembered (§1B.9: 64), so ids can wrap.
public struct ReliableDedupe: Sendable {
    public let depth: Int
    private var seen: [UInt8: [UInt16]] = [:]

    public init(depth: Int = 64) {
        self.depth = max(1, depth)
    }

    /// True the first time; remembers the id.
    public mutating func isFirst(shooterId: UInt8, shotId: UInt16) -> Bool {
        var ids = seen[shooterId, default: []]
        if ids.contains(shotId) { return false }
        if ids.count == depth { ids.removeFirst() }
        ids.append(shotId)
        seen[shooterId] = ids
        return true
    }

    /// Call when a shooter reconnects: a relaunched app counts its shots from 0 again, and
    /// without this its first shots would be taken for copies of its old ones.
    public mutating func reset(shooterId: UInt8) {
        seen[shooterId] = nil
    }
}

/// Why a received frame was dropped by `MessageLink`.
public enum FrameDrop: String, Sendable, CaseIterable {
    /// Could not be decoded.
    case malformed
    /// Arrived by a path its type does not use.
    case wrongPath
    /// Not newer than the last one of its type.
    case stale
}

/// Typed messages over a `Transport`, for host and client alike: framing, the path and
/// sequence number of each type, and the drop rules every receiver needs.
public final class MessageLink {
    public let transport: any Transport
    /// Decoded messages that passed the drop rules. Copies of shots and hits are not removed
    /// here; the owner does that with `ReliableDedupe` once it has checked the sender.
    public var onMessage: ((_ from: PeerId, _ message: NetMessage) -> Void)?
    /// A `hello` that could not be decoded, with the version it states. Its sender may run
    /// another protocol version, whose fields differ.
    public var onUnreadableHello: ((_ from: PeerId, _ version: UInt16) -> Void)?
    public var onPeerClosed: ((_ peer: PeerId) -> Void)?
    public private(set) var drops: [FrameDrop: Int] = [:]

    /// Peers that datagrams do not reach, or not from them: everything goes by TCP (§10.8).
    /// The client finds out, and the host learns it from a datagram message that comes by TCP.
    public private(set) var streamOnly: Set<PeerId> = []

    private var filter = SequenceFilter()
    private var nextSequence: [MsgType: UInt16] = [:]

    public init(transport: any Transport) {
        self.transport = transport
        transport.onReceive = { [weak self] peer, frame, reliable in
            self?.receive(from: peer, frame: frame, reliable: reliable)
        }
        transport.onPeerClosed = { [weak self] peer in
            self?.forget(peer)
            self?.onPeerClosed?(peer)
        }
    }

    /// Sends by the path of the message's type; `.both` sends the UDP copies first. All
    /// peers get the same sequence number.
    public func send(_ message: NetMessage, to peers: [PeerId]) {
        let delivery = message.type.delivery
        if delivery.allows(reliable: false) {
            let sequence = nextSequence[message.type, default: 0]
            nextSequence[message.type] = sequence &+ 1
            let datagram = MessageCodec.datagram(message, sequence: sequence)
            for peer in peers where !streamOnly.contains(peer) { transport.send(datagram, to: peer, reliable: false) }
        }
        let isStream = delivery.allows(reliable: true)
        if isStream || !streamOnly.isEmpty {
            let frame = MessageCodec.streamFrame(message)
            for peer in peers where isStream || streamOnly.contains(peer) { transport.send(frame, to: peer, reliable: true) }
        }
    }

    /// Until the connection to `peer` closes.
    public func useStreamOnly(for peer: PeerId) { streamOnly.insert(peer) }

    public func disconnect(_ peer: PeerId) {
        forget(peer)
        transport.disconnect(peer)
    }

    private func forget(_ peer: PeerId) {
        filter.reset(sender: peer)
        streamOnly.remove(peer)
    }

    /// False when the transport cannot connect again.
    @discardableResult
    public func redial() -> Bool {
        guard let dialer = transport as? any DialingTransport else { return false }
        forget(hostPeer)
        dialer.redial()
        return true
    }

    private func receive(from peer: PeerId, frame: [UInt8], reliable: Bool) {
        let message: NetMessage
        var sequence: UInt16 = 0
        do throws(CodecError) {
            if reliable {
                message = try MessageCodec.decode(streamFrame: frame)
            } else {
                (sequence, message) = try MessageCodec.decode(datagram: frame)
            }
        } catch {
            drops[.malformed, default: 0] += 1
            if reliable, frame.count > MessageCodec.framingBytes, frame[2] == MsgType.hello.rawValue,
               let version = HelloMsg.peekVersion(payload: frame[MessageCodec.framingBytes...]) {
                onUnreadableHello?(peer, version)
            }
            return
        }
        let delivery = message.type.delivery
        if !delivery.allows(reliable: reliable) {
            guard reliable else {
                drops[.wrongPath, default: 0] += 1
                return
            }
            streamOnly.insert(peer)
        }
        if delivery == .sequenced, !reliable, !filter.accept(sender: peer, type: message.type, sequence: sequence) {
            drops[.stale, default: 0] += 1
            return
        }
        onMessage?(peer, message)
    }
}
