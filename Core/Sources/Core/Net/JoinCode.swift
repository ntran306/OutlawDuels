import Foundation

/// An IPv4 address as four octets.
public struct IPv4: Sendable, Equatable, CustomStringConvertible {
    public var octets: (UInt8, UInt8, UInt8, UInt8)

    public init(_ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8) {
        octets = (a, b, c, d)
    }

    /// Dotted decimal, 4 parts of 1–3 digits, each 0–255. Nil otherwise.
    public init?(_ text: String) {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var values: [UInt8] = []
        for part in parts {
            guard (1...3).contains(part.count), part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let value = Int(part), value <= 255
            else { return nil }
            values.append(UInt8(value))
        }
        octets = (values[0], values[1], values[2], values[3])
    }

    public var description: String { "\(octets.0).\(octets.1).\(octets.2).\(octets.3)" }

    /// False for 0.0.0.0, 255.255.255.255, loopback 127/8 and link-local 169.254/16.
    public var isUsableHost: Bool {
        if octets == (0, 0, 0, 0) || octets == (255, 255, 255, 255) { return false }
        if octets.0 == 127 { return false }
        if octets.0 == 169 && octets.1 == 254 { return false }
        return true
    }

    public static func == (a: IPv4, b: IPv4) -> Bool { a.octets == b.octets }
}

public enum JoinCodeError: Error, Sendable, Equatable {
    /// Not an Outlaw Duels code at all (some other QR).
    case notOurs
    /// An Outlaw Duels code of another format version, e.g. from a newer app.
    case unsupportedVersion(String)
    /// Starts with OD1 but a field is wrong.
    case malformed
}

/// What the host's join QR carries (PLAN.md §6): `OD1|<IPv4>|<port>|<matchId>`.
public struct JoinCode: Sendable, Equatable {
    public static let formatVersion = "OD1"
    public static let maxLength = 40
    public static let defaultPort: UInt16 = 7777

    public var host: IPv4
    /// UDP port; TCP is `port + 1` (PLAN.md §10).
    public var port: UInt16
    public var matchId: UInt32

    /// Nil when the address is not a usable host or the port or match id is 0.
    public init?(host: IPv4, port: UInt16 = JoinCode.defaultPort, matchId: UInt32) {
        guard host.isUsableHost, port > 0, matchId > 0 else { return nil }
        self.host = host
        self.port = port
        self.matchId = matchId
    }

    public static func randomMatchId() -> UInt32 {
        UInt32.random(in: 1...UInt32.max)
    }

    public var text: String {
        "\(Self.formatVersion)|\(host)|\(port)|\(matchId)"
    }

    public static func parse(_ text: String) throws(JoinCodeError) -> JoinCode {
        let fields = text.split(separator: "|", omittingEmptySubsequences: false)
        guard let prefix = fields.first, prefix.hasPrefix("OD") else { throw .notOurs }
        guard prefix == Self.formatVersion else { throw .unsupportedVersion(String(prefix)) }
        guard text.count <= Self.maxLength, fields.count == 4,
              let host = IPv4(String(fields[1])),
              let port = Self.number(fields[2], max: UInt64(UInt16.max)),
              let matchId = Self.number(fields[3], max: UInt64(UInt32.max)),
              let code = JoinCode(host: host, port: UInt16(port), matchId: UInt32(matchId))
        else { throw .malformed }
        return code
    }

    /// Plain decimal digits only (no sign, no spaces), at most `max`.
    private static func number(_ s: Substring, max: UInt64) -> UInt64? {
        guard !s.isEmpty, s.count <= 10, s.allSatisfy({ $0.isASCII && $0.isNumber }),
              let value = UInt64(s), value <= max
        else { return nil }
        return value
    }
}
