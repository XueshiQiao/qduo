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
    private var options: RunOptions
    private let secrets: [String: String]
    private let liveAI: LiveAIProvider?
    private let sink: (TranscriptEvent) -> Void
    private var aiCount = 0
    private lazy var memoryStorage = RunStorage()

    public init(options: RunOptions, secrets: [String: String], liveAI: LiveAIProvider?,
                record: @escaping (TranscriptEvent) -> Void) {
        self.options = options
        self.secrets = secrets
        self.liveAI = liveAI
        self.sink = record
        var r = SecretRedactor()
        for value in secrets.values { r.register(value) }
        redactor = r
    }

    /// The values to hide from the transcript (the real secrets handed out).
    public private(set) var redactor: SecretRedactor

    /// Every event, with real secrets replaced.
    func record(_ event: TranscriptEvent) { sink(redactor.redact(event)) }

    public func showPanel(_ call: CallID, _ snapshot: PanelSnapshot) {
        record(.received(method: "panel", params: ["markdown": .string(snapshot.markdown), "truncated": .bool(snapshot.truncated)]))
    }

    public func showProgress(_ call: CallID, message: String?, fraction: Double?) {
        record(.received(method: "ui.progress", params: ["message": message.map(JSONValue.string) ?? .null,
                                                          "fraction": fraction.map(JSONValue.number) ?? .null]))
    }

    public func addButton(_ call: CallID, title: String, action: String, data: JSONValue?) {
        record(.received(method: "ui.addButton", params: ["title": .string(title), "action": .string(action), "data": data ?? .null]))
    }

    public func notify(_ call: CallID, title: String, body: String?) {
        record(.received(method: "ui.notify", params: ["title": .string(title), "body": body.map(JSONValue.string) ?? .null]))
    }

    /// The next `--choose` index; with none left, `.userCancelled`. An index out
    /// of range is `.invalidParams` naming the range.
    public func choose(_ call: CallID, title: String?, items: [ChooseItem], multiple: Bool,
                       reply: @escaping (Result<[JSONValue], RPCError>) -> Void) {
        guard !options.chooseAnswers.isEmpty else {
            record(.note("ui.choose: no --choose answer left, so the user closed the list"))
            return reply(.failure(RPCError(.userCancelled, "no --choose answer left")))
        }
        let index = options.chooseAnswers.removeFirst()
        guard index < items.count else {
            return reply(.failure(.invalidParams("--choose \(index) is out of range 0…\(items.count - 1)")))
        }
        record(.answered(method: "ui.choose", with: items[index].value))
        reply(.success([items[index].value]))
    }

    /// The next `--input`; with none left, `.userCancelled`. Its menus stand as
    /// `--pick <menu>=<index>` says, else as the plugin set them.
    public func input(_ call: CallID, title: String?, placeholder: String?, multiline: Bool, menus: [InputMenu],
                      reply: @escaping (Result<InputAnswer, RPCError>) -> Void) {
        guard !options.inputAnswers.isEmpty else {
            record(.note("ui.input: no --input answer left, so the user closed the field"))
            return reply(.failure(RPCError(.userCancelled, "no --input answer left")))
        }
        for (id, index) in options.menuPicks {
            guard let menu = menus.first(where: { $0.id == id }) else { return reply(.failure(.invalidParams("--pick \(id): there is no such menu"))) }
            guard menu.items.indices.contains(index) else {
                return reply(.failure(.invalidParams("--pick \(id)=\(index) is out of range 0…\(menu.items.count - 1)")))
            }
        }
        let answer = InputAnswer(text: options.inputAnswers.removeFirst(), picked: menus.map { options.menuPicks[$0.id] ?? $0.selected })
        record(.answered(method: "ui.input", with: answer.json(for: menus)))
        reply(.success(answer))
    }

    /// Effects are recorded, never performed (nothing is copied, opened or spoken).
    public func perform(_ effect: Effect, for call: CallID, reply: @escaping (Result<Void, RPCError>) -> Void) {
        let (method, params): (String, JSONValue)
        switch effect {
        case .copy(let text): (method, params) = ("effect.copy", ["text": .string(text)])
        case .openURL(let url, let preview): (method, params) = ("effect.openURL", ["url": .string(url.absoluteString), "preview": .bool(preview)])
        case .quickLook(let path): (method, params) = ("effect.quickLook", ["path": .string(path)])
        case .revealInFinder(let path): (method, params) = ("effect.revealInFinder", ["path": .string(path)])
        case .speak(let text): (method, params) = ("effect.speak", ["text": .string(text)])
        }
        record(.received(method: method, params: params))
        reply(.success(()))
    }

    /// `--ai-reply` texts in order (the last repeats), streamed word by word; or
    /// the live provider with `--ai-live`; with neither, a fixed text that says to
    /// pass `--ai-reply`.
    public func runAI(_ request: AIRequest, stream: Bool, for call: CallID,
                      onCumulative: @escaping (String) -> Void,
                      reply: @escaping (Result<AIAnswer, RPCError>) -> Void) -> Cancellable {
        let method = stream ? "ai.stream" : "ai.complete"
        if let liveAI {
            return liveAI.run(request, stream: stream, onCumulative: onCumulative) { [weak self] result in
                if case .success(let answer) = result { self?.record(.answered(method: method, with: .string(answer.text))) }
                reply(result)
            }
        }
        let text: String
        if options.aiReplies.isEmpty {
            text = "(scripted AI: pass --ai-reply \"…\" to choose what the model answers)"
        } else {
            text = options.aiReplies[min(aiCount, options.aiReplies.count - 1)]
        }
        aiCount += 1
        if stream {
            let words = text.split(separator: " ", omittingEmptySubsequences: false)
            for n in 1...words.count { onCumulative(words.prefix(n).joined(separator: " ")) }
        }
        record(.answered(method: method, with: .string(text)))
        reply(.success(AIAnswer(text: text, model: "cli/scripted")))
        return NothingToCancel()
    }

    /// In-memory storage for the run.
    public func storage(_ plugin: PluginID) -> PluginStorage { memoryStorage }

    /// `--fake-secret` values, or the real secrets when the policy allowed them.
    public func secret(_ plugin: PluginID, id: String, reply: @escaping (Result<String?, RPCError>) -> Void) {
        reply(.success(options.fakeSecrets[id] ?? secrets[id]))
    }
}

final class NothingToCancel: Cancellable {
    func cancel() {}
}

/// `plugin run`'s storage: in memory, gone when the run ends.
final class RunStorage: PluginStorage {
    private var values: [String: JSONValue] = [:]
    func get(_ key: String, reply: @escaping (Result<JSONValue?, RPCError>) -> Void) { reply(.success(values[key])) }
    func set(_ key: String, _ value: JSONValue, reply: @escaping (Result<Void, RPCError>) -> Void) {
        values[key] = value
        reply(.success(()))
    }
    func delete(_ key: String, reply: @escaping (Result<Void, RPCError>) -> Void) {
        values[key] = nil
        reply(.success(()))
    }
    func keys(reply: @escaping (Result<[String], RPCError>) -> Void) { reply(.success(values.keys.sorted())) }
    func storedSizes(reply: @escaping ([String: Int]) -> Void) { reply(values.mapValues { $0.serialized().count }) }
}

extension SecretRedactor {
    func redact(_ event: TranscriptEvent) -> TranscriptEvent {
        switch event {
        case .sent(let m, let p): return .sent(method: m, params: p.map(redact))
        case .received(let m, let p): return .received(method: m, params: p.map(redact))
        case .answered(let m, let v): return .answered(method: m, with: redact(v))
        case .dropped(let m, let r): return .dropped(method: m, reason: redact(r))
        case .log(let l, let m): return .log(level: l, message: redact(m))
        case .stderr(let t): return .stderr(redact(t))
        case .note(let t): return .note(redact(t))
        case .outcome(.finished(let result, let panel)):
            // A secret that happens to equal a word of the result's shape ("text")
            // breaks it; the redacted JSON is then shown as text, never the original.
            let redacted = redact(result.json)
            var cleaned = CallResult.text(String(decoding: redacted.serialized(), as: UTF8.self))
            if case .success(let r) = CallResult.parse(redacted) { cleaned = r }
            return .outcome(.finished(cleaned, panel: panel.map { PanelSnapshot(markdown: redact($0.markdown), truncated: $0.truncated) }))
        case .outcome(.failed(.pluginError(let e))):
            return .outcome(.failed(.pluginError(RPCError(code: e.code, message: redact(e.message), data: e.data.map(redact)))))
        case .outcome, .pending: return event
        }
    }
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
    private let network: NetworkClient
    private let loop: RunLoopDriver

    public init(network: NetworkClient, loop: RunLoopDriver) {
        self.network = network
        self.loop = loop
    }

    public func launch(_ spec: LaunchSpec, events: ProcessEvents) throws -> RunningProcess {
        InProcessHost(network: network, loop: loop, events: events)
    }
}

/// The plugin host runtime behind a `RunningProcess` face.
final class InProcessHost: RunningProcess, HostTransport {
    let pid = getpid()
    private let loop: RunLoopDriver
    private weak var events: ProcessEvents?
    private var runtime: PluginHostRuntime!
    private var framer = LineFramer()
    private var ended = false

    init(network: NetworkClient, loop: RunLoopDriver, events: ProcessEvents) {
        self.loop = loop
        self.events = events
        runtime = PluginHostRuntime(transport: self, network: network, scheduler: loop)
    }

    /// The runtime's output, as the plugin's standard output.
    func send(_ message: RPCMessage) {
        let line = message.encodedLine()
        loop.async { [weak self] in self?.events?.processWroteStdout(line) }
    }

    func enqueueWrite(_ data: Data) -> Bool {
        guard !ended else { return false }
        for piece in framer.append(data) {
            guard case .line(let line) = piece, case .message(let message) = RPCMessage.decode(line) else { continue }
            loop.async { [weak self] in
                guard let self, !self.ended else { return }
                self.runtime.receive(message)
                if self.runtime.isFinished { self.end(.exited(code: 0)) }
            }
        }
        return true
    }

    var queuedWriteBytes: Int { 0 }

    func closeStdin() { loop.async { [weak self] in self?.end(.exited(code: 0)) } }

    /// The plugin code cannot be stopped in-process; the call simply ends.
    func send(_ signal: ProcessSignal) {
        loop.async { [weak self] in self?.end(.signaled(signal: signal == .terminate ? SIGTERM : SIGKILL)) }
    }

    private func end(_ status: ExitStatus) {
        guard !ended else { return }
        ended = true
        events?.processClosedStdout()
        events?.processExited(status)
    }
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
    /// Where `requires` tools are looked for, and how.
    public var toolPath: String
    public var isExecutable: (String) -> Bool

    public init(fileSystemRead: @escaping (String) throws -> Data, resolve: @escaping (String) -> String,
                launcher: ProcessLauncher, loop: RunLoopDriver, watchdog: Watchdog, inProcessLauncher: ProcessLauncher,
                limiter: ExecutionLimiter, memory: MemoryProbe, records: @escaping () -> InstallRecordStore.LoadResult,
                realSecret: @escaping (PluginID, String) -> String?, liveAI: LiveAIProvider?,
                hostExecutable: String, sandboxed: Bool, qduoVersion: String, locale: String, ownURLSchemes: [String],
                toolPath: String = ProcessPluginEnvironment.fallbackPath,
                isExecutable: @escaping (String) -> Bool = FileManager.default.isExecutableFile(atPath:)) {
        self.toolPath = toolPath
        self.isExecutable = isExecutable
        self.fileSystemRead = fileSystemRead; self.resolve = resolve; self.launcher = launcher; self.loop = loop
        self.watchdog = watchdog; self.inProcessLauncher = inProcessLauncher; self.limiter = limiter
        self.memory = memory
        self.records = records; self.realSecret = realSecret; self.liveAI = liveAI
        self.hostExecutable = hostExecutable; self.sandboxed = sandboxed; self.qduoVersion = qduoVersion
        self.locale = locale; self.ownURLSchemes = ownURLSchemes
    }
}

public final class RunHarness {
    private let env: RunEnvironment

    public init(environment: RunEnvironment) { env = environment }

    /// Validates the folder (as `plugin validate`), decides the secret policy
    /// (`configPath` non-nil = a `--config` was given), runs on the loop until the
    /// call ends or `options.timeout` passes, and returns the exit code with the
    /// full (redacted) transcript.
    public func run(_ options: RunOptions, configPath: String?) -> (ExitCode, [TranscriptEvent]) {
        var transcript: [TranscriptEvent] = []
        let folder = env.resolve(options.folder)
        let check = FolderCheck.run(folder: folder, environment: env)
        if check.hostUnavailable { return (.environment, check.issues.map { .note($0.message) }) }
        guard let manifest = check.manifest, !check.issues.hasErrors else {
            return (.validationFailed, check.issues.map { .note($0.message) })
        }
        let decision = SecretAccessPolicy.decide(folder: folder, manifestID: manifest.id, record: env.records(),
                                                 wantsLiveAI: options.aiLive, hasConfigOverride: configPath != nil,
                                                 resolve: env.resolve)
        if case .refused(let why) = decision.liveAI { return (.environment, [.note(why)]) }
        var secrets: [String: String] = [:]
        if decision.realSecrets {
            for preference in manifest.preferences where preference.kind == .secret {
                secrets[preference.id] = env.realSecret(manifest.id, preference.id)
            }
        }
        let services = ScriptedServices(options: options, secrets: secrets,
                                        liveAI: decision.liveAI == .allowed ? env.liveAI : nil) { transcript.append($0) }
        let record: (TranscriptEvent) -> Void = { [watchdog = env.watchdog] event in
            watchdog.pet()
            services.record(event)
        }

        let js = !manifest.runtime.isProcess
        if js && env.sandboxed {
            record(.note("这次没有套用插件自己的沙箱：在 Agent 的沙箱里，JS 插件在命令行进程里运行 (the plugin ran inside this process, not in its own sandbox; the network allowlist and permission checks still apply)"))
        }
        let launcher = TappingLauncher(inner: js && env.sandboxed ? env.inProcessLauncher : env.launcher, record: record)
        let delegate = TranscriptDelegate(record: record)
        let supervisor = PluginSupervisor(launcher: launcher, clock: env.loop, scheduler: env.loop, memory: env.memory,
                                          services: services, delegate: delegate,
                                          configuration: SupervisorConfiguration(qduoVersion: env.qduoVersion, locale: env.locale,
                                                                                 ownURLSchemes: env.ownURLSchemes))
        supervisor.register(RegisteredPlugin(manifest: manifest, grants: decision.useRecordedGrants ?? manifest.permissions,
                                             launch: launchSpec(manifest, folder: folder), source: check.mainSource,
                                             preferences: defaults(manifest), isJSHost: js))
        var outcome: CallOutcome?
        let finished: (CallOutcome) -> Void = { outcome = $0 }
        env.watchdog.arm(timeout: options.timeout + 10)
        defer { env.watchdog.disarm() }
        let call: CallID
        switch options.mode {
        case .when(let action):
            return (WhenReport.run(action: action, manifest: manifest, folder: folder, options: options,
                                   environment: env, record: record), transcript)
        case .translate(let translator, let from, let to):
            call = supervisor.translate(manifest.id, translator: translator, text: options.text, from: from, to: to, completion: finished)
        case .action(let action):
            call = supervisor.runAction(manifest.id, action: action, context: context(options), data: options.data, completion: finished)
        }
        if !env.loop.run(until: { outcome != nil }, timeout: options.timeout) {
            record(.note("no answer within \(Int(options.timeout)) s; the call was cancelled"))
            supervisor.cancel(call)
        }
        var stopped = false
        supervisor.stopAll { stopped = true }
        _ = env.loop.run(until: { stopped }, timeout: 10)
        record(.outcome(outcome!))
        return (RunExit.code(for: outcome!), transcript)
    }

    /// The default context (trigger `cli`) with `--context` merged over it.
    private func context(_ options: RunOptions) -> PluginContext {
        var c = PluginContext(text: options.text, trigger: .cli, locale: env.locale)
        let o = options.context?.objectValue ?? [:]
        if let html = o["html"]?.stringValue { c.html = html }
        if let rtf = o["rtf"]?.stringValue { c.rtf = rtf }
        if let links = o["links"]?.objectValue {
            c.links = .init(inText: links["inText"]?.arrayValue?.compactMap(\.stringValue) ?? [], associated: links["associated"]?.stringValue)
        }
        if let app = o["app"]?.objectValue {
            c.app = .init(bundleID: app["bundleID"]?.stringValue ?? "", name: app["name"]?.stringValue ?? "",
                          windowTitle: app["windowTitle"]?.stringValue)
        }
        if let browser = o["browser"]?.objectValue {
            c.browser = .init(url: browser["url"]?.stringValue ?? "", title: browser["title"]?.stringValue)
        }
        if let paths = o["paths"]?.arrayValue { c.paths = paths.compactMap(\.stringValue) }
        if let screenshot = o["screenshot"]?.stringValue { c.screenshot = screenshot }
        if let modifiers = o["modifiers"]?.arrayValue { c.modifiers = modifiers.compactMap(\.stringValue) }
        if let trigger = o["trigger"]?.stringValue.flatMap(PluginContext.Trigger.init) { c.trigger = trigger }
        if let locale = o["locale"]?.stringValue { c.locale = locale }
        return c
    }

    private func defaults(_ manifest: PluginManifest) -> [String: JSONValue] {
        var values: [String: JSONValue] = [:]
        for p in manifest.preferences where p.kind != .secret { values[p.id] = p.defaultValue }
        return values
    }

    private func launchSpec(_ manifest: PluginManifest, folder: String) -> LaunchSpec {
        switch manifest.runtime {
        case .js:
            return LaunchSpec(executable: env.hostExecutable, arguments: [], environment: ["LANG": "en_US.UTF-8"], workingDirectory: "/")
        case .process(let command, _):
            let base = ProcessInfo.processInfo.environment
            let data = (NSTemporaryDirectory() as NSString).appendingPathComponent("qduo-plugin-run/\(manifest.id.rawValue)")
            try? FileManager.default.createDirectory(atPath: data, withIntermediateDirectories: true)
            var path = ProcessPluginEnvironment.fallbackPath
            if let own = base["PATH"] { path = own }
            let environment = ProcessPluginEnvironment.build(base: base, path: path,
                                                             plugin: manifest.id, dataDirectory: data, apiVersion: manifest.apiVersion)
            return LaunchSpec(executable: (folder as NSString).appendingPathComponent(ManifestPath.normalized(command[0])),
                              arguments: Array(command.dropFirst()), environment: environment, workingDirectory: folder)
        }
    }
}

/// Logs and protocol problems into the transcript.
final class TranscriptDelegate: SupervisorDelegate {
    let record: (TranscriptEvent) -> Void
    init(record: @escaping (TranscriptEvent) -> Void) { self.record = record }
    func plugin(_ plugin: PluginID, didLog level: LogLevel, _ message: String) { record(.log(level: level, message: message)) }
    func pluginWasDisabled(_ plugin: PluginID, reason: DisableReason) { record(.note("the plugin was switched off (\(reason))")) }
    func plugin(_ plugin: PluginID, protocolProblem: String) { record(.note("protocol problem: \(protocolProblem)")) }
}

/// Records every message between QDuo and the plugin: `sent` for what QDuo
/// writes, `received` for what the plugin writes (replies are summed up by the
/// outcome). main.js in `initialize` is shown by size only.
final class TappingLauncher: ProcessLauncher {
    let inner: ProcessLauncher
    let record: (TranscriptEvent) -> Void
    init(inner: ProcessLauncher, record: @escaping (TranscriptEvent) -> Void) { self.inner = inner; self.record = record }

    func launch(_ spec: LaunchSpec, events: ProcessEvents) throws -> RunningProcess {
        let tap = Tap(events: events, record: record)
        let process = try inner.launch(spec, events: tap)
        tap.process = process
        return tap
    }

    final class Tap: RunningProcess, ProcessEvents {
        weak var events: ProcessEvents?
        var process: RunningProcess!
        let record: (TranscriptEvent) -> Void
        var incoming = LineFramer()
        var outgoing = LineFramer()
        var stderrTail = Data()

        init(events: ProcessEvents, record: @escaping (TranscriptEvent) -> Void) { self.events = events; self.record = record }

        static func messages(_ framer: inout LineFramer, _ data: Data) -> [RPCMessage] {
            framer.append(data).compactMap {
                guard case .line(let line) = $0, case .message(let m) = RPCMessage.decode(line) else { return nil }
                return m
            }
        }

        var pid: Int32 { process.pid }
        var queuedWriteBytes: Int { process.queuedWriteBytes }
        func closeStdin() { process.closeStdin() }
        func send(_ signal: ProcessSignal) { process.send(signal) }

        func enqueueWrite(_ data: Data) -> Bool {
            for message in Tap.messages(&outgoing, data) {
                switch message {
                case .request(_, let method, let params), .notification(let method, let params):
                    var shown = params
                    if case .object(var o)? = params, case .string(let source)? = o["source"] {
                        o["source"] = .string("<main.js, \(source.utf8.count) bytes>")
                        shown = .object(o)
                    }
                    record(.sent(method: method, params: shown))
                default: break
                }
            }
            return process.enqueueWrite(data)
        }

        func processWroteStdout(_ data: Data) {
            for message in Tap.messages(&incoming, data) {
                if case .request(_, let method, let params) = message { record(.received(method: method, params: params)) }
                if case .notification(let method, let params) = message, method != "log" { record(.received(method: method, params: params)) }
            }
            events?.processWroteStdout(data)
        }

        func processWroteStderr(_ data: Data) {
            stderrTail.append(data)
            while let newline = stderrTail.firstIndex(of: 0x0A) {
                record(.stderr(String(decoding: stderrTail[stderrTail.startIndex..<newline], as: UTF8.self)))
                stderrTail = Data(stderrTail[stderrTail.index(after: newline)...])
            }
            events?.processWroteStderr(data)
        }

        func processClosedStdout() { events?.processClosedStdout() }
        func processExited(_ status: ExitStatus) { events?.processExited(status) }
    }
}
