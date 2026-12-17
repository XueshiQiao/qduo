import Foundation
import PluginModel
import PluginProtocol
import PluginSupervisor
import PluginStore
import PluginJSRuntime
import PluginCLI
import Conditions
import HostAdapters

// Adapters the app and the command line need (docs/plugin-system.html, section
// 16): thin wrappers over system calls, no decisions. Excluded from the 100%
// line-coverage rule; covered by the integration tests.

/// posix_spawn with responsibility disclaimed, POSIX_SPAWN_CLOEXEC_DEFAULT (only
/// the three pipes are inherited), POSIX_SPAWN_SETPGROUP (own process group).
/// One reader thread per output pipe, one writer thread per input pipe; events are
/// delivered on `queue`; the process holds its `ProcessEvents` weakly. SIGPIPE is
/// ignored process-wide by the app.
public final class PosixSpawnLauncher: ProcessLauncher {
    public init(queue: DispatchQueue) { unimplemented() }
    public func launch(_ spec: LaunchSpec, events: ProcessEvents) throws -> RunningProcess { unimplemented() }
    /// The start time of a live process (for `OrphanSweep`), via proc_pidinfo.
    public static func startTime(of pid: Int32) -> Double? { unimplemented() }
}

public final class RusageMemoryProbe: MemoryProbe {
    public init() {}
    public func footprint(of pid: Int32) -> UInt64? { unimplemented() }
}

/// The supervisor's queue as its clock and scheduler.
public final class DispatchSupervisorClock: MonotonicClock, Scheduler {
    public init(queue: DispatchQueue) { unimplemented() }
    public var now: TimeInterval { unimplemented() }
    @discardableResult
    public func schedule(after delay: TimeInterval, _ work: @escaping () -> Void) -> Cancellable { unimplemented() }
}

public final class LocalFileSystem: FileSystem {
    public init() {}
    public func contents(of path: String) throws -> Data { unimplemented() }
    public func size(of path: String) throws -> UInt64 { unimplemented() }
    public func write(_ data: Data, to path: String) throws { unimplemented() }
    public func entries(in directory: String) throws -> [FileEntry] { unimplemented() }
    public func itemType(at path: String) -> ItemType? { unimplemented() }
    public func createDirectory(_ path: String) throws { unimplemented() }
    public func removeItem(_ path: String) throws { unimplemented() }
    public func moveItem(from: String, to: String) throws { unimplemented() }
    public func copyItem(from: String, to: String) throws { unimplemented() }
    public func resolvingSymlinks(_ path: String) -> String { unimplemented() }
    public func isExecutable(_ path: String) -> Bool { unimplemented() }
    public func setPermissions(_ path: String, posix: UInt16) throws { unimplemented() }
    public func quarantine(of path: String) -> Data? { unimplemented() }
    public func setQuarantine(_ value: Data, on path: String) throws { unimplemented() }
}

/// The install record's key and sequence in the data-protection keychain, in
/// QDuo's access group (service `<baseID>.plugins`).
public final class KeychainRecordKeyStore: RecordKeyStore {
    public init(service: String, accessGroup: String?) { unimplemented() }
    public var hasSharedAccessGroup: Bool { unimplemented() }
    public func loadKey() throws -> Data? { unimplemented() }
    public func storeKey(_ key: Data) throws { unimplemented() }
    public func loadSequence() throws -> UInt64? { unimplemented() }
    public func storeSequence(_ value: UInt64) throws { unimplemented() }
}

/// Runs `$SHELL -ilc …` once with stdin on /dev/null and a timeout (section 7);
/// the parsing is `LoginShellPath.parse`.
public enum LoginShellRunner {
    public static func path(shell: String, completion: @escaping (String?) -> Void) { unimplemented() }
}

/// The CLI's run loop on the calling thread, with real time.
public final class ThreadRunLoop: RunLoopDriver {
    public init() { unimplemented() }
    public var now: TimeInterval { unimplemented() }
    @discardableResult
    public func schedule(after delay: TimeInterval, _ work: @escaping () -> Void) -> Cancellable { unimplemented() }
    public func async(_ work: @escaping () -> Void) { unimplemented() }
    @discardableResult
    public func async(after seconds: TimeInterval, _ work: @escaping () -> Void) -> Cancellable { unimplemented() }
    public func run(until done: () -> Bool, timeout: TimeInterval) -> Bool { unimplemented() }
}

/// A thread that calls `exit` when not petted within the timeout.
public final class ProcessWatchdog: Watchdog {
    public init(exitCode: Int32) { unimplemented() }
    public func arm(timeout: TimeInterval) { unimplemented() }
    public func pet() { unimplemented() }
    public func disarm() { unimplemented() }
}

/// The popup's condition evaluation (a background thread, never the main one)
/// waiting for `ConditionHostClient` with a semaphore until the deadline.
public final class BlockingConditionRunner: JSConditionRunner {
    public init(client: ConditionHostClient, plugin: PluginID, clientQueue: DispatchQueue, timeLimit: TimeInterval) {
        unimplemented()
    }
    public func evaluate(functions: [String], selection: ConditionSelection, deadline: TimeInterval) -> [String: Tri] {
        unimplemented()
    }
}
