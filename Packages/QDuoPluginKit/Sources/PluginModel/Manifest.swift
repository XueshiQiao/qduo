import Foundation

/// A plugin's `qduo-plugin.json`, checked (docs/plugin-system.html, section 4).
public struct PluginManifest: Equatable, Sendable {
    public static let fileName = "qduo-plugin.json"
    /// The plugin interface version this build of QDuo implements.
    public static let supportedAPIVersions: ClosedRange<Int> = 1...1

    public var id: PluginID
    public var name: LocalizedText
    public var version: SemanticVersion
    public var description: LocalizedText?
    public var author: String?
    public var runtime: Runtime
    public var conditionsFile: String?
    public var apiVersion: Int
    public var minQDuoVersion: SemanticVersion?
    public var permissions: Permissions
    public var preferences: [Preference]
    public var actions: [Action]
    public var translators: [Translator]
    /// Top-level keys this build does not know. Reported as warnings, kept here so
    /// `plugin validate --json` can list them.
    public var unknownKeys: [String]

    public enum Runtime: Equatable, Sendable {
        /// `main`: the CommonJS file, relative to the plugin folder.
        case js(main: String)
        /// `command`: executable and arguments, relative to the plugin folder;
        /// `requires`: command-line tools that must be on the plugin's PATH.
        case process(command: [String], requires: [String])

        public var isProcess: Bool { if case .process = self { return true }; return false }
    }

    public struct Action: Equatable, Sendable {
        public var id: String
        public var title: LocalizedText
        public var icon: Icon?
        /// The raw `when` tree; `Conditions.Condition.parse` reads it.
        public var when: JSONValue?
        public var timeoutSeconds: Int?
        public var longRunning: Bool

        /// Seconds of the plugin's own working time before the call times out
        /// (docs section 9, "超时"): the declared value, else the default.
        public var effectiveTimeoutSeconds: Int { unimplemented() }
    }

    public enum Icon: Equatable, Sendable {
        case symbol(String)   // "symbol:character.bubble"
        case file(String)     // "icon.png", relative to the plugin folder
    }

    public struct Translator: Equatable, Sendable {
        public var id: String
        public var title: LocalizedText
        /// Language codes in the system's form ("zh", "zh-TW", "en-GB").
        public var languages: [String]
    }

    public struct Preference: Equatable, Sendable {
        public enum Kind: String, Sendable, CaseIterable {
            case string, text, number, boolean, choice, secret
        }
        public struct Choice: Equatable, Sendable {
            public var value: String
            public var title: LocalizedText
        }
        public var id: String
        public var kind: Kind
        public var title: LocalizedText
        public var description: LocalizedText?
        public var required: Bool
        public var defaultValue: JSONValue?
        public var choices: [Choice]
    }

    /// Every file the manifest points at, relative to the plugin folder and
    /// normalized (no leading "./", no "a/./b"), so it matches the keys of
    /// `InstalledPlugin.pinnedFiles`: `main` or `command[0]`, `conditions`, icon
    /// files. `runtime` keeps `command` exactly as written (it is run as given).
    public var referencedFiles: [String] { unimplemented() }
}

/// Limits on manifest values (docs sections 4 and 9).
public enum ManifestLimits {
    public static let defaultTimeoutSeconds = 60
    public static let timeoutRange = 1...300
    public static let defaultLongRunningTimeoutSeconds = 30 * 60
    public static let longRunningTimeoutRange = 1...7200
}

/// Reads and checks a manifest. Pure: it never touches the file system — the
/// checks that need the files (do they exist, are they executable, do the exports
/// match) live in `PluginStore` and `PluginJSRuntime`.
public struct ManifestReader: Sendable {
    /// QDuo's running version, for `minQDuoVersion`.
    public var qduoVersion: SemanticVersion
    /// QDuo's own URL schemes, which a plugin may not ask to open.
    public var ownURLSchemes: [String]

    public init(qduoVersion: SemanticVersion, ownURLSchemes: [String]) {
        self.qduoVersion = qduoVersion
        self.ownURLSchemes = ownURLSchemes
    }

    public struct Outcome: Sendable {
        /// Nil when any error was found.
        public var manifest: PluginManifest?
        /// Errors and warnings, in document order.
        public var issues: [ValidationIssue]
    }

    /// Read the bytes of `qduo-plugin.json`.
    public func read(_ data: Data) -> Outcome { unimplemented() }

    /// Read an already-parsed document (the parser's own errors are the caller's).
    public func read(_ document: JSONValue) -> Outcome { unimplemented() }
}

/// Lexical checks on a path written in a manifest. The symlink-resolving check
/// is `PluginStore.PathGuard`; this one runs without a file system.
public enum ManifestPath {
    /// False for "", absolute paths, any `..` component, a leading `~`, a
    /// backslash, or a path whose first component starts with `_` (reserved).
    public static func isSafeRelative(_ path: String) -> Bool { unimplemented() }
    /// "./a/./b.js" → "a/b.js". Only for paths that passed `isSafeRelative`.
    public static func normalized(_ path: String) -> String { unimplemented() }
}
