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
        var env = base.filter { passedThrough.contains($0.key) || $0.key.hasPrefix("LC_") }
        env["PATH"] = path
        env["QDUO_PLUGIN_ID"] = plugin.rawValue
        env["QDUO_PLUGIN_DATA_DIR"] = dataDirectory
        env["QDUO_API_VERSION"] = String(apiVersion)
        return env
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
    public static func parse(_ output: String) -> String? {
        // `isNewline` treats "\r\n" (one Character in Swift) as one line break.
        let lines = output.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let begin = lines.firstIndex(of: beginMarker),
              let end = lines[(begin + 1)...].firstIndex(of: endMarker), end == begin + 2,
              !lines[begin + 1].isEmpty else { return nil }
        return lines[begin + 1]
    }

    /// Whether `tool` is found on `path` (for `requires`). `isExecutable` checks a
    /// full path.
    public static func find(_ tool: String, on path: String, isExecutable: (String) -> Bool) -> String? {
        guard !tool.isEmpty, !tool.contains("/") else { return nil }
        for directory in path.split(separator: ":") {
            let candidate = "\(directory)/\(tool)"
            if isExecutable(candidate) { return candidate }
        }
        return nil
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

    public mutating func add(_ entry: Entry) {
        remove(pid: entry.pid)
        entries.append(entry)
    }

    public mutating func remove(pid: Int32) { entries.removeAll { $0.pid == pid } }

    /// Which recorded process groups to end now. `actualStartTime` returns the
    /// start time of the live process with that pid, or nil if there is none.
    /// Start times match when they differ by less than a microsecond.
    public func strays(actualStartTime: (Int32) -> Double?) -> [Int32] {
        entries.filter { entry in
            actualStartTime(entry.pid).map { abs($0 - entry.startTime) < 0.000_001 } ?? false
        }.map(\.pid)
    }

    public var json: JSONValue {
        .array(entries.map { ["pid": .number(Double($0.pid)), "startTime": .number($0.startTime)] })
    }

    /// Anything malformed reads as an empty list: the worst case is a stray
    /// process left running, never a wrong process ended.
    public static func parse(_ json: JSONValue) -> OrphanSweep {
        guard case .array(let items) = json else { return OrphanSweep() }
        var entries: [Entry] = []
        for item in items {
            guard let pid = item.objectValue?["pid"]?.intValue, let pid32 = Int32(exactly: pid),
                  let start = item.objectValue?["startTime"]?.numberValue else { return OrphanSweep() }
            entries.append(Entry(pid: pid32, startTime: start))
        }
        return OrphanSweep(entries: entries)
    }
}
