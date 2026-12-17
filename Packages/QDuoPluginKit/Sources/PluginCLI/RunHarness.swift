import Foundation
import PluginModel
import PluginProtocol
import PluginSupervisor
import PluginJSRuntime
import Conditions
import PluginStore

/// `plugin run`: the command line plays QDuo's part (docs/plugin-system.html,
/// section 14). It uses the same supervisor and the same permission checks as the
/// app, with `ScriptedServices` answering in place of the user and the panel.

/// HostServices that answer from the command-line options and record everything.
/// Every recorded event goes through `redactor` (real secrets never reach the
/// output, docs section 14).
public final class ScriptedServices: HostServices {
    public init(options: RunOptions, secrets: [String: String], liveAI: LiveAIProvider?,
                record: @escaping (TranscriptEvent) -> Void) {
        unimplemented()
    }

    /// The values to hide from the transcript (the real secrets handed out).
    public var redactor: SecretRedactor { unimplemented() }

    public func showPanel(_ call: CallID, _ snapshot: PanelSnapshot) { unimplemented() }
    public func showProgress(_ call: CallID, message: String?, fraction: Double?) { unimplemented() }
    public func addButton(_ call: CallID, title: String, action: String, data: JSONValue?) { unimplemented() }
    public func notify(_ call: CallID, title: String, body: String?) { unimplemented() }
    /// The next `--choose` index; with none left, `.userCancelled`. An index out
    /// of range is `.invalidParams` naming the range.
    public func choose(_ call: CallID, title: String?, items: [ChooseItem], multiple: Bool,
                       reply: @escaping (Result<[JSONValue], RPCError>) -> Void) { unimplemented() }
    /// The next `--input`; with none left, `.userCancelled`.
    public func input(_ call: CallID, title: String?, placeholder: String?, multiline: Bool,
                      reply: @escaping (Result<String, RPCError>) -> Void) { unimplemented() }
    /// Effects are recorded, never performed (nothing is copied, opened or spoken).
    public func perform(_ effect: Effect, for call: CallID, reply: @escaping (Result<Void, RPCError>) -> Void) { unimplemented() }
    /// `--ai-reply` texts in order (the last repeats), streamed word by word; or
    /// the live provider with `--ai-live`; with neither, a fixed text that says to
    /// pass `--ai-reply`.
    public func runAI(_ request: AIRequest, stream: Bool, for call: CallID,
                      onCumulative: @escaping (String) -> Void,
                      reply: @escaping (Result<AIAnswer, RPCError>) -> Void) -> Cancellable { unimplemented() }
    /// In-memory storage for the run.
    public func storage(_ plugin: PluginID) -> PluginStorage { unimplemented() }
    /// `--fake-secret` values, or the real secrets when the policy allowed them.
    public func secret(_ plugin: PluginID, id: String, reply: @escaping (Result<String?, RPCError>) -> Void) { unimplemented() }
}

/// The real model, for `--ai-live` (the app implements it with LLMService).
public protocol LiveAIProvider: AnyObject {
    func run(_ request: AIRequest, stream: Bool, onCumulative: @escaping (String) -> Void,
             reply: @escaping (Result<AIAnswer, RPCError>) -> Void) -> Cancellable
}

/// One thread for everything `plugin run` does: it is the supervisor's clock and
/// scheduler AND, in-process, the JS thread. The CLI drives it until the run is
/// over. Tests use a deterministic implementation that runs queued work in order
/// and jumps virtual time forward when idle; the real one (SystemAdapters) runs on
/// the calling thread with real time.
public protocol RunLoopDriver: MonotonicClock, Scheduler, JSThreadScheduler {
    /// Runs work until `done()` is true or `timeout` seconds pass. False on timeout.
    func run(until done: () -> Bool, timeout: TimeInterval) -> Bool
}

/// Ends the process if the run loop stops turning (a plugin's infinite loop in
/// the in-process host cannot be interrupted). Lives in SystemAdapters; the CLI
/// only arms and disarms it.
public protocol Watchdog: AnyObject {
    func arm(timeout: TimeInterval)
    /// Called whenever the loop makes progress.
    func pet()
    func disarm()
}

/// Runs a JS plugin inside the command-line process instead of a sandboxed host
/// (inside an agent's sandbox a nested App Sandbox crashes at start, docs
/// section 14). It is a `ProcessLauncher`, so the supervisor cannot tell the
/// difference; messages go through the same encoding and line framing.
public final class InProcessHostLauncher: ProcessLauncher {
    public init(network: NetworkClient, loop: RunLoopDriver) { unimplemented() }
    public func launch(_ spec: LaunchSpec, events: ProcessEvents) throws -> RunningProcess { unimplemented() }
}

/// Everything `plugin run` needs from the outside.
public struct RunEnvironment {
    public var fileSystemRead: (String) throws -> Data
    public var resolve: (String) -> String
    /// Starts the real QDuoPluginHost / process plugins (disclaimed).
    public var launcher: ProcessLauncher
    public var loop: RunLoopDriver
    public var watchdog: Watchdog
    /// Used instead of `launcher` for JS plugins when `sandboxed`.
    public var inProcessLauncher: ProcessLauncher
    /// For `JSExportInspector` (inside an agent's sandbox only).
    public var limiter: ExecutionLimiter
    public var memory: MemoryProbe
    public var records: () -> InstallRecordStore.LoadResult
    public var realSecret: (PluginID, String) -> String?
    public var liveAI: LiveAIProvider?
    public var hostExecutable: String
    public var sandboxed: Bool
    public var qduoVersion: String
    public var locale: String
    public var ownURLSchemes: [String]

    public init(fileSystemRead: @escaping (String) throws -> Data, resolve: @escaping (String) -> String,
                launcher: ProcessLauncher, loop: RunLoopDriver, watchdog: Watchdog, inProcessLauncher: ProcessLauncher,
                limiter: ExecutionLimiter, memory: MemoryProbe, records: @escaping () -> InstallRecordStore.LoadResult,
                realSecret: @escaping (PluginID, String) -> String?, liveAI: LiveAIProvider?,
                hostExecutable: String, sandboxed: Bool, qduoVersion: String, locale: String, ownURLSchemes: [String]) {
        self.fileSystemRead = fileSystemRead; self.resolve = resolve; self.launcher = launcher; self.loop = loop
        self.watchdog = watchdog; self.inProcessLauncher = inProcessLauncher; self.limiter = limiter
        self.memory = memory
        self.records = records; self.realSecret = realSecret; self.liveAI = liveAI
        self.hostExecutable = hostExecutable; self.sandboxed = sandboxed; self.qduoVersion = qduoVersion
        self.locale = locale; self.ownURLSchemes = ownURLSchemes
    }
}

public final class RunHarness {
    public init(environment: RunEnvironment) { unimplemented() }

    /// Validates the folder (as `plugin validate`), decides the secret policy
    /// (`configPath` non-nil = a `--config` was given), runs on the loop until the
    /// call ends or `options.timeout` passes, and returns the exit code with the
    /// full (redacted) transcript.
    public func run(_ options: RunOptions, configPath: String?) -> (ExitCode, [TranscriptEvent]) {
        unimplemented()
    }
}
