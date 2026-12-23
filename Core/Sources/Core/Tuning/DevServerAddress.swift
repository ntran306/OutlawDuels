import Foundation

/// The "Dev server" setting (PLAN.md §1B.6), made forgiving of how it is typed on a phone:
/// `192.168.1.20`, `192.168.1.20:8765` and `http://192.168.1.20:8765/` all mean the same
/// server.
public enum DevServerAddress {
    /// `tools/devserver.py` listens here by default.
    public static let defaultPort = 8765

    /// `http://<host>:<port>` with no trailing slash, adding `http://` when no scheme was
    /// typed and port 8765 when no port was. Nil for text that cannot be a dev server
    /// address (another scheme, no host, a path, or a bad port). Empty text gives nil too;
    /// the caller treats empty as "off".
    public static func normalize(_ text: String) -> String? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        while t.hasSuffix("/") { t.removeLast() }
        if !t.contains("://") { t = "http://" + t }
        guard let parts = URLComponents(string: t),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = parts.host, !host.isEmpty,
              parts.path.isEmpty, parts.query == nil, parts.fragment == nil,
              parts.user == nil, parts.password == nil
        else { return nil }
        let port = parts.port ?? defaultPort
        guard (1...65535).contains(port) else { return nil }
        return "\(scheme)://\(host):\(port)"
    }
}
