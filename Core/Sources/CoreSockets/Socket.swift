import Core
#if canImport(WinSDK)
import WinSDK
#elseif canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

public struct SocketError: Error, CustomStringConvertible {
    /// Which call failed.
    public let call: String
    /// `errno`, or `WSAGetLastError` on Windows.
    public let code: Int32
    public var description: String { "\(call) failed with \(code)" }
}

/// An IPv4 address and port, in host byte order.
struct Endpoint: Hashable {
    var address: UInt32
    var port: UInt16

    init(address: UInt32, port: UInt16) {
        self.address = address
        self.port = port
    }

    init(_ ip: IPv4, port: UInt16) {
        let o = ip.octets
        self.init(address: UInt32(o.0) << 24 | UInt32(o.1) << 16 | UInt32(o.2) << 8 | UInt32(o.3), port: port)
    }

    /// 0.0.0.0: every interface.
    static func any(port: UInt16) -> Endpoint { Endpoint(address: 0, port: port) }
}

/// The few socket calls the transport needs, the same on Windows, Linux, macOS and iOS.
/// Every socket is non-blocking.
struct Socket {
    #if canImport(WinSDK)
    typealias Handle = SOCKET
    private static let invalid = INVALID_SOCKET
    private typealias Length = Int32
    /// Once per process.
    private static let started: Bool = {
        var data = WSADATA()
        return WSAStartup(0x0202, &data) == 0
    }()
    #else
    typealias Handle = Int32
    private static let invalid: Int32 = -1
    private typealias Length = socklen_t
    #endif

    enum Received {
        case bytes(Int)
        /// Nothing now.
        case wouldBlock
        /// The other side has closed, or the connection is broken.
        case closed
    }

    let handle: Handle

    init(datagram: Bool) throws(SocketError) {
        #if canImport(WinSDK)
        guard Self.started else { throw SocketError(call: "WSAStartup", code: WSAGetLastError()) }
        handle = WinSDK.socket(AF_INET, datagram ? SOCK_DGRAM : SOCK_STREAM, 0)
        #elseif canImport(Darwin)
        handle = Darwin.socket(AF_INET, datagram ? SOCK_DGRAM : SOCK_STREAM, 0)
        #elseif canImport(Glibc)
        handle = Glibc.socket(AF_INET, Int32((datagram ? SOCK_DGRAM : SOCK_STREAM).rawValue), 0)
        #else
        handle = Musl.socket(AF_INET, datagram ? SOCK_DGRAM : SOCK_STREAM, 0)
        #endif
        guard handle != Self.invalid else { throw SocketError(call: "socket", code: Self.lastError) }
        prepare(stream: !datagram)
    }

    private init(accepted: Handle) {
        handle = accepted
        prepare(stream: true)
    }

    private func prepare(stream: Bool) {
        #if canImport(WinSDK)
        var on: UInt32 = 1
        _ = ioctlsocket(handle, Int32(bitPattern: 0x8004_667E), &on)      // FIONBIO, a macro Swift cannot import
        #else
        _ = fcntl(handle, F_SETFL, fcntl(handle, F_GETFL, 0) | O_NONBLOCK)
        #endif
        #if canImport(Darwin)
        set(SOL_SOCKET, SO_NOSIGPIPE, 1)
        #endif
        if stream {
            #if canImport(WinSDK)
            set(Int32(IPPROTO_TCP.rawValue), TCP_NODELAY, 1)
            #else
            set(Int32(IPPROTO_TCP), TCP_NODELAY, 1)
            #endif
        }
    }

    private func set(_ level: Int32, _ option: Int32, _ value: Int32) {
        var value = value
        _ = withUnsafeBytes(of: &value) { raw in
            #if canImport(WinSDK)
            setsockopt(handle, level, option, raw.bindMemory(to: CChar.self).baseAddress, Int32(raw.count))
            #else
            setsockopt(handle, level, option, raw.baseAddress, socklen_t(raw.count))
            #endif
        }
    }

    static var lastError: Int32 {
        #if canImport(WinSDK)
        WSAGetLastError()
        #else
        errno
        #endif
    }

    private static var isWouldBlock: Bool {
        #if canImport(WinSDK)
        lastError == WSAEWOULDBLOCK
        #else
        errno == EWOULDBLOCK || errno == EAGAIN || errno == EINPROGRESS || errno == EINTR
        #endif
    }

    // MARK: Addresses

    private static func native(_ e: Endpoint) -> sockaddr_in {
        var a = sockaddr_in()
        #if canImport(WinSDK)
        a.sin_family = ADDRESS_FAMILY(AF_INET)
        a.sin_addr.S_un.S_addr = e.address.bigEndian
        #else
        a.sin_family = sa_family_t(AF_INET)
        a.sin_addr.s_addr = e.address.bigEndian
        #endif
        #if canImport(Darwin)
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        a.sin_port = e.port.bigEndian
        return a
    }

    private static func endpoint(_ a: sockaddr_in) -> Endpoint {
        #if canImport(WinSDK)
        Endpoint(address: UInt32(bigEndian: a.sin_addr.S_un.S_addr), port: UInt16(bigEndian: a.sin_port))
        #else
        Endpoint(address: UInt32(bigEndian: a.sin_addr.s_addr), port: UInt16(bigEndian: a.sin_port))
        #endif
    }

    private static func withAddress<R>(_ e: Endpoint, _ body: (UnsafePointer<sockaddr>, Length) -> R) -> R {
        var a = native(e)
        return withUnsafePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, Length(MemoryLayout<sockaddr_in>.size)) }
        }
    }

    /// The address a call fills in, or nil when it returns something but 0.
    private static func readAddress(_ body: (UnsafeMutablePointer<sockaddr>, UnsafeMutablePointer<Length>) -> Int32) -> Endpoint? {
        var a = sockaddr_in()
        var length = Length(MemoryLayout<sockaddr_in>.size)
        let status = withUnsafeMutablePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, &length) }
        }
        return status == 0 ? endpoint(a) : nil
    }

    var localEndpoint: Endpoint? { Self.readAddress { getsockname(handle, $0, $1) } }
    /// nil while a connection is not open yet.
    var remoteEndpoint: Endpoint? { Self.readAddress { getpeername(handle, $0, $1) } }

    /// The error that ended a connection attempt; 0 = none so far.
    var pendingError: Int32 {
        var value: Int32 = 0
        var length = Length(MemoryLayout<Int32>.size)
        let status = withUnsafeMutableBytes(of: &value) { raw in
            #if canImport(WinSDK)
            getsockopt(handle, SOL_SOCKET, SO_ERROR, raw.bindMemory(to: CChar.self).baseAddress, &length)
            #else
            getsockopt(handle, SOL_SOCKET, SO_ERROR, raw.baseAddress, &length)
            #endif
        }
        return status == 0 ? value : Self.lastError
    }

    // MARK: Calls

    /// `reuse`: a listener may take over a port whose old connections are still winding down.
    func bind(_ e: Endpoint, reuse: Bool) throws(SocketError) {
        if reuse {
            #if !canImport(WinSDK)
            // On Windows this option would let two programs share the port, and it is not needed.
            set(SOL_SOCKET, SO_REUSEADDR, 1)
            #endif
        }
        let status = Self.withAddress(e) { address, length in
            #if canImport(WinSDK)
            WinSDK.bind(handle, address, length)
            #elseif canImport(Darwin)
            Darwin.bind(handle, address, length)
            #elseif canImport(Glibc)
            Glibc.bind(handle, address, length)
            #else
            Musl.bind(handle, address, length)
            #endif
        }
        guard status == 0 else { throw SocketError(call: "bind", code: Self.lastError) }
    }

    func listen() throws(SocketError) {
        #if canImport(WinSDK)
        let status = WinSDK.listen(handle, 16)
        #elseif canImport(Darwin)
        let status = Darwin.listen(handle, 16)
        #elseif canImport(Glibc)
        let status = Glibc.listen(handle, 16)
        #else
        let status = Musl.listen(handle, 16)
        #endif
        guard status == 0 else { throw SocketError(call: "listen", code: Self.lastError) }
    }

    /// Starts connecting; `remoteEndpoint` tells when it is done, `pendingError` when it failed.
    func connect(_ e: Endpoint) throws(SocketError) {
        let status = Self.withAddress(e) { address, length in
            #if canImport(WinSDK)
            WinSDK.connect(handle, address, length)
            #elseif canImport(Darwin)
            Darwin.connect(handle, address, length)
            #elseif canImport(Glibc)
            Glibc.connect(handle, address, length)
            #else
            Musl.connect(handle, address, length)
            #endif
        }
        guard status == 0 || Self.isWouldBlock else { throw SocketError(call: "connect", code: Self.lastError) }
    }

    /// The next waiting connection, or nil.
    func accept() -> Socket? {
        #if canImport(WinSDK)
        let next = WinSDK.accept(handle, nil, nil)
        #elseif canImport(Darwin)
        let next = Darwin.accept(handle, nil, nil)
        #elseif canImport(Glibc)
        let next = Glibc.accept(handle, nil, nil)
        #else
        let next = Musl.accept(handle, nil, nil)
        #endif
        return next == Self.invalid ? nil : Socket(accepted: next)
    }

    #if canImport(Glibc) || canImport(Musl)
    private static let sendFlags = Int32(MSG_NOSIGNAL.rawValue)
    #else
    private static let sendFlags: Int32 = 0
    #endif

    /// How many of the bytes the system took, or nil when the connection is broken.
    func send(_ bytes: ArraySlice<UInt8>) -> Int? {
        let count = bytes.withUnsafeBytes { raw -> Int in
            #if canImport(WinSDK)
            Int(WinSDK.send(handle, raw.bindMemory(to: CChar.self).baseAddress, Int32(raw.count), 0))
            #elseif canImport(Darwin)
            Darwin.send(handle, raw.baseAddress, raw.count, Self.sendFlags)
            #elseif canImport(Glibc)
            Glibc.send(handle, raw.baseAddress, raw.count, Self.sendFlags)
            #else
            Musl.send(handle, raw.baseAddress, raw.count, Self.sendFlags)
            #endif
        }
        if count >= 0 { return count }
        return Self.isWouldBlock ? 0 : nil
    }

    func receive(into buffer: inout [UInt8]) -> Received {
        let count = buffer.withUnsafeMutableBytes { raw -> Int in
            #if canImport(WinSDK)
            Int(recv(handle, raw.bindMemory(to: CChar.self).baseAddress, Int32(raw.count), 0))
            #else
            recv(handle, raw.baseAddress, raw.count, 0)
            #endif
        }
        if count > 0 { return .bytes(count) }
        if count == 0 { return .closed }
        return Self.isWouldBlock ? .wouldBlock : .closed
    }

    /// A datagram to one address. A lost one is nobody's problem.
    func send(_ bytes: [UInt8], to e: Endpoint) {
        _ = bytes.withUnsafeBytes { raw in
            Self.withAddress(e) { address, length -> Int in
                #if canImport(WinSDK)
                Int(sendto(handle, raw.bindMemory(to: CChar.self).baseAddress, Int32(raw.count), 0, address, length))
                #else
                sendto(handle, raw.baseAddress, raw.count, Self.sendFlags, address, length)
                #endif
            }
        }
    }

    /// The next datagram and its sender; nil when there is none. An error that a datagram sent
    /// earlier caused (nobody was listening) is skipped, `count` -1.
    func receiveDatagram(into buffer: inout [UInt8]) -> (count: Int, from: Endpoint)? {
        var count = -1
        let from = buffer.withUnsafeMutableBytes { raw in
            Self.readAddress { address, length in
                #if canImport(WinSDK)
                count = Int(recvfrom(handle, raw.bindMemory(to: CChar.self).baseAddress, Int32(raw.count), 0, address, length))
                #else
                count = recvfrom(handle, raw.baseAddress, raw.count, 0, address, length)
                #endif
                return 0
            }
        }
        if count < 0, Self.isWouldBlock { return nil }
        return (count, from ?? .any(port: 0))
    }

    /// No more will be sent; the other side reads to the end and then sees the close.
    func finishSending() {
        #if canImport(WinSDK)
        _ = shutdown(handle, SD_SEND)
        #else
        _ = shutdown(handle, Int32(SHUT_WR))
        #endif
    }

    func close() {
        #if canImport(WinSDK)
        _ = closesocket(handle)
        #elseif canImport(Darwin)
        _ = Darwin.close(handle)
        #elseif canImport(Glibc)
        _ = Glibc.close(handle)
        #else
        _ = Musl.close(handle)
        #endif
    }
}
