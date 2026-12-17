import Foundation
import PluginModel
import PluginProtocol

/// What the app provides to plugins (docs/plugin-system.html, sections 5 and 8).
///
/// Called on the supervisor's queue. Implementations must not block it: anything
/// that touches the UI hops to the main thread, anything slow (network, keychain,
/// disk) runs on its own queue. Every `reply` and `onCumulative` MUST be called on
/// the supervisor's queue — the app hops back before calling — either before the
/// method returns or later.
public protocol HostServices: AnyObject {
    // Panel
    func showPanel(_ call: CallID, _ snapshot: PanelSnapshot)
    func showProgress(_ call: CallID, message: String?, fraction: Double?)
    func addButton(_ call: CallID, title: String, action: String, data: JSONValue?)
    func notify(_ call: CallID, title: String, body: String?)
    /// Values of the chosen items (one unless `multiple`); `.userCancelled` or
    /// `.interfaceClosed` when the user closes the panel.
    func choose(_ call: CallID, title: String?, items: [ChooseItem], multiple: Bool,
                reply: @escaping (Result<[JSONValue], RPCError>) -> Void)
    func input(_ call: CallID, title: String?, placeholder: String?, multiline: Bool,
               reply: @escaping (Result<String, RPCError>) -> Void)

    // Effects (already permission-checked)
    func perform(_ effect: Effect, for call: CallID, reply: @escaping (Result<Void, RPCError>) -> Void)

    // AI (already permission- and quota-checked). `onCumulative` receives the whole
    // text so far, as `LLMService.stream` does; the supervisor turns it into deltas.
    func runAI(_ request: AIRequest, stream: Bool, for call: CallID,
               onCumulative: @escaping (String) -> Void,
               reply: @escaping (Result<AIAnswer, RPCError>) -> Void) -> Cancellable

    // Storage and secrets for one plugin (asynchronous: the keychain may prompt in
    // builds without the shared access group, and disk can be slow).
    func storage(_ plugin: PluginID) -> PluginStorage
    func secret(_ plugin: PluginID, id: String, reply: @escaping (Result<String?, RPCError>) -> Void)
}

public enum Effect: Equatable, Sendable {
    case copy(String)
    case openURL(URL, inPreview: Bool)
    case quickLook(path: String)
    case revealInFinder(path: String)
    case speak(String)
}

public struct AIAnswer: Equatable, Sendable {
    public var text: String
    /// "provider/model" actually used.
    public var model: String
    public init(text: String, model: String) { self.text = text; self.model = model }
}

/// A plugin's key-value storage, kept by the app (on disk, off the main thread).
/// Same threading rule as `HostServices`: replies on the supervisor's queue.
public protocol PluginStorage: AnyObject {
    func get(_ key: String, reply: @escaping (Result<JSONValue?, RPCError>) -> Void)
    func set(_ key: String, _ value: JSONValue, reply: @escaping (Result<Void, RPCError>) -> Void)
    func delete(_ key: String, reply: @escaping (Result<Void, RPCError>) -> Void)
    func keys(reply: @escaping (Result<[String], RPCError>) -> Void)
    /// Sizes of what is stored, to seed the `StorageLedger` when the plugin starts.
    func storedSizes(reply: @escaping ([String: Int]) -> Void)
}

/// Things the app shows outside any one call. Every text passed here went
/// through the plugin's `SecretRedactor` first (secrets it was given become
/// `<secret>`).
public protocol SupervisorDelegate: AnyObject {
    func plugin(_ plugin: PluginID, didLog level: LogLevel, _ message: String)
    /// The plugin was switched off (crash loop); the app notifies the user.
    func pluginWasDisabled(_ plugin: PluginID, reason: DisableReason)
    func plugin(_ plugin: PluginID, protocolProblem: String)
}

public enum DisableReason: Equatable, Sendable {
    case crashedRepeatedly
}

/// Everything the supervisor needs to start and talk to one plugin.
public struct RegisteredPlugin: Equatable, Sendable {
    public var manifest: PluginManifest
    /// From the install record, not the manifest on disk.
    public var grants: Permissions
    public var launch: LaunchSpec
    /// JS plugins: the hashed main.js bytes passed in `initialize`.
    public var source: String?
    public var preferences: [String: JSONValue]
    /// JS host (memory limit applies) or process plugin (no memory limit).
    public var isJSHost: Bool

    public init(manifest: PluginManifest, grants: Permissions, launch: LaunchSpec, source: String?,
                preferences: [String: JSONValue], isJSHost: Bool) {
        self.manifest = manifest; self.grants = grants; self.launch = launch; self.source = source
        self.preferences = preferences; self.isJSHost = isJSHost
    }
}

/// How a call ended.
public enum CallOutcome: Equatable, Sendable {
    /// `panel` is the final panel content when the plugin wrote to it.
    case finished(CallResult, panel: PanelSnapshot?)
    case failed(CallFailure)
}

public enum CallFailure: Equatable, Sendable {
    /// The plugin answered with an error. Its message went through the redactor.
    case pluginError(RPCError)
    case timedOut(CallExpiry)
    case cancelled
    /// The process ended during the call. `stderrTail`: the last 20 lines.
    case processExited(ExitStatus, stderrTail: String)
    case couldNotStart(StartFailure)
    /// `PluginLimits.maxConcurrentCalls` calls already running in this plugin.
    case busy
    case tooManyLongTasks
    case pluginDisabled
    case pluginNotRegistered
    /// The manifest lists the action but the code does not export it.
    case notExported(String)
    case invalidResult(CallResult.Problem)
    /// The process was ended for using too much memory.
    case memoryLimit(UInt64)
    /// The process was ended for a broken stream (overflowing line, not UTF-8,
    /// write queue full).
    case protocolViolation(String)
    /// The plugin was removed or replaced while the call waited.
    case pluginRemoved
}

public enum StartFailure: Equatable, Sendable {
    case launch(LaunchError)
    case initializeTimedOut
    case initializeFailed(RPCError)
    case unsupportedAPIVersion(Int)
    case exitedDuringStart(ExitStatus, stderrTail: String)
}

/// Fixed settings (overridable in tests).
public struct SupervisorConfiguration: Sendable {
    public var qduoVersion: String
    public var locale: String
    public var ownURLSchemes: [String]
    public var idleExit: TimeInterval = PluginLimits.idleExit
    public var initializeTimeout: TimeInterval = PluginLimits.initializeTimeout
    public var memoryCheckInterval: TimeInterval = PluginLimits.memoryCheckInterval

    public init(qduoVersion: String, locale: String, ownURLSchemes: [String]) {
        self.qduoVersion = qduoVersion; self.locale = locale; self.ownURLSchemes = ownURLSchemes
    }
}

/// Runs every plugin process and every call (docs sections 8, 9, 11).
///
/// Single-threaded: call it only from its queue (see SystemInterfaces.swift).
/// Call ids are unique across the whole supervisor (they are how the app and
/// `cancel` refer to calls). A call's working time starts when `action.run` /
/// `translator.translate` is sent, not while its process starts. The supervisor
/// owns each process's event sink; a `RunningProcess` holds it weakly.
public final class PluginSupervisor {
    public init(launcher: ProcessLauncher, clock: MonotonicClock, scheduler: Scheduler,
                memory: MemoryProbe, services: HostServices, delegate: SupervisorDelegate?,
                configuration: SupervisorConfiguration) {
        unimplemented()
    }

    // MARK: Plugins

    /// Adds or replaces a plugin. Replacing one (an update) lets its running calls
    /// finish on the old process (up to their timeouts); new calls go to the new
    /// version. Re-registering clears its crash count.
    public func register(_ plugin: RegisteredPlugin) { unimplemented() }

    /// Removes a plugin: running calls fail with `.pluginRemoved`, the process is
    /// stopped.
    public func unregister(_ plugin: PluginID) { unimplemented() }

    /// Whether the plugin has calls running (the app asks before replacing a
    /// process plugin's folder, docs section 13).
    public func hasRunningCalls(_ plugin: PluginID) -> Bool { unimplemented() }

    public func isDisabled(_ plugin: PluginID) -> Bool { unimplemented() }

    /// Sends `preferences.changed` if the process is running; otherwise the new
    /// values go in the next `initialize`.
    public func updatePreferences(_ plugin: PluginID, _ preferences: [String: JSONValue]) { unimplemented() }

    // MARK: Calls

    /// Starts an action call. `completion` runs exactly once, on the supervisor's
    /// queue — possibly before this returns, when the call fails at once (`.busy`,
    /// `.pluginDisabled`, a launch failure). Returns the call's id either way.
    @discardableResult
    public func runAction(_ plugin: PluginID, action: String, context: PluginContext, data: JSONValue?,
                          completion: @escaping (CallOutcome) -> Void) -> CallID {
        unimplemented()
    }

    /// Starts a translator call. Only `.text` results are valid.
    @discardableResult
    public func translate(_ plugin: PluginID, translator: String, text: String, from: String?, to: String,
                          completion: @escaping (CallOutcome) -> Void) -> CallID {
        unimplemented()
    }

    /// The user closed the panel or pressed cancel. The call ends at once as
    /// `.cancelled`; the plugin gets `call.cancel` and has
    /// `PluginLimits.cancelGrace` to answer before its process is ended.
    public func cancel(_ call: CallID) { unimplemented() }

    /// The panel finished drawing `snapshot` for `call` (paces refreshes).
    public func panelDidRender(_ call: CallID, duration: TimeInterval) { unimplemented() }

    // MARK: Shutdown

    /// QDuo is quitting: every call fails `.pluginRemoved`, every process gets the
    /// stop sequence. `completion` runs when all have exited or been killed.
    public func stopAll(completion: @escaping () -> Void) { unimplemented() }

    // MARK: Inspection (for the settings page and tests)

    public enum ProcessState: Equatable, Sendable {
        case notRunning, starting, ready, stopping
    }
    public func processState(_ plugin: PluginID) -> ProcessState { unimplemented() }
    public func runningCalls(_ plugin: PluginID) -> [CallID] { unimplemented() }
}
