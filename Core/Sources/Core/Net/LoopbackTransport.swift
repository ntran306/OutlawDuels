import Foundation

/// How the simulated network behaves. Defaults: §1B.4.
public struct LoopbackConfig: Sendable, Equatable {
    public var delaySec: Double
    /// Added to the delay, uniform in -jitter...+jitter.
    public var jitterSec: Double
    /// 0...1. A lost datagram is gone; a lost reliable frame arrives `retransmitSec` later.
    public var loss: Double
    /// 0...1. A reordered datagram arrives `reorderSec` late, behind the ones sent after it.
    public var reorder: Double = 0
    /// Longer than the 50 ms between poses, so a reordered pose really is overtaken (T).
    public var reorderSec: Double = 0.060
    /// What a lost TCP segment costs (T).
    public var retransmitSec: Double = 0.200
    /// Extra delay of every reliable frame, to test a held-back TCP path.
    public var reliableExtraDelaySec: Double = 0

    public init(tuning t: Tuning = Tuning()) {
        self.init(delaySec: t.loopbackDelayMs / 1000, jitterSec: t.loopbackJitterMs / 1000, loss: t.loopbackLossPct / 100)
    }

    public init(delaySec: Double, jitterSec: Double = 0, loss: Double = 0, reorder: Double = 0) {
        self.delaySec = delaySec
        self.jitterSec = jitterSec
        self.loss = loss
        self.reorder = reorder
    }
}

/// An in-memory network in the shape of a match: one host and any number of clients. The
/// same seed and calls give the same run. Nothing is delivered until `poll()`.
///
///     let net = LoopbackNetwork(time: time, seed: 1)
///     let client = net.connect()          // the host sees it as `client.peerOnHost`
public final class LoopbackNetwork {
    fileprivate enum Content { case frame([UInt8], reliable: Bool), close }
    fileprivate struct Packet {
        var dueSec: Double
        var order: UInt64
        var link: LoopbackTransport     // the client end
        var toHost: Bool
        var content: Content
    }

    public var config: LoopbackConfig
    public let host: LoopbackTransport
    private let time: any TimeSource
    private var rng: SplitMix64
    private var packets: [Packet] = []
    private var nextOrder: UInt64 = 0
    fileprivate var clients: [PeerId: LoopbackTransport] = [:]
    private var nextPeer: PeerId = 0

    public init(config: LoopbackConfig = LoopbackConfig(), time: any TimeSource, seed: UInt64) {
        self.config = config
        self.time = time
        rng = SplitMix64(seed: seed)
        host = LoopbackTransport(peerOnHost: hostPeer)
        host.network = self
    }

    /// A new connection to the host. At most 254 at once.
    public func connect() -> LoopbackTransport {
        while clients[nextPeer] != nil || nextPeer == hostPeer { nextPeer &+= 1 }
        let client = LoopbackTransport(peerOnHost: nextPeer)
        client.network = self
        clients[nextPeer] = client
        nextPeer &+= 1
        return client
    }

    /// Delivers everything due by now, in order of arrival. What a handler sends waits for
    /// the next call.
    public func poll() {
        let now = time.nowSec
        let due = packets.filter { $0.dueSec <= now }.sorted { ($0.dueSec, $0.order) < ($1.dueSec, $1.order) }
        packets.removeAll { $0.dueSec <= now }
        for packet in due { deliver(packet) }
    }

    /// Frames on their way.
    public var inFlight: Int { packets.count }

    private func deliver(_ packet: Packet) {
        let client = packet.link
        guard client.isOpen else { return }
        let receiver = packet.toHost ? host : client
        let from = packet.toHost ? client.peerOnHost : hostPeer
        switch packet.content {
        case .frame(let bytes, let reliable):
            // Once a side has closed, it hears nothing more.
            guard packet.toHost ? !client.closedByHost : !client.closedByClient else { return }
            receiver.onReceive?(from, bytes, reliable)
        case .close:
            client.isOpen = false
            clients[client.peerOnHost] = nil
            let receiverClosedToo = packet.toHost ? client.closedByHost : client.closedByClient
            if !receiverClosedToo { receiver.onPeerClosed?(from) }
        }
    }

    fileprivate func enqueue(_ frame: [UInt8], link: LoopbackTransport, toHost: Bool, reliable: Bool) {
        guard link.isOpen, !(toHost ? link.closedByClient : link.closedByHost) else { return }
        let lost = chance(config.loss)
        if lost && !reliable { return }
        var due = time.nowSec + latency()
        if reliable {
            if lost { due += config.retransmitSec }
            due += config.reliableExtraDelaySec
        } else if chance(config.reorder) {
            due += config.reorderSec
        }
        push(.frame(frame, reliable: reliable), due: due, link: link, toHost: toHost, inOrder: reliable)
    }

    fileprivate func close(_ link: LoopbackTransport, byHost: Bool) {
        guard link.isOpen, !(byHost ? link.closedByHost : link.closedByClient) else { return }
        if byHost { link.closedByHost = true } else { link.closedByClient = true }
        push(.close, due: time.nowSec + latency(), link: link, toHost: !byHost, inOrder: true)
    }

    /// `inOrder`: like TCP, never before what was sent earlier in the same direction.
    private func push(_ content: Content, due: Double, link: LoopbackTransport, toHost: Bool, inOrder: Bool) {
        var due = due
        if inOrder {
            if toHost {
                due = max(due, link.lastReliableToHostSec)
                link.lastReliableToHostSec = due
            } else {
                due = max(due, link.lastReliableToClientSec)
                link.lastReliableToClientSec = due
            }
        }
        packets.append(Packet(dueSec: due, order: nextOrder, link: link, toHost: toHost, content: content))
        nextOrder += 1
    }

    private func latency() -> Double {
        guard config.jitterSec > 0 else { return max(0, config.delaySec) }
        return max(0, config.delaySec + Double.random(in: -config.jitterSec...config.jitterSec, using: &rng))
    }

    private func chance(_ p: Double) -> Bool {
        p > 0 && Double.random(in: 0..<1, using: &rng) < p
    }
}

/// One end of a `LoopbackNetwork`. The network must outlive it.
public final class LoopbackTransport: Transport {
    public var onReceive: ((PeerId, [UInt8], Bool) -> Void)?
    public var onPeerClosed: ((PeerId) -> Void)?
    /// How the host numbers this client; `hostPeer` for the host's own end.
    public let peerOnHost: PeerId

    fileprivate weak var network: LoopbackNetwork?
    fileprivate var isOpen = true
    fileprivate var closedByHost = false
    fileprivate var closedByClient = false
    fileprivate var lastReliableToHostSec = 0.0
    fileprivate var lastReliableToClientSec = 0.0

    fileprivate init(peerOnHost: PeerId) {
        self.peerOnHost = peerOnHost
    }

    private var isHost: Bool { peerOnHost == hostPeer }

    public func send(_ frame: [UInt8], to peer: PeerId?, reliable: Bool) {
        guard let network else { return }
        guard isHost else {
            if peer == nil || peer == hostPeer {
                network.enqueue(frame, link: self, toHost: true, reliable: reliable)
            }
            return
        }
        if let peer {
            guard let client = network.clients[peer] else { return }
            network.enqueue(frame, link: client, toHost: false, reliable: reliable)
        } else {
            // Sorted, so a seed always gives the same run.
            for (_, client) in network.clients.sorted(by: { $0.key < $1.key }) {
                network.enqueue(frame, link: client, toHost: false, reliable: reliable)
            }
        }
    }

    public func disconnect(_ peer: PeerId) {
        guard let network else { return }
        if isHost {
            if let client = network.clients[peer] { network.close(client, byHost: true) }
        } else if peer == hostPeer {
            network.close(self, byHost: false)
        }
    }
}
