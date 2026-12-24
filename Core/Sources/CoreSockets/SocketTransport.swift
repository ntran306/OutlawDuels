import Core

/// The network between devices (PLAN.md §10.7): UDP for poses, shots and pings, TCP for
/// everything that must arrive. No threads: it works inside `poll()`, which the owner calls
/// every frame, and calls its handlers from there.
///
/// A client's UDP socket has the same local port number as its TCP connection, so the host
/// knows whose datagram it is and drops those of strangers (§1B.9).
public final class SocketTransport: DialingTransport {
    public var onReceive: ((PeerId, [UInt8], Bool) -> Void)?
    public var onPeerClosed: ((PeerId) -> Void)?

    // For the debug overlay.
    /// Datagrams from an address without an open TCP connection.
    public private(set) var strangers = 0
    /// Bytes given to the system, UDP and TCP.
    public private(set) var sentBytes = 0

    private enum Role {
        case host(listener: Socket)
        case client(server: Endpoint)
    }

    private struct Peer {
        var tcp: Socket
        /// Where its datagrams come from and go to. nil while a client is still connecting.
        var udpEndpoint: Endpoint?
        var isOpen: Bool
        var deframer = StreamDeframer()
        var unsent: [UInt8] = []
        /// `disconnect` was called: nothing more is delivered; gone once all is sent and the
        /// other side has closed, or at this time.
        var closingUntilSec: Double?
        var hasFinished = false
    }

    private static let maxPeers = 32
    private static let maxUnsentBytes = 256 * 1024
    private static let maxReadsPerPoll = 16          // of 4 kB
    private static let maxDatagramsPerPoll = 512
    private static let lingerSec = 1.0

    private let role: Role
    private let time: any TimeSource
    private var udp: Socket?
    private var peers: [PeerId: Peer] = [:]
    private var nextPeer: PeerId = 0
    private var buffer = [UInt8](repeating: 0, count: 4096)
    /// Set by a failed connection attempt, reported by the next `poll`.
    private var dialFailed = false

    /// Listens on every interface: UDP on `port`, TCP on `port + 1` (§10).
    public init(hostingOn port: UInt16 = JoinCode.defaultPort, time: any TimeSource = SystemTime()) throws(SocketError) {
        self.time = time
        let listener = try Socket(datagram: false)
        do throws(SocketError) {
            try listener.bind(.any(port: port + 1), reuse: true)
            try listener.listen()
            let udp = try Socket(datagram: true)
            do throws(SocketError) { try udp.bind(.any(port: port), reuse: false) } catch {
                udp.close()
                throw error
            }
            self.udp = udp
        } catch {
            listener.close()
            throw error
        }
        role = .host(listener: listener)
    }

    /// Connects to a host. Never fails here: `onPeerClosed` tells when it could not.
    public init(joining host: IPv4, port: UInt16 = JoinCode.defaultPort, time: any TimeSource = SystemTime()) {
        self.time = time
        role = .client(server: Endpoint(host, port: port))
        dial()
    }

    deinit { closeEverything() }

    /// Closes every socket at once.
    public func shutDown() { closeEverything() }

    private func closeEverything() {
        for peer in peers.values { peer.tcp.close() }
        peers.removeAll()
        udp?.close()
        udp = nil
        if case .host(let listener) = role, !isShutDown { listener.close() }
        isShutDown = true
    }
    private var isShutDown = false

    // MARK: Client

    private func dial() {
        guard case .client(let server) = role else { return }
        dialFailed = false
        do throws(SocketError) {
            let tcp = try Socket(datagram: false)
            peers[hostPeer] = Peer(tcp: tcp, udpEndpoint: nil, isOpen: false)
            try tcp.connect(Endpoint(address: server.address, port: server.port + 1))
        } catch {
            peers.removeValue(forKey: hostPeer)?.tcp.close()
            dialFailed = true
        }
    }

    public func redial() {
        guard case .client = role, !isShutDown else { return }
        peers.removeValue(forKey: hostPeer)?.tcp.close()
        udp?.close()
        udp = nil
        dial()
    }

    /// Once the TCP connection stands, its port number is free for UDP to use as well.
    private func finishDialing() {
        guard case .client(let server) = role, let peer = peers[hostPeer], !peer.isOpen else { return }
        if peer.tcp.pendingError != 0 { return lose(hostPeer) }
        guard peer.tcp.remoteEndpoint != nil, let local = peer.tcp.localEndpoint else { return }
        do throws(SocketError) {
            let socket = try Socket(datagram: true)
            udp = socket
            try socket.bind(.any(port: local.port), reuse: false)
        } catch {
            // Another program has that UDP port: the next connection gets another number.
            return lose(hostPeer)
        }
        peers[hostPeer]?.isOpen = true
        peers[hostPeer]?.udpEndpoint = server
        flush(hostPeer)
    }

    // MARK: Host

    private func acceptPeers(_ listener: Socket) {
        while let tcp = listener.accept() {
            guard peers.count < Self.maxPeers, let remote = tcp.remoteEndpoint else {
                tcp.close()
                continue
            }
            // 0–127, the range `MergedTransport` leaves it, and never one just given up.
            while peers[nextPeer] != nil { nextPeer = (nextPeer + 1) & 0x7F }
            peers[nextPeer] = Peer(tcp: tcp, udpEndpoint: remote, isOpen: true)
            nextPeer = (nextPeer + 1) & 0x7F
        }
    }

    // MARK: Transport

    public func send(_ frame: [UInt8], to peer: PeerId?, reliable: Bool) {
        guard let peer else {
            for id in peers.keys.sorted() { send(frame, to: id, reliable: reliable) }
            return
        }
        guard let p = peers[peer], p.closingUntilSec == nil else { return }
        if reliable {
            peers[peer]?.unsent.append(contentsOf: frame)
            flush(peer, mayLose: false)
        } else if p.isOpen, let endpoint = p.udpEndpoint {
            udp?.send(frame, to: endpoint)
            sentBytes += frame.count
        }
    }

    public func disconnect(_ peer: PeerId) {
        guard let p = peers[peer], p.closingUntilSec == nil else { return }
        guard p.isOpen else {
            peers.removeValue(forKey: peer)?.tcp.close()
            return
        }
        peers[peer]?.closingUntilSec = time.nowSec + Self.lingerSec
        flush(peer, mayLose: false)
    }

    public func poll() {
        if case .host(let listener) = role, !isShutDown { acceptPeers(listener) }
        if dialFailed {
            dialFailed = false
            onPeerClosed?(hostPeer)
        }
        finishDialing()
        // Datagrams first: they are what a player waits for.
        readDatagrams()
        for id in peers.keys.sorted() {
            readStream(id)
            flush(id)
            if let until = peers[id]?.closingUntilSec, time.nowSec >= until {
                peers.removeValue(forKey: id)?.tcp.close()
            }
        }
    }

    private func readDatagrams() {
        for _ in 0..<Self.maxDatagramsPerPoll {
            guard let (count, from) = udp?.receiveDatagram(into: &buffer) else { return }
            guard count > 0 else { continue }
            guard let peer = peers.first(where: { $0.value.udpEndpoint == from }) else {
                strangers += 1
                continue
            }
            if peer.value.closingUntilSec == nil { onReceive?(peer.key, Array(buffer[..<count]), false) }
        }
    }

    private func readStream(_ id: PeerId) {
        for _ in 0..<Self.maxReadsPerPoll {
            // A handler may have closed it meanwhile.
            guard let peer = peers[id], peer.isOpen else { return }
            switch peer.tcp.receive(into: &buffer) {
            case .wouldBlock:
                return
            case .closed:
                return lose(id)
            case .bytes(let count):
                guard peer.closingUntilSec == nil else { continue }
                let frames: [[UInt8]]
                do throws(CodecError) {
                    frames = try peers[id]?.deframer.append(buffer[..<count]) ?? []
                } catch {
                    return lose(id)
                }
                for frame in frames where peers[id]?.closingUntilSec == nil { onReceive?(id, frame, true) }
            }
        }
    }

    /// Gives the system as much as it takes. A broken connection is only noticed inside `poll`,
    /// so `send` never calls a handler.
    private func flush(_ id: PeerId, mayLose: Bool = true) {
        guard let peer = peers[id], peer.isOpen else { return }
        if !peer.unsent.isEmpty {
            guard let count = peer.tcp.send(peer.unsent[...]) else { return mayLose ? lose(id) : () }
            sentBytes += count
            peers[id]?.unsent.removeFirst(count)
            if mayLose, peer.unsent.count - count > Self.maxUnsentBytes { return lose(id) }
        }
        if peer.closingUntilSec != nil, !peer.hasFinished, peers[id]?.unsent.isEmpty == true {
            peers[id]?.hasFinished = true
            peer.tcp.finishSending()
        }
    }

    /// The connection is gone. Whoever asked for that is not told.
    private func lose(_ id: PeerId) {
        guard let peer = peers.removeValue(forKey: id) else { return }
        peer.tcp.close()
        if id == hostPeer {
            udp?.close()
            udp = nil
        }
        if peer.closingUntilSec == nil { onPeerClosed?(id) }
    }
}
