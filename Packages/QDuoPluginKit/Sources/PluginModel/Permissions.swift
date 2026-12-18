/// What a plugin asks for in its manifest, and — once the user agreed — what it
/// was granted. The same type is used for both; the install record stores the
/// granted copy, and every check at run time uses the granted copy, never what
/// the manifest on disk says now (docs/plugin-system.html, sections 12 and 14).
public struct Permissions: Equatable, Sendable {
    public var network: NetworkAllowlist
    public var ai: Bool
    public var clipboard: ClipboardAccess
    /// URL schemes `qduo.openURL` may open, lowercased, e.g. ["https", "obsidian"].
    public var openURLSchemes: [String]
    /// Context fields beyond the selected text.
    public var context: Set<ContextField>

    public init(network: NetworkAllowlist = .none, ai: Bool = false, clipboard: ClipboardAccess = .none,
                openURLSchemes: [String] = [], context: Set<ContextField> = []) {
        self.network = network
        self.ai = ai
        self.clipboard = clipboard
        self.openURLSchemes = openURLSchemes
        self.context = context
    }

    public static let none = Permissions()

    /// Read the manifest's `permissions` object. A missing object is `.none`.
    /// `ownURLSchemes` are QDuo's own schemes (Release and Debug), which a plugin
    /// may never ask for.
    public static func read(_ value: JSONValue?, path: String,
                            ownURLSchemes: [String]) -> (Permissions, [ValidationIssue]) {
        guard let value else { return (.none, []) }
        guard case .object(let o) = value else {
            return (.none, [ValidationIssue(.error, path, .wrongType, ["object", value.typeName])])
        }
        var p = Permissions()
        var issues: [ValidationIssue] = []

        /// The strings of an array field, each with its index; wrong types reported.
        func strings(_ key: String) -> [(Int, String)] {
            guard let v = o[key] else { return [] }
            guard case .array(let items) = v else {
                issues.append(ValidationIssue(.error, "\(path).\(key)", .wrongType, ["array", v.typeName]))
                return []
            }
            var out: [(Int, String)] = []
            for (i, item) in items.enumerated() {
                if case .string(let s) = item { out.append((i, s)) } else {
                    issues.append(ValidationIssue(.error, "\(path).\(key)[\(i)]", .wrongType, ["string", item.typeName]))
                }
            }
            return out
        }

        for (i, entry) in strings("network") {
            switch HostPattern.parse(entry) {
            case .success(let pattern): if !p.network.patterns.contains(pattern) { p.network.patterns.append(pattern) }
            case .failure(let bad): issues.append(bad.issue(path: "\(path).network[\(i)]"))
            }
        }

        if let v = o["ai"] {
            if case .bool(let b) = v { p.ai = b } else {
                issues.append(ValidationIssue(.error, "\(path).ai", .wrongType, ["boolean", v.typeName]))
            }
        }

        if let v = o["clipboard"] {
            if case .string(let s) = v {
                if let access = ClipboardAccess(rawValue: s) { p.clipboard = access } else {
                    issues.append(ValidationIssue(.error, "\(path).clipboard", .invalidClipboardAccess, [s]))
                }
            } else {
                issues.append(ValidationIssue(.error, "\(path).clipboard", .wrongType, ["string", v.typeName]))
            }
        }

        let own = Set(ownURLSchemes.map { $0.lowercased() })
        for (i, scheme) in strings("openURL") {
            let lower = scheme.lowercased()
            let at = "\(path).openURL[\(i)]"
            if !URLOpenPolicy.isValidScheme(lower) {
                issues.append(ValidationIssue(.error, at, .invalidURLScheme, [scheme]))
            } else if URLOpenPolicy.alwaysForbidden.contains(lower) || own.contains(lower) {
                issues.append(ValidationIssue(.error, at, .forbiddenURLScheme, [scheme]))
            } else if !p.openURLSchemes.contains(lower) {
                p.openURLSchemes.append(lower)
            }
        }

        for (i, name) in strings("context") {
            if let field = ContextField(rawValue: name) { p.context.insert(field) } else {
                issues.append(ValidationIssue(.error, "\(path).context[\(i)]", .invalidContextField, [name]))
            }
        }

        let known: Set<String> = ["network", "ai", "clipboard", "openURL", "context"]
        for key in o.keys.sorted() where !known.contains(key) {
            issues.append(ValidationIssue(.warning, "\(path).\(key)", .unknownField, [key]))
        }
        return (p, issues)
    }

    /// The manifest form, for the install record and for `plugin validate --json`.
    public var json: JSONValue {
        var o: [String: JSONValue] = [:]
        if !network.patterns.isEmpty { o["network"] = .array(network.patterns.map { .string($0.description) }) }
        if ai { o["ai"] = true }
        if clipboard != .none { o["clipboard"] = .string(clipboard.rawValue) }
        if !openURLSchemes.isEmpty { o["openURL"] = .array(openURLSchemes.map(JSONValue.string)) }
        if !context.isEmpty { o["context"] = .array(context.sorted().map { .string($0.rawValue) }) }
        return .object(o)
    }

    /// What `newer` asks for that `self` did not grant. Empty when an update needs
    /// no new consent beyond the version change.
    public func additions(in newer: Permissions) -> PermissionAdditions {
        var a = PermissionAdditions()
        a.networkAny = newer.network.allowsAnyPublicHost && !network.allowsAnyPublicHost
        a.networkPatterns = newer.network.patterns.filter { $0 != .anyPublicHost && !network.patterns.contains($0) }
        a.ai = newer.ai && !ai
        a.clipboardWrite = newer.clipboard == .write && clipboard != .write
        a.openURLSchemes = newer.openURLSchemes.filter { !openURLSchemes.contains($0) }
        a.context = newer.context.subtracting(context)
        return a
    }
}

public enum ClipboardAccess: String, Sendable, CaseIterable {
    case none
    case write
}

public enum ContextField: String, Sendable, CaseIterable, Comparable {
    case richText, links, app, browser, paths, screenshot
    public static func < (a: ContextField, b: ContextField) -> Bool { a.rawValue < b.rawValue }
}

/// The part of a newer manifest's permissions that was not granted before.
public struct PermissionAdditions: Equatable, Sendable {
    public var networkPatterns: [HostPattern] = []
    /// True when the newer allowlist is `*` and the old one was not.
    public var networkAny = false
    public var ai = false
    public var clipboardWrite = false
    public var openURLSchemes: [String] = []
    public var context: Set<ContextField> = []

    public init() {}
    public var isEmpty: Bool {
        networkPatterns.isEmpty && !networkAny && !ai && !clipboardWrite && openURLSchemes.isEmpty && context.isEmpty
    }
}
