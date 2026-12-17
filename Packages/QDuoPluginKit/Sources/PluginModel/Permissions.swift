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
        unimplemented()
    }

    /// The manifest form, for the install record and for `plugin validate --json`.
    public var json: JSONValue { unimplemented() }

    /// What `newer` asks for that `self` did not grant. Empty when an update needs
    /// no new consent beyond the version change.
    public func additions(in newer: Permissions) -> PermissionAdditions {
        unimplemented()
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
    public var isEmpty: Bool { unimplemented() }
}
