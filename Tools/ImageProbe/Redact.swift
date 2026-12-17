import Foundation

/// Everything that might identify the user is masked before it reaches the log:
/// the log is read back into AI conversations, where no private value may appear.
///
/// The rule is an allowlist — only what is known to be harmless is kept:
/// - Text content (clipboard text, alt text, element titles) is never written,
///   only its length.
/// - File paths: the home folder becomes `~`; a folder name is kept only if it
///   is a common system folder (`Library`, `Containers`, `temp`…), a bundle ID
///   or a date — anything else (an account name, a hash, a person's name)
///   becomes `<seg N>`. The file name becomes `<name N>.ext`.
/// - URLs: the host becomes `<host N>.tld`; path segments follow the same
///   allowlist; query values become `<N>`.
/// - Then, over every string: the login name and each word of the user's
///   full name (they show up in domains and bundle IDs of the user's own
///   apps), emails, IPv4/IPv6 addresses and Tailscale host names.
enum Redact {

    static let home = NSHomeDirectory()

    static func path(_ raw: String) -> String {
        var p = raw
        if p.hasPrefix(home) { p = "~" + p.dropFirst(home.count) }
        var parts = p.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        for i in parts.indices {
            if i == 0, parts[i] == "~" { continue }
            parts[i] = i == parts.count - 1 ? fileName(parts[i]) : segment(parts[i])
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
        if let h = c.host {
            let tld = h.split(separator: ".").last.map(String.init) ?? ""
            let shownTLD = tld.count <= 6 && tld.allSatisfy(\.isLetter) ? "." + tld : ""
            out += "<host \(h.count)>\(shownTLD)"
        }
        if let port = c.port { out += ":\(port)" }
        var parts = c.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        for i in parts.indices {
            parts[i] = i == parts.count - 1 ? fileName(parts[i]) : segment(parts[i])
        }
        out += parts.joined(separator: "/")
        if let items = c.queryItems, !items.isEmpty {
            out += "?" + items.prefix(12).map { "\(segment($0.name))=<\($0.value?.count ?? 0)>" }.joined(separator: "&")
            if items.count > 12 { out += "&…(\(items.count) params)" }
        }
        if let f = c.fragment { out += "#<\(f.count)>" }
        return scrub(out)
    }

    /// Masks names, addresses and accounts in any string about to be logged.
    static func scrub(_ s: String) -> String {
        var out = s
        for (pattern, replacement) in patterns {
            out = pattern.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: replacement)
        }
        return out
    }

    // MARK: - Helpers

    /// The login name and every word of the full name, at least 3 letters long.
    static let nameWords: [String] = {
        let words = ([NSUserName()] + NSFullUserName().components(separatedBy: .whitespaces))
            .filter { $0.count >= 3 }
        return Array(Set(words.map { $0.lowercased() }))
    }()

    private static let patterns: [(NSRegularExpression, String)] = {
        var list: [(NSRegularExpression, String)] = [
            (try! NSRegularExpression(pattern: "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}"), "<email>"),
            (try! NSRegularExpression(pattern: "[A-Za-z0-9.-]+\\.ts\\.net"), "<tailnet-host>"),
            (try! NSRegularExpression(pattern: "[0-9]{1,3}(\\.[0-9]{1,3}){3}"), "<ip>"),
            (try! NSRegularExpression(pattern: "[0-9a-fA-F]{0,4}(:[0-9a-fA-F]{0,4}){3,7}"), "<ipv6>"),
        ]
        for word in nameWords {
            list.append((try! NSRegularExpression(pattern: NSRegularExpression.escapedPattern(for: word), options: .caseInsensitive), "<user>"))
        }
        return list
    }()

    /// Folder names that say where a file lives without saying whose it is.
    private static let knownFolders: Set<String> = [
        "Users", "Library", "Containers", "Group Containers", "Data", "Documents", "Application Support",
        "Caches", "Cache", "tmp", "temp", "Temp", "TemporaryItems", "T", "var", "folders", "private",
        "Downloads", "Desktop", "Pictures", "Movies", "Music", "Volumes", "Applications", "Code", "build",
        "files", "RWTemp", "xwechat_files", "Message", "MessageTemp", "msg", "attach", "file", "img",
        "image", "images", "Image", "Images", "File", "Files", "Attachments", "Mail", "Mail Downloads",
        "Media", "media", "originals", "resources", "derivatives", "thumbnails", "Thumbnails", "static",
        "assets", "uploads", "upload", "content", "public", "photos", "Photos", "WebKit", "Cookies",
        "Screenshots", "image-probe-runs", "drop", "promised",
    ]

    private static let bundleID = try! NSRegularExpression(pattern: "^[A-Za-z]{2,}(\\.[A-Za-z0-9-]+){2,}$")
    private static let dateLike = try! NSRegularExpression(pattern: "^[0-9]{4}(-[0-9]{1,2}){0,2}$")

    /// `IMG_2041.jpg` → `<name 8>.jpg`. An empty segment stays empty.
    private static func fileName(_ name: String) -> String {
        guard !name.isEmpty else { return name }
        let ns = name as NSString
        let ext = ns.pathExtension
        let stem = ns.deletingPathExtension
        let shownExt = ext.isEmpty || ext.count > 8 ? "" : "." + ext
        return "<name \(stem.count)>\(shownExt)"
    }

    private static func segment(_ s: String) -> String {
        if s.isEmpty || knownFolders.contains(s) { return s }
        let r = NSRange(s.startIndex..., in: s)
        if bundleID.firstMatch(in: s, range: r) != nil || dateLike.firstMatch(in: s, range: r) != nil { return s }
        return "<seg \(s.count)>"
    }
}
