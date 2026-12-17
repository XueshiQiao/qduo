import Foundation
import PluginModel
import PluginProtocol
import Conditions

/// The app's side of QDuoConditionHost (docs/plugin-system.html, section 9).
///
/// Single-threaded like `PluginSupervisor` (its own serial queue). Evaluations run
/// one at a time, so when the process has to be stopped it is known whose
/// function was running. Rules:
///  - Process-level limit per request: `timeLimit × functions.count +
///    processMargin`. Past it: the process is ended and restarted, the plugin gets
///    a kill in `JSConditionHealth`, the request's functions are
///    `unknown(.timedOut)`.
///  - A plugin switched off by `JSConditionHealth` is answered
///    `unknown(.disabled)` without asking the process.
///  - Not running yet / restarting: `unknown(.hostUnavailable)` at once, never a
///    wait (the popup does not wait for a process to start).
///  - Memory over `PluginLimits.conditionHostMemoryLimit`: ended and restarted.
///  - After a restart every loaded source is loaded again. Restarts back off (1,
///    2, 4 … 30 s) while the process keeps dying at start.
public final class ConditionHostClient {
    public static let processMargin: TimeInterval = 0.05

    public init(launcher: ProcessLauncher, clock: MonotonicClock, scheduler: Scheduler, memory: MemoryProbe,
                launch: LaunchSpec, log: @escaping (String) -> Void) {
        unimplemented()
    }

    public func start() { unimplemented() }

    /// `completion`: the exported function names, or the load error.
    public func load(_ plugin: PluginID, source: String, completion: @escaping (Result<[String], RPCError>) -> Void) {
        unimplemented()
    }
    public func unload(_ plugin: PluginID) { unimplemented() }

    /// `completion` runs exactly once, on the client's queue, with a verdict for
    /// every requested function. `deadline` (monotonic) is when the popup stops
    /// waiting: a request still queued then is answered `unknown(.timedOut)`
    /// without being sent, so the selection never goes out for nothing.
    public func evaluate(_ plugin: PluginID, functions: [String], selection: ConditionSelection,
                         timeLimit: TimeInterval, deadline: TimeInterval, completion: @escaping ([String: Tri]) -> Void) {
        unimplemented()
    }

    public var health: JSConditionHealth { unimplemented() }
    /// The plugin was updated or the user re-enabled it.
    public func resetHealth(_ plugin: PluginID) { unimplemented() }

    public enum State: Equatable, Sendable { case notRunning, starting, ready, restartingAfter(TimeInterval) }
    public var state: State { unimplemented() }

    public func stop(completion: @escaping () -> Void) { unimplemented() }
}
