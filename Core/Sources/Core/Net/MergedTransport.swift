import Foundation

/// The host's end of two networks at once: the phones on the Wi-Fi, and the players on the
/// host's own device (its owner, a bot). Peers 0–127 are the first one's, 128–254 the second's.
public final class MergedTransport: Transport {
    private static let split: PeerId = 128
    private let remote: any Transport
    private let local: any Transport

    public var onReceive: ((PeerId, [UInt8], Bool) -> Void)?
    public var onPeerClosed: ((PeerId) -> Void)?

    public init(remote: any Transport, local: any Transport) {
        self.remote = remote
        self.local = local
        remote.onReceive = { [weak self] peer, frame, reliable in
            if peer < Self.split { self?.onReceive?(peer, frame, reliable) }
        }
        remote.onPeerClosed = { [weak self] peer in
            if peer < Self.split { self?.onPeerClosed?(peer) }
        }
        local.onReceive = { [weak self] peer, frame, reliable in self?.onReceive?(peer + Self.split, frame, reliable) }
        local.onPeerClosed = { [weak self] peer in self?.onPeerClosed?(peer + Self.split) }
    }

    public func send(_ frame: [UInt8], to peer: PeerId?, reliable: Bool) {
        guard let peer else {
            remote.send(frame, to: nil, reliable: reliable)
            local.send(frame, to: nil, reliable: reliable)
            return
        }
        if peer < Self.split {
            remote.send(frame, to: peer, reliable: reliable)
        } else {
            local.send(frame, to: peer - Self.split, reliable: reliable)
        }
    }

    public func disconnect(_ peer: PeerId) {
        if peer < Self.split { remote.disconnect(peer) } else { local.disconnect(peer - Self.split) }
    }
}
