import Core

/// iOS asks the player before an app may talk to other devices (PLAN.md §10.8). It asks at the
/// first attempt, which would otherwise be in the middle of joining.
public enum LocalNetwork {
    /// Brings that question up without sending anything: connecting a UDP socket is enough
    /// (Apple TN3179). `mine`: this device's own address. Does nothing once it is answered.
    public static func ask(from mine: IPv4) {
        guard let socket = try? Socket(datagram: true) else { return }
        try? socket.connect(Endpoint(neighbour(of: mine), port: 9))
        socket.close()
    }

    /// Any other address on the same network.
    static func neighbour(of ip: IPv4) -> IPv4 {
        let last = ip.octets.3
        return IPv4(ip.octets.0, ip.octets.1, ip.octets.2, last > 1 ? last - 1 : last + 1)
    }
}
