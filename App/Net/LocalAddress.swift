import Darwin

/// This phone's IPv4 address on the local network (PLAN.md §6 "Host address").
enum LocalAddress {
    /// `en0` (Wi-Fi), else `bridge100` (this phone's own Personal Hotspot), else the first
    /// other `en*`. Never loopback or link-local (169.254.x.x). Nil when none is up.
    static func wifiIPv4() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }

        var byInterface: [String: String] = [:]
        var order: [String] = []
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(entry.pointee.ifa_flags)
            let upAndRunning = IFF_UP | IFF_RUNNING
            guard flags & upAndRunning == upAndRunning, flags & IFF_LOOPBACK == 0,
                  let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET)
            else { continue }

            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let status = getnameinfo(
                address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            guard status == 0 else { continue }
            let ip = host.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            guard !ip.hasPrefix("169.254."), !ip.hasPrefix("127.") else { continue }

            let name = String(cString: entry.pointee.ifa_name)
            if byInterface[name] == nil {
                byInterface[name] = ip
                order.append(name)
            }
        }
        if let wifi = byInterface["en0"] { return wifi }
        if let hotspot = byInterface["bridge100"] { return hotspot }
        return order.first(where: { $0.hasPrefix("en") }).flatMap { byInterface[$0] }
    }
}
