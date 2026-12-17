import Foundation

/// The hosts a JS plugin's `fetch` may reach (docs/plugin-system.html, section 12,
/// "网络白名单的细则").
///
/// The check runs in Swift, on the exact `URL` handed to URLSession, before every
/// request and again before following every redirect.
public struct NetworkAllowlist: Equatable, Sendable {
    public var patterns: [HostPattern]

    public init(patterns: [HostPattern]) { self.patterns = patterns }
    public static let none = NetworkAllowlist(patterns: [])

    /// True when the list contains `*`.
    public var allowsAnyPublicHost: Bool { unimplemented() }

    /// Parse the manifest strings. Each bad entry is reported with a suggested
    /// fix ("https://api.x.com/v2" → "api.x.com"); good entries are kept.
    public static func parse(_ entries: [String], path: String) -> (NetworkAllowlist, [ValidationIssue]) {
        unimplemented()
    }

    /// Whether `url` may be fetched.
    public func decision(for url: URL) -> NetworkDecision {
        unimplemented()
    }
}

/// One allowlist entry.
public enum HostPattern: Equatable, Hashable, Sendable, CustomStringConvertible {
    /// `api.deepl.com`, optionally with a port: matches that host only.
    case exact(host: String, port: Int?)
    /// `*.googleapis.com`: every subdomain, NOT the bare domain.
    case subdomains(of: String, port: Int?)
    /// An IP literal written in the list (the only way to reach one).
    case ip(NormalizedIP, port: Int?)
    /// `*`: any public host name. Never covers IP literals, loopback or
    /// private-network names — those must be listed one by one.
    case anyPublicHost

    public var description: String { unimplemented() }
}

public enum NetworkDecision: Equatable, Sendable {
    case allowed
    case denied(NetworkDenial)
}

public enum NetworkDenial: String, Equatable, Sendable {
    case notInAllowlist
    /// Not https (http is allowed only to a listed loopback host).
    case insecureScheme
    case unsupportedScheme
    /// `https://user:pass@host` — refused outright.
    case credentialsInURL
    case ipNotListed
    case malformedURL
}

/// An IP address in one canonical spelling, so that `2130706433`, `0x7f000001`,
/// `127.1` and `::ffff:127.0.0.1` all compare equal to `127.0.0.1`.
public struct NormalizedIP: Hashable, Sendable, CustomStringConvertible {
    public enum Family: Sendable { case v4, v6 }
    public let family: Family
    /// 4 bytes for v4, 16 for v6. An IPv4-mapped IPv6 address is stored as v4.
    public let bytes: [UInt8]

    /// Parse every spelling URL parsers accept for a host that is an IP:
    /// dotted decimal with 1–4 parts, decimal / hex / octal parts, bracketed IPv6
    /// with or without an embedded IPv4 tail. Nil when `host` is a name.
    public init?(host: String) { unimplemented() }

    public var isLoopback: Bool { unimplemented() }
    /// RFC 1918, link-local, unique-local (fc00::/7), CGNAT (100.64/10),
    /// unspecified (0.0.0.0, ::).
    public var isPrivateOrLocal: Bool { unimplemented() }
    public var description: String { unimplemented() }
}
