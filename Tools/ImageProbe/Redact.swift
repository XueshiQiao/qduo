import Foundation

/// Everything that might identify the user is masked before it reaches the log:
/// the log is read back into AI conversations, where no private value may appear.
///
/// - Text content (clipboard text, alt text, element titles) is never written,
///   only its length.
/// - File paths: the home folder becomes `~`, long hex/ID-looking folder names
///   (WeChat keeps a per-account hash in its paths) become `<id N>`, and the
///   file name becomes `<name N>.ext` — only the extension is kept.
/// - URLs: query values become `<N>` (they often carry tokens), long ID-looking
///   path segments become `<seg N>`, the last segment keeps only its extension.
/// - IPv4 / IPv6 addresses, emails and Tailscale host names are replaced.
enum Redact {

    static let home = NSHomeDirectory()
    static let user = NSUserName()

    static func path(_ raw: String) -> String {
        var p = raw
        if p.hasPrefix(home) { p = "~" + p.dropFirst(home.count) }
        p = p.replacingOccurrences(of: "/Users/\(user)", with: "/Users/<user>")
        var parts = p.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        for i in parts.indices {
            if i == parts.count - 1 { parts[i] = fileName(parts[i]) } else { parts[i] = segment(parts[i], label: "id") }
        }
        return scrub(parts.joined(separator: "/"))
    }

    static func url(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.lowercased().hasPrefix("data:") {
            let head = t.prefix(while: { $0 != "," })
            return "\(head.prefix(60)),<\(max(0, t.count - head.count - 1)) chars>"
        }
        if t.lowercased().hasPrefix("blob:") { return "blob:<\(t.count) chars>" }
        guard let c = URLComponents(string: t), let scheme = c.scheme else {
            return "<not a parsable URL, \(t.count) chars>"
        }
        if scheme == "file" { return "file://" + path(c.path) }
        var out = scheme + "://"
        if let h = c.host { out += h }
        if let port = c.port { out += ":\(port)" }
        var parts = c.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        for i in parts.indices {
            if i == parts.count - 1 { parts[i] = fileName(parts[i]) } else { parts[i] = segment(parts[i], label: "seg") }
        }
        out += parts.joined(separator: "/")
        if let items = c.queryItems, !items.isEmpty {
            out += "?" + items.prefix(12).map { "\($0.name.prefix(24))=<\($0.value?.count ?? 0)>" }.joined(separator: "&")
            if items.count > 12 { out += "&…(\(items.count) params)" }
        }
        if let f = c.fragment { out += "#<\(f.count)>" }
        return scrub(out)
    }

    /// Masks addresses and accounts in any string that is about to be logged.
    static func scrub(_ s: String) -> String {
        var out = s
        for (pattern, replacement) in patterns {
            out = pattern.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: replacement)
        }
        return out
    }

    // MARK: - Helpers

    private static let patterns: [(NSRegularExpression, String)] = [
        (try! NSRegularExpression(pattern: "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}"), "<email>"),
        (try! NSRegularExpression(pattern: "[A-Za-z0-9.-]+\\.ts\\.net"), "<tailnet-host>"),
        (try! NSRegularExpression(pattern: "[0-9]{1,3}(\\.[0-9]{1,3}){3}"), "<ip>"),
        (try! NSRegularExpression(pattern: "[0-9a-fA-F]{0,4}(:[0-9a-fA-F]{0,4}){3,7}"), "<ipv6>"),
    ]

    /// `IMG_2041.jpg` → `<name 8>.jpg`. An empty segment stays empty.
    private static func fileName(_ name: String) -> String {
        guard !name.isEmpty else { return name }
        let ns = name as NSString
        let ext = ns.pathExtension
        let stem = ns.deletingPathExtension
        let shownExt = ext.isEmpty || ext.count > 8 ? "" : "." + ext
        return "<name \(stem.count)>\(shownExt)"
    }

    /// A folder or URL segment that looks like an identifier (long, mostly
    /// letters and digits with no spaces) is replaced; ordinary words are kept,
    /// so the log still shows WHERE a file lives (`Library/Containers/…`).
    private static func segment(_ s: String, label: String) -> String {
        let idChars = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_=%."))
        let looksLikeID = s.count >= 16 && s.unicodeScalars.allSatisfy { idChars.contains($0) }
            && s.contains(where: \.isNumber)
        if looksLikeID { return "<\(label) \(s.count)>" }
        // Non-ASCII folder names can be a person's name (a chat's download folder).
        if s.unicodeScalars.contains(where: { !$0.isASCII }) { return "<non-ascii \(s.count)>" }
        if s.contains("@") { return scrub(s) }
        return s
    }
}
