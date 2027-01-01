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
    func input(_ call: CallID, title: String?, placeholder: String?, multiline: Bool, menus: [InputMenu],
               reply: @escaping (Result<InputAnswer, RPCError>) -> Void)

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
    private let launcher: ProcessLauncher
    private let clock: MonotonicClock
    private let scheduler: Scheduler
    private let memory: MemoryProbe
    private let services: HostServices
    private weak var delegate: SupervisorDelegate?
    private let configuration: SupervisorConfiguration

    private var plugins: [PluginID: PluginEntry] = [:]
    /// Every process still running, current or retiring (they hold their event
    /// sink weakly, so this keeps it alive).
    private var processes: [ObjectIdentifier: PluginProcess] = [:]
    private var calls: [CallID: Call] = [:]
    private var crashes = CrashLedger()
    private var longTasks = LongTaskSlots()
    /// Kept across re-registration: a secret given to the old version stays hidden.
    private var redactors: [PluginID: SecretRedactor] = [:]
    private var nextCall = 0
    private var stopAllCompletion: (() -> Void)?

    public init(launcher: ProcessLauncher, clock: MonotonicClock, scheduler: Scheduler,
                memory: MemoryProbe, services: HostServices, delegate: SupervisorDelegate?,
                configuration: SupervisorConfiguration) {
        self.launcher = launcher
        self.clock = clock
        self.scheduler = scheduler
        self.memory = memory
        self.services = services
        self.delegate = delegate
        self.configuration = configuration
    }

    // MARK: Plugins

    /// Adds or replaces a plugin. Replacing one (an update) lets its running calls
    /// finish on the old process (up to their timeouts); new calls go to the new
    /// version. Re-registering clears its crash count.
    public func register(_ plugin: RegisteredPlugin) {
        let id = plugin.manifest.id
        if let old = plugins[id], let process = old.current {
            old.current = nil
            retire(process)
        }
        let entry = PluginEntry(plugin)
        entry.storage = plugins[id]?.storage
        plugins[id] = entry
        crashes.reset(id)
    }

    /// Removes a plugin: running calls fail with `.pluginRemoved`, the process is
    /// stopped.
    public func unregister(_ plugin: PluginID) {
        guard let entry = plugins.removeValue(forKey: plugin) else { return }
        for call in activeCalls(of: plugin) { end(call, .failed(.pluginRemoved), notifyPlugin: false) }
        if let process = entry.current { stop(process, gracefully: true) }
        for process in processes.values where process.plugin == plugin { stop(process, gracefully: true) }
    }

    /// Whether the plugin has calls running (the app asks before replacing a
    /// process plugin's folder, docs section 13).
    public func hasRunningCalls(_ plugin: PluginID) -> Bool { !activeCalls(of: plugin).isEmpty }

    public func isDisabled(_ plugin: PluginID) -> Bool { plugins[plugin]?.disabled ?? false }

    /// Sends `preferences.changed` if the process is running; otherwise the new
    /// values go in the next `initialize`.
    public func updatePreferences(_ plugin: PluginID, _ preferences: [String: JSONValue]) {
        guard let entry = plugins[plugin] else { return }
        entry.plugin.preferences = preferences
        guard let process = entry.current, process.state != .stopping else { return }
        process.send(.notification(method: Method.preferencesChanged, params: ["preferences": .object(preferences)]))
    }

    // MARK: Calls

    /// Starts an action call. `completion` runs exactly once, on the supervisor's
    /// queue — possibly before this returns, when the call fails at once (`.busy`,
    /// `.pluginDisabled`, a launch failure). Returns the call's id either way.
    @discardableResult
    public func runAction(_ plugin: PluginID, action: String, context: PluginContext, data: JSONValue?,
                          completion: @escaping (CallOutcome) -> Void) -> CallID {
        let id = newCallID()
        guard let entry = plugins[plugin] else { completion(.failed(.pluginNotRegistered)); return id }
        guard let declared = entry.plugin.manifest.actions.first(where: { $0.id == action }) else {
            completion(.failed(.notExported(action)))
            return id
        }
        let grants = entry.plugin.grants
        let filtered = context.filtered(by: grants.context).truncatingText(toUTF8Bytes: PluginLimits.maxTextBytes)
        let call = Call(id: id, plugin: plugin, kind: .action(id: action), longRunning: declared.longRunning,
                        workBudget: TimeInterval(declared.effectiveTimeoutSeconds),
                        contextPaths: Set(filtered.paths ?? []), completion: completion)
        call.request = { process in
            let params = ActionRunParams(call: id, action: action, context: filtered, data: data)
            return (Method.actionRun, params.json, process.exports.actions.contains(action) ? nil : action)
        }
        start(call, entry: entry)
        return id
    }

    /// Starts a translator call. Only `.text` results are valid.
    @discardableResult
    public func translate(_ plugin: PluginID, translator: String, text: String, from: String?, to: String,
                          completion: @escaping (CallOutcome) -> Void) -> CallID {
        let id = newCallID()
        guard let entry = plugins[plugin] else { completion(.failed(.pluginNotRegistered)); return id }
        guard entry.plugin.manifest.translators.contains(where: { $0.id == translator }) else {
            completion(.failed(.notExported(translator)))
            return id
        }
        let call = Call(id: id, plugin: plugin, kind: .translate(translator: translator), longRunning: false,
                        workBudget: TimeInterval(ManifestLimits.defaultTimeoutSeconds), contextPaths: [],
                        completion: completion)
        call.request = { process in
            let params = TranslateParams(call: id, translator: translator, text: text, from: from, to: to)
            return (Method.translate, params.json, process.exports.translators.contains(translator) ? nil : translator)
        }
        start(call, entry: entry)
        return id
    }

    private func newCallID() -> CallID {
        nextCall += 1
        return CallID("call-\(nextCall)")
    }

    private func start(_ call: Call, entry: PluginEntry) {
        if entry.disabled { return call.completion(.failed(.pluginDisabled)) }
        if activeCalls(of: call.plugin).count >= PluginLimits.maxConcurrentCalls { return call.completion(.failed(.busy)) }
        if call.longRunning && !longTasks.acquire(call.id) { return call.completion(.failed(.tooManyLongTasks)) }
        let process: PluginProcess
        if let current = entry.current, current.state != .stopping {
            process = current
        } else {
            if let stopping = entry.current { entry.current = nil; processes[ObjectIdentifier(stopping)] = stopping }
            do {
                process = try launch(entry)
            } catch {
                if call.longRunning { longTasks.release(call.id) }
                return call.completion(.failed(.couldNotStart(.launch(error as! LaunchError))))
            }
        }
        calls[call.id] = call
        call.process = process
        process.calls.append(call)
        process.idleTimer?.cancel()
        if process.state == .ready { send(call) }
    }

    /// The user closed the panel or pressed cancel. The call ends at once as
    /// `.cancelled`; the plugin gets `call.cancel` and has
    /// `PluginLimits.cancelGrace` to answer before its process is ended.
    public func cancel(_ call: CallID) {
        guard let call = calls[call], !call.completed else { return }
        end(call, .failed(.cancelled), notifyPlugin: true)
    }

    /// The panel finished drawing `snapshot` for `call` (paces refreshes).
    public func panelDidRender(_ call: CallID, duration: TimeInterval) {
        guard let call = calls[call], !call.completed else { return }
        call.panel.didRender(duration: duration, at: clock.now)
        flushPanel(call)
    }

    // MARK: Shutdown

    /// QDuo is quitting: every call fails `.pluginRemoved`, every process gets the
    /// stop sequence. `completion` runs when all have exited or been killed.
    public func stopAll(completion: @escaping () -> Void) {
        for call in calls.values.sorted(by: { $0.id.rawValue < $1.id.rawValue }) where !call.completed {
            end(call, .failed(.pluginRemoved), notifyPlugin: false)
        }
        for entry in plugins.values { if let p = entry.current { entry.current = nil; processes[ObjectIdentifier(p)] = p } }
        if processes.isEmpty { return completion() }
        stopAllCompletion = completion
        for process in processes.values { stop(process, gracefully: true) }
    }

    // MARK: Inspection (for the settings page and tests)

    public enum ProcessState: Equatable, Sendable {
        case notRunning, starting, ready, stopping
    }

    public func processState(_ plugin: PluginID) -> ProcessState { plugins[plugin]?.current?.state ?? .notRunning }

    public func runningCalls(_ plugin: PluginID) -> [CallID] { activeCalls(of: plugin).map(\.id) }

    private func activeCalls(of plugin: PluginID) -> [Call] {
        calls.values.filter { $0.plugin == plugin && !$0.completed }.sorted { $0.serial < $1.serial }
    }

    // MARK: Processes

    private func launch(_ entry: PluginEntry) throws -> PluginProcess {
        let process = PluginProcess(supervisor: self, plugin: entry.plugin)
        process.running = try launcher.launch(entry.plugin.launch, events: process)
        processes[ObjectIdentifier(process)] = process
        entry.current = process
        let plugin = entry.plugin
        let params = InitializeParams(apiVersion: PluginManifest.supportedAPIVersions.upperBound,
                                      qduoVersion: configuration.qduoVersion, locale: configuration.locale,
                                      pluginID: plugin.manifest.id, pluginVersion: plugin.manifest.version.description,
                                      grants: plugin.grants, preferences: plugin.preferences, source: plugin.source)
        process.request(Method.initialize, params.json, purpose: .initialize)
        process.initTimer = scheduler.schedule(after: configuration.initializeTimeout) { [weak self, weak process] in
            guard let self, let process, process.state == .starting else { return }
            self.failStart(process, .initializeTimedOut)
        }
        if plugin.isJSHost { watchMemory(process) }
        return process
    }

    private func watchMemory(_ process: PluginProcess) {
        process.memoryTimer = scheduler.schedule(after: configuration.memoryCheckInterval) { [weak self, weak process] in
            guard let self, let process, !process.exited, let pid = process.running?.pid else { return }
            if case .overLimit(let bytes) = MemoryWatch(limit: PluginLimits.jsHostMemoryLimit).verdict(footprint: self.memory.footprint(of: pid)) {
                self.kill(process, because: .memoryLimit(bytes))
                return
            }
            self.watchMemory(process)
        }
    }

    /// Ends the process at once; calls still on it fail with `reason`.
    private func kill(_ process: PluginProcess, because reason: CallFailure?) {
        if process.failure == nil { process.failure = reason }
        process.requestedExit = true
        process.state = .stopping
        process.running?.send(.kill)
    }

    private func failStart(_ process: PluginProcess, _ failure: StartFailure) {
        let waiting = process.calls.filter { !$0.completed }
        for call in waiting { end(call, .failed(.couldNotStart(failure)), notifyPlugin: false) }
        kill(process, because: nil)
    }

    /// A newer version took over: stop once the running calls are done.
    private func retire(_ process: PluginProcess) {
        process.retiring = true
        if process.calls.isEmpty { stop(process, gracefully: true) }
    }

    private func stop(_ process: PluginProcess, gracefully: Bool) {
        guard !process.exited, process.stop == nil else { return }
        process.idleTimer?.cancel()
        process.requestedExit = true
        process.state = .stopping
        var sequence = StopSequence(gracefully: gracefully)
        let first = sequence.start(at: clock.now)
        process.stop = sequence
        perform(first.0, on: process)
        scheduleStopStep(process, at: first.nextAt)
    }

    private func scheduleStopStep(_ process: PluginProcess, at time: TimeInterval?) {
        guard let time else { return }
        process.stopTimer = scheduler.schedule(after: time - clock.now) { [weak self, weak process] in
            guard let self, let process, !process.exited, var sequence = process.stop else { return }
            let next = sequence.advance(at: self.clock.now)
            process.stop = sequence
            self.perform(next.0, on: process)
            self.scheduleStopStep(process, at: next.nextAt)
        }
    }

    private func perform(_ step: StopSequence.Step, on process: PluginProcess) {
        switch step {
        case .sendShutdownRequest:
            process.request(Method.shutdown, [:], purpose: .shutdown)
            process.running?.closeStdin()
        case .sendTerminate: process.running?.send(.terminate)
        case .sendKill: process.running?.send(.kill)
        case .done: break
        }
    }

    private func becameIdle(_ process: PluginProcess) {
        guard process.calls.isEmpty, !process.exited else { return }
        if process.retiring { return stop(process, gracefully: true) }
        guard process.state == .ready else { return }
        process.idleTimer?.cancel()
        process.idleTimer = scheduler.schedule(after: configuration.idleExit) { [weak self, weak process] in
            guard let self, let process, process.calls.isEmpty else { return }
            self.stop(process, gracefully: true)
        }
    }

    // MARK: Process events

    fileprivate func stdout(_ data: Data, from process: PluginProcess) {
        guard !process.exited else { return }
        for output in process.framer.append(data) {
            guard case .line(let line) = output else {
                return kill(process, because: .protocolViolation("a line longer than \(PluginLimits.maxMessageBytes) bytes"))
            }
            switch RPCMessage.decode(line) {
            case .notUTF8:
                return kill(process, because: .protocolViolation("output that is not UTF-8"))
            case .notJSON(let text):
                log(process.plugin, .info, text)
            case .invalid(let reason):
                problem(process.plugin, "invalid message (\(reason)): \(String(decoding: line, as: UTF8.self))")
            case .message(let message):
                handle(message, from: process)
            }
        }
    }

    fileprivate func stderr(_ data: Data, from process: PluginProcess) {
        for line in process.stderrTail.append(data) { log(process.plugin, .info, line) }
    }

    fileprivate func stdoutClosed(_ process: PluginProcess) {
        guard process.state != .stopping else { return }
        kill(process, because: nil)
    }

    fileprivate func exited(_ process: PluginProcess, _ status: ExitStatus) {
        process.exited = true
        for timer in [process.initTimer, process.idleTimer, process.memoryTimer, process.stopTimer] { timer?.cancel() }
        let tail = process.stderrTail.finish()
        let wasStarting = process.state == .starting
        for call in process.calls where !call.completed {
            let failure: CallFailure = wasStarting ? .couldNotStart(.exitedDuringStart(status, stderrTail: tail))
                : process.failure ?? .processExited(status, stderrTail: tail)
            end(call, .failed(failure), notifyPlugin: false)
        }
        for call in process.calls { forget(call) }
        process.calls = []
        processes[ObjectIdentifier(process)] = nil
        let id = process.plugin
        if let entry = plugins[id], entry.current === process { entry.current = nil }
        let crashed = !process.requestedExit && status != .exited(code: 0)
        if crashed, let entry = plugins[id], crashes.recordCrash(id, at: clock.now), !entry.disabled {
            entry.disabled = true
            delegate?.pluginWasDisabled(id, reason: .crashedRepeatedly)
        }
        if processes.isEmpty, let done = stopAllCompletion {
            stopAllCompletion = nil
            done()
        }
    }

    // MARK: Messages from a plugin

    private func handle(_ message: RPCMessage, from process: PluginProcess) {
        switch message {
        case .response(let id, let result): reply(id, .success(result), from: process)
        case .error(let id?, let error): reply(id, .failure(error), from: process)
        case .error(nil, let error): problem(process.plugin, "error without an id: \(error.message)")
        case .request(let id, let method, let params): incoming(method, params, id: id, from: process)
        case .notification(let method, let params): incoming(method, params, id: nil, from: process)
        }
    }

    private func reply(_ id: RPCID, _ result: Result<JSONValue, RPCError>, from process: PluginProcess) {
        guard process.pending.resolve(id) != .unknown, let purpose = process.purposes.removeValue(forKey: id) else {
            return problem(process.plugin, "a reply to request \(id), which is not waiting for one")
        }
        switch purpose {
        case .initialize: initialized(process, result)
        case .shutdown: break
        case .call(let call): finished(call, result)
        }
    }

    private func initialized(_ process: PluginProcess, _ result: Result<JSONValue, RPCError>) {
        guard process.state == .starting else { return }
        process.initTimer?.cancel()
        let answer: InitializeResult
        switch result.flatMap(InitializeResult.parse) {
        case .failure(let error): return failStart(process, .initializeFailed(redacted(error, process.plugin)))
        case .success(let a): answer = a
        }
        guard PluginManifest.supportedAPIVersions.contains(answer.apiVersion) else {
            return failStart(process, .unsupportedAPIVersion(answer.apiVersion))
        }
        process.exports = answer
        process.state = .ready
        for warning in answer.loadWarnings { log(process.plugin, .warn, warning) }
        for call in process.calls where !call.completed { send(call) }
        becameIdle(process)
    }

    /// Sends the call's request; its working time starts now.
    private func send(_ call: Call) {
        guard let process = call.process, let build = call.request else { return }
        let (method, params, missing) = build(process)
        if let missing {
            end(call, .failed(.notExported(missing)), notifyPlugin: false)
            return forget(call)
        }
        call.state = CallState(id: call.id, kind: call.kind, longRunning: call.longRunning, startedAt: clock.now,
                               workBudget: call.workBudget, contextPaths: call.contextPaths)
        call.rpcID = process.request(method, params, purpose: .call(call))
        scheduleExpiry(call)
    }

    private func finished(_ call: Call, _ result: Result<JSONValue, RPCError>) {
        defer { forget(call) }
        guard !call.completed else { return }
        let outcome: CallOutcome
        switch result {
        case .failure(let error):
            outcome = .failed(.pluginError(redacted(error, call.plugin)))
        case .success(let value):
            switch CallResult.parse(value) {
            case .failure(let problem):
                outcome = .failed(.invalidResult(problem))
            case .success(let parsed):
                if case .translate = call.kind, !PluginSupervisor.isText(parsed) {
                    outcome = .failed(.invalidResult(.wrongType("translator result must be text")))
                } else {
                    let final = call.state?.wroteToPanel == true ? (call.panel.finish() ?? call.panel.shown) : nil
                    outcome = .finished(parsed, panel: final)
                }
            }
        }
        end(call, outcome, notifyPlugin: false)
    }

    private static func isText(_ result: CallResult) -> Bool {
        if case .text = result { return true }
        return false
    }

    /// The call is over for the app. With `notifyPlugin` (cancel, timeout) the
    /// plugin gets `call.cancel` and the grace period; otherwise the call is done.
    private func end(_ call: Call, _ outcome: CallOutcome, notifyPlugin: Bool) {
        guard !call.completed else { return }
        call.completed = true
        call.panelTimer?.cancel()
        if call.longRunning { longTasks.release(call.id) }
        let code: PluginErrorCode
        switch outcome {
        case .failed(.cancelled): code = .userCancelled
        case .failed(.timedOut): code = .timedOut
        default: code = .callEnded
        }
        for (id, cancellable) in call.waiting.sorted(by: { $0.key.description < $1.key.description }) {
            cancellable?.cancel()
            call.process?.send(.error(id: id, RPCError(code, "the call ended before this was answered")))
        }
        call.waiting = [:]
        call.completion(outcome)
        guard notifyPlugin else {
            call.expiryTimer?.cancel()
            return
        }
        // Never sent (the process is still starting): nothing to tell the plugin.
        guard call.state != nil, let process = call.process else { return forget(call) }
        call.state?.cancel(at: clock.now)
        process.send(.notification(method: Method.callCancel, params: ["call": .string(call.id.rawValue)]))
        scheduleExpiry(call)
    }

    /// Removes a call that needs nothing more from its process.
    private func forget(_ call: Call) {
        call.expiryTimer?.cancel()
        calls[call.id] = nil
        guard let process = call.process else { return }
        process.calls.removeAll { $0 === call }
        becameIdle(process)
    }

    private func scheduleExpiry(_ call: Call) {
        call.expiryTimer?.cancel()
        guard let state = call.state, let at = state.nextCheck(after: clock.now) else { return }
        // At least a millisecond: a timer that fired a hair early must not spin.
        call.expiryTimer = scheduler.schedule(after: max(0.001, at - clock.now)) { [weak self, weak call] in
            guard let self, let call else { return }
            self.checkExpiry(call)
        }
    }

    private func checkExpiry(_ call: Call) {
        guard let state = call.state else { return }
        switch state.expiry(at: clock.now) {
        case nil:
            scheduleExpiry(call)
        case .cancelGraceOver?:
            // The plugin did not answer after call.cancel: it may be stuck in a
            // loop. Its other calls end with the process.
            if let process = call.process { kill(process, because: nil) }
        case let expiry?:
            end(call, .failed(.timedOut(expiry)), notifyPlugin: true)
        }
    }

    private func incoming(_ method: String, _ params: JSONValue?, id: RPCID?, from process: PluginProcess) {
        let request: PluginRequest
        switch PluginRequest.parse(method: method, params: params) {
        case .failure(let error):
            if let id { process.send(.error(id: id, error)) } else { problem(process.plugin, "\(method): \(error.message)") }
            return
        case .success(let r): request = r
        }
        if let id, !request.expectsReply {
            return process.send(.error(id: id, .invalidRequest("\(method) is a notification; send it without an id")))
        }
        if id == nil && request.expectsReply {
            return problem(process.plugin, "\(method) needs a reply; send it as a request with an id")
        }
        let call = request.call.flatMap { calls[$0] }.flatMap { $0.plugin == process.plugin && $0.process === process ? $0 : nil }
        var state = call?.state
        let gate = PermissionGate(grants: process.registered.grants, ownURLSchemes: configuration.ownURLSchemes,
                                  secretIDs: Set(process.registered.manifest.preferences.filter { $0.kind == .secret }.map(\.id)))
        let anyActive = !activeCalls(of: process.plugin).isEmpty
        let decision = gate.check(request, call: &state, anyCallActive: anyActive)
        if let call, let state { call.state = state }
        if case .deny(let error) = decision {
            if let id { process.send(.error(id: id, error)) } else {
                log(process.plugin, .warn, "dropped \(method): \(error.message)")
            }
            return
        }
        perform(request, id: id, call: call, process: process)
    }

    private func perform(_ request: PluginRequest, id: RPCID?, call: Call?, process: PluginProcess) {
        let plugin = process.plugin
        func answer(_ result: Result<JSONValue, RPCError>) {
            guard let id, !process.exited else { return }
            switch result {
            case .success(let value): process.send(.response(id: id, result: value))
            case .failure(let error): process.send(.error(id: id, error))
            }
        }
        switch request {
        case .uiAppend(_, let text):
            call!.state?.noteWroteToPanel()
            call!.panel.append(text)
            flushPanel(call!)
        case .uiSet(_, let markdown):
            call!.state?.noteWroteToPanel()
            call!.panel.set(markdown)
            flushPanel(call!)
        case .uiProgress(let c, let message, let fraction): services.showProgress(c, message: message, fraction: fraction)
        case .uiAddButton(let c, let title, let action, let data): services.addButton(c, title: title, action: action, data: data)
        case .uiNotify(let c, let title, let body): services.notify(c, title: title, body: body)
        case .uiChoose(let c, let title, let items, let multiple):
            wait(call!, id!) { done in
                self.services.choose(c, title: title, items: items, multiple: multiple) { done($0.map(JSONValue.array)) }
                return nil
            }
        case .uiInput(let c, let title, let placeholder, let multiline, let menus):
            wait(call!, id!) { done in
                self.services.input(c, title: title, placeholder: placeholder, multiline: multiline, menus: menus) { done($0.map { $0.json(for: menus) }) }
                return nil
            }
        case .effectCopy(let c, let text): effect(.copy(text), c, answer)
        case .effectOpenURL(let c, let url, let inPreview): effect(.openURL(URL(string: url)!, inPreview: inPreview), c, answer)
        case .effectQuickLook(let c, let path): effect(.quickLook(path: path), c, answer)
        case .effectRevealInFinder(let c, let path): effect(.revealInFinder(path: path), c, answer)
        case .effectSpeak(let c, let text): effect(.speak(text), c, answer)
        case .aiComplete(let c, let ai), .aiStream(let c, let ai):
            let stream = request.method == "ai.stream"
            var tracker = DeltaTracker()
            wait(call!, id!) { done in
                self.services.runAI(ai, stream: stream, for: c, onCumulative: { [weak call] text in
                    guard stream, let call, call.waiting[id!] != nil else { return }
                    let delta = tracker.delta(forCumulative: text)
                    guard !delta.delta.isEmpty || delta.restarted else { return }
                    process.send(.notification(method: Method.aiDelta, params: AIDelta(request: id!, text: delta.delta, reset: delta.restarted).json))
                }, reply: { done($0.map { ["text": .string($0.text), "model": .string($0.model)] }) })
            }
        case .storageGet, .storageSet, .storageDelete, .storageKeys:
            storage(request, plugin: plugin, answer: answer)
        case .secretsGet(_, let secretID):
            services.secret(plugin, id: secretID) { [weak self] result in
                if case .success(let value?) = result { self?.redactors[plugin, default: SecretRedactor()].register(value) }
                answer(result.map { $0.map(JSONValue.string) ?? .null })
            }
        case .log(let level, let message):
            log(plugin, level, message)
        }
    }

    private func effect(_ effect: Effect, _ call: CallID, _ answer: @escaping (Result<JSONValue, RPCError>) -> Void) {
        services.perform(effect, for: call) { answer($0.map { .null }) }
    }

    /// A request answered later (the user, or QDuo's AI): the call's working
    /// clock pauses until the answer, and the call's end answers it instead.
    private func wait(_ call: Call, _ id: RPCID,
                      _ begin: (@escaping (Result<JSONValue, RPCError>) -> Void) -> Cancellable?) {
        call.state?.beginWait(at: clock.now)
        scheduleExpiry(call)
        call.waiting[id] = .some(nil)
        let cancellable = begin { [weak self, weak call] result in
            guard let self, let call, call.waiting.removeValue(forKey: id) != nil else { return }
            call.state?.endWait(at: self.clock.now)
            self.scheduleExpiry(call)
            switch result {
            case .success(let value): call.process?.send(.response(id: id, result: value))
            case .failure(let error): call.process?.send(.error(id: id, error))
            }
        }
        if call.waiting[id] != nil { call.waiting[id] = .some(cancellable) }
    }

    private func storage(_ request: PluginRequest, plugin: PluginID,
                         answer: @escaping (Result<JSONValue, RPCError>) -> Void) {
        guard let entry = plugins[plugin] else { return answer(.failure(RPCError(.callEnded, "the plugin was removed"))) }
        let store = services.storage(plugin)
        guard let ledger = entry.storage else {
            // Seed the size ledger from what is on disk, then carry on.
            entry.storageWaiting.append { [weak self] in self?.storage(request, plugin: plugin, answer: answer) }
            if entry.storageWaiting.count == 1 {
                store.storedSizes { sizes in
                    entry.storage = StorageLedger(sizes: sizes)
                    let waiting = entry.storageWaiting
                    entry.storageWaiting = []
                    waiting.forEach { $0() }
                }
            }
            return
        }
        switch request {
        case .storageGet(let key):
            store.get(key) { answer($0.map { $0 ?? .null }) }
        case .storageSet(let key, let value):
            var updated = ledger
            guard updated.set(key, valueBytes: value.serialized().count) else {
                return answer(.failure(RPCError(.limitExceeded, "storage is limited to \(PluginLimits.maxStorageBytes) bytes, \(PluginLimits.maxStorageValueBytes) per value")))
            }
            entry.storage = updated
            store.set(key, value) { answer($0.map { .null }) }
        case .storageDelete(let key):
            entry.storage?.delete(key)
            store.delete(key) { answer($0.map { .null }) }
        default:
            store.keys { answer($0.map { .array($0.map(JSONValue.string)) }) }
        }
    }

    private func flushPanel(_ call: Call) {
        guard !call.completed else { return }
        if let snapshot = call.panel.takeIfDue(at: clock.now) { services.showPanel(call.id, snapshot) }
        call.panelTimer?.cancel()
        guard let due = call.panel.dueTime() else { return }
        call.panelTimer = scheduler.schedule(after: max(0, due - clock.now)) { [weak self, weak call] in
            guard let self, let call else { return }
            self.flushPanel(call)
        }
    }

    // MARK: Logs

    private func redactor(_ plugin: PluginID) -> SecretRedactor { redactors[plugin] ?? SecretRedactor() }

    private func redacted(_ error: RPCError, _ plugin: PluginID) -> RPCError {
        var e = error
        e.message = redactor(plugin).redact(e.message)
        return e
    }

    private func log(_ plugin: PluginID, _ level: LogLevel, _ message: String) {
        delegate?.plugin(plugin, didLog: level, redactor(plugin).redact(message))
    }

    private func problem(_ plugin: PluginID, _ message: String) {
        delegate?.plugin(plugin, protocolProblem: redactor(plugin).redact(message))
    }
}

// MARK: - Bookkeeping

private final class PluginEntry {
    var plugin: RegisteredPlugin
    var current: PluginProcess?
    var disabled = false
    var storage: StorageLedger?
    var storageWaiting: [() -> Void] = []
    init(_ plugin: RegisteredPlugin) { self.plugin = plugin }
}

private final class Call {
    private static var counter = 0
    let id: CallID
    let serial: Int
    let plugin: PluginID
    let kind: CallState.Kind
    let longRunning: Bool
    let workBudget: TimeInterval
    let contextPaths: Set<String>
    let completion: (CallOutcome) -> Void
    /// Builds the request when the process is ready: method, params, and the
    /// name the code does not export (if so).
    var request: ((PluginProcess) -> (String, JSONValue, String?))?
    weak var process: PluginProcess?
    var state: CallState?
    var rpcID: RPCID?
    var completed = false
    var panel = PanelCoalescer()
    var panelTimer: Cancellable?
    var expiryTimer: Cancellable?
    /// Requests from the plugin waiting on the user or on AI, with what stops them.
    var waiting: [RPCID: Cancellable?] = [:]

    init(id: CallID, plugin: PluginID, kind: CallState.Kind, longRunning: Bool, workBudget: TimeInterval,
         contextPaths: Set<String>, completion: @escaping (CallOutcome) -> Void) {
        Call.counter += 1
        self.serial = Call.counter
        self.id = id; self.plugin = plugin; self.kind = kind; self.longRunning = longRunning
        self.workBudget = workBudget; self.contextPaths = contextPaths; self.completion = completion
    }
}

private final class PluginProcess: ProcessEvents {
    enum Purpose { case initialize, shutdown, call(Call) }

    weak var supervisor: PluginSupervisor?
    let registered: RegisteredPlugin
    var plugin: PluginID { registered.manifest.id }
    var running: RunningProcess?
    var state: PluginSupervisor.ProcessState = .starting
    var framer = LineFramer()
    var stderrTail = StderrTail()
    var pending = PendingRequests()
    var purposes: [RPCID: Purpose] = [:]
    var exports = InitializeResult(apiVersion: 0, actions: [], translators: [])
    var calls: [Call] = []
    var retiring = false
    var requestedExit = false
    var exited = false
    /// Why calls still on the process fail when it exits, when it was ended on purpose.
    var failure: CallFailure?
    var stop: StopSequence?
    var initTimer: Cancellable?
    var idleTimer: Cancellable?
    var memoryTimer: Cancellable?
    var stopTimer: Cancellable?

    init(supervisor: PluginSupervisor, plugin: RegisteredPlugin) {
        self.supervisor = supervisor
        self.registered = plugin
    }

    @discardableResult
    func request(_ method: String, _ params: JSONValue, purpose: Purpose) -> RPCID {
        let id = pending.register(method: method)
        purposes[id] = purpose
        send(.request(id: id, method: method, params: params))
        return id
    }

    /// A full write queue means the plugin stopped reading: it is ended.
    func send(_ message: RPCMessage) {
        guard let running, !exited else { return }
        if !running.enqueueWrite(message.encodedLine()), state != .stopping {
            if failure == nil { failure = .protocolViolation("the plugin stopped reading its input") }
            requestedExit = true
            state = .stopping
            running.send(.kill)
        }
    }

    func processWroteStdout(_ data: Data) { supervisor?.stdout(data, from: self) }
    func processWroteStderr(_ data: Data) { supervisor?.stderr(data, from: self) }
    func processClosedStdout() { supervisor?.stdoutClosed(self) }
    func processExited(_ status: ExitStatus) { supervisor?.exited(self, status) }
}

/// The last 20 lines of standard error, for "the plugin exited" messages.
struct StderrTail {
    private var lines: [String] = []
    private var partial = Data()

    /// The complete lines in `data`.
    mutating func append(_ data: Data) -> [String] {
        partial.append(data)
        var complete: [String] = []
        while let newline = partial.firstIndex(of: 0x0A) {
            complete.append(String(decoding: partial[partial.startIndex..<newline], as: UTF8.self))
            partial = Data(partial[partial.index(after: newline)...])
        }
        lines = Array((lines + complete).suffix(20))
        return complete
    }

    /// The tail, including an unfinished last line.
    mutating func finish() -> String {
        if !partial.isEmpty {
            lines = Array((lines + [String(decoding: partial, as: UTF8.self)]).suffix(20))
            partial = Data()
        }
        return lines.joined(separator: "\n")
    }
}
