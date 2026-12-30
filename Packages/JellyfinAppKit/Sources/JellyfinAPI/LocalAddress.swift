public import Foundation

extension URL {
    /// Loopback host (`localhost`, `127.0.0.0/8`, `::1`, `0.0.0.0`).
    /// Filtered out when learning server-reported `LocalAddress` values from
    /// reverse proxies / tunnels (e.g. `cloudflared` reporting `127.0.0.1:8096`).
    public var isLoopback: Bool {
        guard let host = host()?.lowercased() else { return false }
        return host == "localhost" || host == "::1" || host == "[::1]" || host == "::" || host == "[::]"
            || host == "0.0.0.0" || host.hasPrefix("127.")
    }

    /// A server on this network (a .local name, a bare host name, or a private
    /// RFC1918/link-local IPv4/IPv6 address), as opposed to one reached over
    /// the internet. Excludes loopback (reverse proxies / `cloudflared` report
    /// `127.0.0.1` / `localhost`, and `RemoteChaosTests` binds its WAN proxy
    /// on `127.0.0.1`) and public IPv6 literals.
    public var isOnLocalNetwork: Bool {
        guard let host = host()?.lowercased() else { return false }
        if isLoopback { return false }
        if host.contains(":") {
            let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            return bare.hasPrefix("fe80:") || bare.hasPrefix("fc") || bare.hasPrefix("fd")
        }
        if host.hasSuffix(".local") || !host.contains(".") { return true }
        let p = host.split(separator: ".").compactMap { Int($0) }
        guard p.count == 4 else { return false }
        return p[0] == 10 || (p[0] == 192 && p[1] == 168) || (p[0] == 172 && (16...31).contains(p[1])) || (p[0] == 169 && p[1] == 254)
    }
}
