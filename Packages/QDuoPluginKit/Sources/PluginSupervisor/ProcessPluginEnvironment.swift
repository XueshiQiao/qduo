import Foundation
import PluginModel

/// The environment a process plugin starts with (docs/plugin-system.html,
/// section 7): only the listed variables, nothing else inherited from QDuo.
public enum ProcessPluginEnvironment {
    /// Copied from QDuo's own environment when present.
    public static let passedThrough = ["HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG",
                                       "http_proxy", "https_proxy", "all_proxy", "no_proxy",
                                       "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY"]

    /// `base`: QDuo's environment. Every `LC_*` variable is passed too. `path`: the
    /// login shell's PATH (or the fallback). Adds QDUO_PLUGIN_ID,
    /// QDUO_PLUGIN_DATA_DIR, QDUO_API_VERSION.
    public static func build(base: [String: String], path: String, plugin: PluginID, dataDirectory: String,
                             apiVersion: Int) -> [String: String] {
        unimplemented()
    }

    /// The fallback PATH when the login shell could not be asked.
    public static let fallbackPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
}

/// Reading PATH out of `$SHELL -ilc 'echo BEGIN; printenv PATH; echo END'`
/// (section 7): only the line between the two markers counts, whatever the
/// user's shell start-up files print around it.
public enum LoginShellPath {
    public static let beginMarker = "__QDUO_PATH_BEGIN__"
    public static let endMarker = "__QDUO_PATH_END__"
    /// The arguments to run the shell with.
    public static var arguments: [String] { ["-ilc", "echo \(beginMarker); printenv PATH; echo \(endMarker)"] }
    /// How long to wait before giving up on the shell.
    public static let timeout: TimeInterval = 3

    /// Nil when the markers are missing, the PATH line is empty, or there is more
    /// than one line between them.
    public static func parse(_ output: String) -> String? { unimplemented() }

    /// Whether `tool` is found on `path` (for `requires`). `isExecutable` checks a
    /// full path.
    public static func find(_ tool: String, on path: String, isExecutable: (String) -> Bool) -> String? {
        unimplemented()
    }
}

/// Plugin processes left behind when QDuo was force-quit (section 7): each one
/// started is recorded as pid + start time; at the next launch, a recorded pid is
/// ended only if a process with that pid still exists AND started at the recorded
/// time (a reused pid belongs to someone else and is left alone).
public struct OrphanSweep: Equatable, Sendable {
    public struct Entry: Equatable, Sendable, Hashable {
        public var pid: Int32
        /// Start time in seconds since 1970, as the system reports it (µs precision).
        public var startTime: Double
        public init(pid: Int32, startTime: Double) { self.pid = pid; self.startTime = startTime }
    }

    public private(set) var entries: [Entry]
    public init(entries: [Entry] = []) { self.entries = entries }

    public mutating func add(_ entry: Entry) { unimplemented() }
    public mutating func remove(pid: Int32) { unimplemented() }

    /// Which recorded process groups to end now. `actualStartTime` returns the
    /// start time of the live process with that pid, or nil if there is none.
    public func strays(actualStartTime: (Int32) -> Double?) -> [Int32] { unimplemented() }

    public var json: JSONValue { unimplemented() }
    public static func parse(_ json: JSONValue) -> OrphanSweep { unimplemented() }
}
