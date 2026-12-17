import Foundation
import PluginModel

// The supervisor never touches the system directly. Everything it needs from the
// operating system comes through these protocols; SystemAdapters implements them
// for real, tests implement them with fakes and a manual clock.
//
// Threading: every type in this module is single-threaded. The app runs one
// supervisor on one serial background queue and calls it only from there; the
// system adapters deliver their events onto that same queue. Nothing here ever
// runs on, or waits for, the main thread (docs/plugin-system.html, section 11).

/// How to start a plugin process (docs section 7).
public struct LaunchSpec: Equatable, Sendable {
    public var executable: String
    public var arguments: [String]
    /// The complete environment; nothing is inherited.
    public var environment: [String: String]
    public var workingDirectory: String
    /// Started with responsibility disclaimed. Always true outside tests that
    /// exercise the opposite on purpose.
    public var disclaimResponsibility: Bool

    public init(executable: String, arguments: [String], environment: [String: String],
                workingDirectory: String, disclaimResponsibility: Bool = true) {
        self.executable = executable; self.arguments = arguments; self.environment = environment
        self.workingDirectory = workingDirectory; self.disclaimResponsibility = disclaimResponsibility
    }
}

public enum LaunchError: Error, Equatable, Sendable {
    /// `posix_spawn` failed; `errno` and its text.
    case spawnFailed(code: Int32, message: String)
    /// `responsibility_spawnattrs_setdisclaim` could not be found: no plugin is
    /// started rather than starting one that inherits QDuo's permissions.
    case disclaimUnavailable
}

/// Events from a running process. Delivered on the supervisor's queue, in order.
public protocol ProcessEvents: AnyObject {
    func processWroteStdout(_ data: Data)
    func processWroteStderr(_ data: Data)
    /// Standard output closed (the process may still be running).
    func processClosedStdout()
    func processExited(_ status: ExitStatus)
}

public enum ExitStatus: Equatable, Sendable {
    case exited(code: Int32)
    case signaled(signal: Int32)
}

public enum ProcessSignal: Sendable {
    /// SIGTERM to the whole process group.
    case terminate
    /// SIGKILL to the whole process group.
    case kill
}

public protocol ProcessLauncher: AnyObject {
    func launch(_ spec: LaunchSpec, events: ProcessEvents) throws -> RunningProcess
}

public protocol RunningProcess: AnyObject {
    var pid: Int32 { get }
    /// Hands bytes to the process's dedicated writer thread; never blocks.
    /// Returns false when the queue would exceed `PluginLimits.maxWriteQueueBytes`
    /// or the pipe is already closed.
    func enqueueWrite(_ data: Data) -> Bool
    /// Bytes handed over and not yet written.
    var queuedWriteBytes: Int { get }
    func closeStdin()
    func send(_ signal: ProcessSignal)
}

public protocol MonotonicClock: AnyObject {
    /// Seconds, monotonic.
    var now: TimeInterval { get }
}

public protocol Scheduler: AnyObject {
    /// Runs `work` on the supervisor's queue after `delay` seconds.
    @discardableResult
    func schedule(after delay: TimeInterval, _ work: @escaping () -> Void) -> Cancellable
}

public protocol MemoryProbe: AnyObject {
    /// Physical footprint in bytes (`proc_pid_rusage`, `ri_phys_footprint`); nil if
    /// the process is gone.
    func footprint(of pid: Int32) -> UInt64?
}
