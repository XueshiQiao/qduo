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
    public var allowsAnyPublicHost: Bool { patterns.contains(.anyPublicHost) }

    /// Parse the manifest strings. Each bad entry is reported with a suggested
    /// fix ("https://api.x.com/v2" → "api.x.com"); good entries are kept.
    public static func parse(_ entries: [String], path: String) -> (NetworkAllowlist, [ValidationIssue]) {
        var patterns: [HostPattern] = []
        var issues: [ValidationIssue] = []
        for (i, entry) in entries.enumerated() {
            switch HostPattern.parse(entry) {
            case .success(let p): if !patterns.contains(p) { patterns.append(p) }
            case .failure(let bad): issues.append(bad.issue(path: "\(path)[\(i)]"))
            }
        }
        return (NetworkAllowlist(patterns: patterns), issues)
    }

    /// Whether `url` may be fetched.
    public func decision(for url: URL) -> NetworkDecision {
        guard let scheme = url.scheme?.lowercased() else { return .denied(.malformedURL) }
        guard scheme == "https" || scheme == "http" else { return .denied(.unsupportedScheme) }
        if NetworkAllowlist.authorityHasUserInfo(url) { return .denied(.credentialsInURL) }
        guard let host = NetworkAllowlist.normalizedHost(of: url) else { return .denied(.malformedURL) }
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        let ip = NormalizedIP(host: host)

        if ip == nil {
            // A name must look like one: no empty label, and a last label that is
            // not all digits (`1.2.3.999` is a broken IP, not a name).
            let labels = host.split(separator: ".", omittingEmptySubsequences: false)
            if labels.contains(where: \.isEmpty) || labels.last!.allSatisfy(\.isASCIIDigit) {
                return .denied(.malformedURL)
            }
        }

        let isLoopback = ip?.isLoopback ?? (host == "localhost")
        if scheme == "http" {
            // Plain http only to a loopback host the list names explicitly.
            guard isLoopback, patterns.contains(where: \.namesLoopbackHost) else { return .denied(.insecureScheme) }
        }

        if let ip {
            let listed = patterns.contains { pattern in
                if case .ip(let p, let pPort) = pattern { return p == ip && (pPort ?? defaultPort(scheme)) == port }
                return false
            }
            return listed ? .allowed : .denied(.ipNotListed)
        }
        let matched = patterns.contains { $0.matches(name: host, port: port, defaultPort: defaultPort(scheme)) }
        return matched ? .allowed : .denied(.notInAllowlist)
    }

    private func defaultPort(_ scheme: String) -> Int { scheme == "https" ? 443 : 80 }

    /// True when the authority (between `//` and the first `/`, `?` or `#`)
    /// carries user info, even an empty one (`https://@host`). Read from the text,
    /// because `URL.user` is nil for the empty case.
    static func authorityHasUserInfo(_ url: URL) -> Bool {
        let text = url.absoluteString
        guard let start = text.range(of: "//") else { return false }
        let authority = text[start.upperBound...].prefix { $0 != "/" && $0 != "?" && $0 != "#" }
        return authority.contains("@")
    }

    /// The host as URLSession will use it: percent-decoded, lowercased, without
    /// brackets or one trailing dot, with full-width and ideographic full stops
    /// read as dots. Nil when there is no host.
    static func normalizedHost(of url: URL) -> String? {
        guard var host = url.host(percentEncoded: false), !host.isEmpty else { return nil }
        host = host.lowercased()
        for stop in ["\u{3002}", "\u{FF0E}", "\u{FF61}"] { host = host.replacingOccurrences(of: stop, with: ".") }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        if host.hasSuffix(".") { host.removeLast() }
        return host.isEmpty ? nil : host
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

    public var description: String {
        func withPort(_ base: String, _ port: Int?) -> String { port.map { "\(base):\($0)" } ?? base }
        switch self {
        case .exact(let host, let port): return withPort(host, port)
        case .subdomains(let domain, let port): return withPort("*.\(domain)", port)
        case .ip(let ip, let port): return withPort(ip.family == .v6 ? "[\(ip)]" : ip.description, port)
        case .anyPublicHost: return "*"
        }
    }

    /// Whether this pattern, written without `*`, names a loopback host: the
    /// only hosts plain http may reach.
    var namesLoopbackHost: Bool {
        switch self {
        case .exact(let host, _): return host == "localhost"
        case .ip(let ip, _): return ip.isLoopback
        case .subdomains, .anyPublicHost: return false
        }
    }

    /// Matching for a host name (IP literals are matched separately). A pattern
    /// without a port matches the scheme's default port only.
    func matches(name host: String, port: Int, defaultPort: Int) -> Bool {
        switch self {
        case .exact(let h, let p): return h == host && (p ?? defaultPort) == port
        case .subdomains(let d, let p): return host.hasSuffix(".\(d)") && (p ?? defaultPort) == port
        case .anyPublicHost: return port == defaultPort && HostPattern.isPublicName(host)
        case .ip: return false
        }
    }

    /// `*` covers names on the public internet only: not `localhost`, not
    /// single-label names (`intranet`), not names under suffixes that only mean
    /// something on the local network.
    static func isPublicName(_ host: String) -> Bool {
        guard host.contains("."), host != "localhost" else { return false }
        let localSuffixes = [".localhost", ".local", ".internal", ".home.arpa", ".lan"]
        return !localSuffixes.contains { host.hasSuffix($0) }
    }

    struct BadEntry: Error {
        var entry: String
        var suggestion: String?
        func issue(path: String) -> ValidationIssue {
            ValidationIssue(.error, path, .invalidHostPattern, suggestion.map { [entry, $0] } ?? [entry])
        }
    }

    /// One manifest entry → a pattern. A URL or a path is refused, with the
    /// host part suggested as the fix when that part is itself valid.
    static func parse(_ entry: String) -> Result<HostPattern, BadEntry> {
        if entry == "*" { return .success(.anyPublicHost) }
        var core = Substring(entry)
        var stripped = false
        if let scheme = core.range(of: "://") { core = core[scheme.upperBound...]; stripped = true }
        if let slash = core.firstIndex(of: "/") { core = core[..<slash]; stripped = true }
        if stripped {
            let suggestion = String(core)
            if case .success = parseHostAndPort(suggestion) { return .failure(BadEntry(entry: entry, suggestion: suggestion)) }
            return .failure(BadEntry(entry: entry, suggestion: nil))
        }
        return parseHostAndPort(entry).mapError { _ in BadEntry(entry: entry, suggestion: nil) }
    }

    private static func parseHostAndPort(_ text: String) -> Result<HostPattern, BadEntry> {
        let bad = BadEntry(entry: text, suggestion: nil)
        var host = text
        var port: Int?
        if text.hasPrefix("[") {
            guard let close = text.firstIndex(of: "]") else { return .failure(bad) }
            host = String(text[...close])
            let after = text[text.index(after: close)...]
            if !after.isEmpty {
                guard after.hasPrefix(":"), let p = parsePort(after.dropFirst()) else { return .failure(bad) }
                port = p
            }
            guard let ip = NormalizedIP(host: host), ip.family == .v6 else { return .failure(bad) }
            return .success(.ip(ip, port: port))
        }
        let colons = text.filter { $0 == ":" }.count
        if colons > 1 {
            // Unbracketed IPv6: no port possible.
            guard let ip = NormalizedIP(host: text) else { return .failure(bad) }
            return .success(.ip(ip, port: nil))
        }
        if colons == 1 {
            let parts = text.split(separator: ":", omittingEmptySubsequences: false)
            guard let p = parsePort(parts[1]) else { return .failure(bad) }
            host = String(parts[0])
            port = p
        }
        host = host.lowercased()
        if host.hasSuffix(".") { host.removeLast() }
        if let ip = NormalizedIP(host: host) { return .success(.ip(ip, port: port)) }
        if host.hasPrefix("*.") {
            let domain = String(host.dropFirst(2))
            // `*.com` would allow a whole top-level domain.
            guard isValidName(domain), domain.contains(".") else { return .failure(bad) }
            return .success(.subdomains(of: domain, port: port))
        }
        guard isValidName(host) else { return .failure(bad) }
        return .success(.exact(host: host, port: port))
    }

    private static func parsePort(_ text: Substring) -> Int? {
        guard !text.isEmpty, text.count <= 5, text.allSatisfy(\.isASCIIDigit), let p = Int(text), (1...65535).contains(p) else { return nil }
        return p
    }

    /// Lowercase ASCII labels of letters, digits, `-` and `_`, 1–63 characters,
    /// not starting or ending with `-`; at most 253 characters; the last label
    /// not all digits.
    static func isValidName(_ host: String) -> Bool {
        guard !host.isEmpty, host.utf8.count <= 253 else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        for label in labels {
            guard (1...63).contains(label.utf8.count), !label.hasPrefix("-"), !label.hasSuffix("-"),
                  label.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" || $0 == "_" })
            else { return false }
        }
        return !labels.last!.allSatisfy(\.isASCIIDigit)
    }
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
    public init?(host: String) {
        var text = host
        if text.hasPrefix("["), text.hasSuffix("]") {
            text = String(text.dropFirst().dropLast())
            guard text.contains(":") else { return nil }
        }
        if text.contains(":") {
            // A zone ("fe80::1%en0") is refused rather than dropped: inet_pton
            // would quietly ignore it and the address would match on any interface.
            guard !text.contains("%") else { return nil }
            var address = in6_addr()
            guard text.withCString({ inet_pton(AF_INET6, $0, &address) }) == 1 else { return nil }
            let bytes = withUnsafeBytes(of: &address) { Array($0) }
            if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
                self.init(family: .v4, bytes: Array(bytes[12..<16]))
            } else {
                self.init(family: .v6, bytes: bytes)
            }
            return
        }
        guard let v4 = NormalizedIP.parseIPv4(text) else { return nil }
        self.init(family: .v4, bytes: v4)
    }

    private init(family: Family, bytes: [UInt8]) {
        self.family = family
        self.bytes = bytes
    }

    /// The legacy IPv4 forms URL parsers accept (inet_aton): 1–4 dot-separated
    /// parts, each decimal, `0x` hex or `0`-prefixed octal; every part but the
    /// last is one byte, the last fills the remaining bytes. One trailing dot is
    /// allowed.
    static func parseIPv4(_ text: String) -> [UInt8]? {
        var body = Substring(text)
        if body.hasSuffix(".") { body = body.dropLast() }
        let parts = body.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count) else { return nil }
        var values: [UInt64] = []
        for part in parts {
            guard let v = parseIPv4Part(part) else { return nil }
            values.append(v)
        }
        let lastLimit: UInt64 = 1 << (8 * UInt64(5 - parts.count))
        guard values.dropLast().allSatisfy({ $0 <= 255 }), values.last! < lastLimit else { return nil }
        var number: UInt64 = values.last!
        for (i, v) in values.dropLast().enumerated() { number |= v << (8 * UInt64(3 - i)) }
        return [UInt8(number >> 24 & 0xFF), UInt8(number >> 16 & 0xFF), UInt8(number >> 8 & 0xFF), UInt8(number & 0xFF)]
    }

    private static func parseIPv4Part(_ part: Substring) -> UInt64? {
        var digits = part
        var radix = 10
        if digits.lowercased().hasPrefix("0x") {
            digits = digits.dropFirst(2)
            radix = 16
        } else if digits.count > 1 && digits.hasPrefix("0") {
            digits = digits.dropFirst()
            radix = 8
        }
        // Long enough to overflow 32 bits is not an address.
        guard !digits.isEmpty, digits.count <= 12, digits.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        return UInt64(digits, radix: radix)
    }

    public var isLoopback: Bool {
        family == .v4 ? bytes[0] == 127 : bytes == [UInt8](repeating: 0, count: 15) + [1]
    }
    /// RFC 1918, link-local, unique-local (fc00::/7), CGNAT (100.64/10),
    /// unspecified (0.0.0.0, ::).
    public var isPrivateOrLocal: Bool {
        if isLoopback { return true }
        switch family {
        case .v4:
            let (a, b) = (bytes[0], bytes[1])
            return a == 0 || a == 10 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168)
                || (a == 169 && b == 254) || (a == 100 && (64...127).contains(b))
        case .v6:
            return bytes.allSatisfy { $0 == 0 } || bytes[0] & 0xFE == 0xFC || (bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80)
        }
    }

    public var description: String {
        switch family {
        case .v4:
            return bytes.map(String.init).joined(separator: ".")
        case .v6:
            var address = in6_addr()
            withUnsafeMutableBytes(of: &address) { $0.copyBytes(from: bytes) }
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            inet_ntop(AF_INET6, &address, &buffer, socklen_t(buffer.count))
            return String(cString: buffer)
        }
    }
}
