import AppKit
import PluginModel
import PluginProtocol
import PluginSupervisor
import PluginStore
import Conditions
import AppAdapters

/// Where the plugin system keeps things (docs/plugin-system.html, section 13).
/// Plugins and the install record are shared by the Release and Debug builds,
/// like the history; logs belong to each build.
enum PluginPaths {
    static var pluginsDirectory: URL { Brand.sharedSupportDirectory.appendingPathComponent("plugins", isDirectory: true) }
    static var dataDirectory: URL { Brand.sharedSupportDirectory.appendingPathComponent("plugin-data", isDirectory: true) }
    static var logsDirectory: URL { Brand.logDirectory.appendingPathComponent("plugins", isDirectory: true) }
    /// The pids of plugin processes this build started, for the next launch's cleanup.
    static var processRecord: URL { Brand.supportDirectory.appendingPathComponent("plugin-processes.json") }
    static var helpers: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers", isDirectory: true) }
    static var pluginHost: String { helpers.appendingPathComponent("QDuoPluginHost").path }
    static var conditionHost: String { helpers.appendingPathComponent("QDuoConditionHost").path }
    static func log(_ id: PluginID) -> URL { logsDirectory.appendingPathComponent("\(id.rawValue).log") }
    static func data(_ id: PluginID) -> URL { dataDirectory.appendingPathComponent(id.rawValue, isDirectory: true) }
    /// Secrets: one keychain service per plugin, the preference id as the account.
    static func secretService(_ id: PluginID) -> String { "\(Brand.baseID).plugin.\(id.rawValue)" }
}

/// What the settings page and the action editor show about one plugin.
struct PluginInfo: Identifiable, Equatable {
    enum State: Equatable {
        case ready
        case switchedOff
        /// The manifest asks for more than the user approved (development mode),
        /// or the record was changed behind QDuo's back.
        case needsConfirmation(String)
        case filesChanged(String)
        case toolMissing(String)
        case failed(String)
        case crashedRepeatedly
        /// Written by a newer QDuo, in a form this one does not know.
        case needsNewerQDuo
    }
    var id: PluginID
    var manifest: PluginManifest?
    var installed: InstalledPlugin
    var state: State
    var name: String {
        manifest?.name.resolved(preferredLanguages: Locale.preferredLanguages) ?? installed.id.rawValue
    }
}

/// The app's side of the plugin system: loads what is installed, runs every
/// plugin process and call through one `PluginSupervisor`, and gives plugins
/// what QDuo offers (the panel, effects, AI, storage, secrets, logs).
///
/// Threading: the supervisor, the condition client and everything they call
/// live on `queue`. The main thread only posts work there and receives results
/// back (docs section 11): it never waits for the queue, a file, the keychain
/// or a process.
final class PluginRuntime {
    static let shared = PluginRuntime()

    let queue = DispatchQueue(label: "qduo.plugins")
    private let ioQueue = DispatchQueue(label: "qduo.plugins.io")
    private let fs = LocalFileSystem()
    private let log = FileLog("Plugins")

    private var supervisor: PluginSupervisor!
    private(set) var conditions: ConditionHostClient!
    private var records: InstallRecordStore!
    private var services: AppPluginServices!
    private var launcher: RecordingLauncher!
    private var loginPath = ProcessPluginEnvironment.fallbackPath
    private var started = false
    /// Queue-owned copy of what was loaded, by id.
    private var loaded: [PluginID: PluginInfo] = [:]

    /// The main thread's view, for the settings page and the action editor.
    let model = PluginsModel()

    /// Starts everything in the background: the orphan cleanup, the condition
    /// host, the login PATH, the installed plugins. Called once at launch.
    func start(llm: LLMService) {
        queue.async { [self] in
            guard !started else { return }
            started = true
            let clock = DispatchSupervisorClock(queue: queue)
            launcher = RecordingLauncher(inner: PosixSpawnLauncher(queue: queue), record: PluginPaths.processRecord)
            launcher.sweepStrays()
            services = AppPluginServices(runtime: self, llm: llm)
            supervisor = PluginSupervisor(launcher: launcher, clock: clock, scheduler: clock, memory: RusageMemoryProbe(),
                                          services: services, delegate: services,
                                          configuration: SupervisorConfiguration(qduoVersion: Brand.version,
                                                                                 locale: Locale.preferredLanguages.first ?? "en",
                                                                                 ownURLSchemes: ["qduo", "qduo-debug", Brand.urlScheme]))
            conditions = ConditionHostClient(launcher: launcher, clock: clock, scheduler: clock, memory: RusageMemoryProbe(),
                                             launch: LaunchSpec(executable: PluginPaths.conditionHost, arguments: [], environment: [:],
                                                                workingDirectory: "/"),
                                             log: { [log] in log.warn("conditions: \($0)") })
            if FileManager.default.isExecutableFile(atPath: PluginPaths.conditionHost) { conditions.start() }
            records = InstallRecordStore(fileSystem: fs, keys: KeychainRecordKeyStore(service: "\(Brand.baseID).plugins",
                                                                                       accessGroup: KeychainAccessGroup.resolved),
                                         directory: PluginPaths.pluginsDirectory.path, now: Date.init)
            try? fs.createDirectory(PluginPaths.pluginsDirectory.path)
            _ = try? records.repairSequenceIfNeeded()
            LoginShellRunner.path(shell: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh") { [self] path in
                queue.async { [self] in
                    if let path { loginPath = path }
                    reload()
                }
            }
        }
    }

    // MARK: Loading

    /// Reads the record and (re)registers every plugin with the supervisor.
    /// Preferences and the on/off switches come from the config, read on main.
    func reload() {
        DispatchQueue.main.async { [self] in
            let settings = PluginSettings.current()
            queue.async { [self] in load(settings) }
        }
    }

    private func load(_ settings: PluginSettings) {
        guard started else { return }
        var infos: [PluginID: PluginInfo] = [:]
        switch records.load() {
        case .empty:
            break
        case .keyUnavailable(let why):
            log.error("plugins: the install record's key is unavailable: \(why)")
        case .tampered(let reason):
            log.error("plugins: the install record was changed outside QDuo (\(reason)); no plugin is loaded")
        case .loaded(let record):
            for entry in record.plugins.values {
                infos[entry.id] = loadOne(entry, settings: settings)
            }
        }
        for id in loaded.keys where infos[id] == nil { supervisor.unregister(id) }
        loaded = infos
        let snapshot = infos.values.sorted { $0.id < $1.id }
        DispatchQueue.main.async { [self] in model.plugins = snapshot }
    }

    private func loadOne(_ entry: InstalledPlugin, settings: PluginSettings) -> PluginInfo {
        var info = PluginInfo(id: entry.id, manifest: nil, installed: entry, state: .ready)
        guard entry.mode != nil else {
            info.state = .needsNewerQDuo
            return info
        }
        var files: [String: Data]
        switch LaunchVerifier().verify(entry, fileSystem: fs) {
        case .failure(let failure):
            info.state = .filesChanged("\(failure)")
            supervisor.unregister(entry.id)
            return info
        case .success(let verified):
            files = verified
        }
        if entry.mode == .development {
            // Not pinned: read what is there now; LaunchGate still compares the
            // manifest with what was approved.
            let names = [PluginManifest.fileName] + ((try? manifestFiles(entry)) ?? [])
            for name in names {
                files[name] = try? fs.contents(of: (entry.location as NSString).appendingPathComponent(name))
            }
        }
        let reader = ManifestReader(qduoVersion: SemanticVersion(Brand.version) ?? SemanticVersion("0.0.0")!,
                                    ownURLSchemes: ["qduo", "qduo-debug", Brand.urlScheme])
        guard let manifestData = files[PluginManifest.fileName] ?? (try? fs.contents(of: (entry.location as NSString).appendingPathComponent(PluginManifest.fileName))),
              let manifest = reader.read(manifestData).manifest else {
            info.state = .failed("the manifest cannot be read")
            return info
        }
        info.manifest = manifest
        guard settings.enabled(entry.id) else {
            info.state = .switchedOff
            supervisor.unregister(entry.id)
            return info
        }
        if case .js(let main) = manifest.runtime, files[ManifestPath.normalized(main)] == nil {
            files[ManifestPath.normalized(main)] = try? fs.contents(of: (entry.location as NSString).appendingPathComponent(main))
        }
        try? fs.createDirectory(PluginPaths.data(entry.id).path)
        let inputs = LaunchPlanner.Inputs(installed: entry, manifest: manifest, files: files,
                                          preferences: settings.preferences(entry.id).mapValues(\.plugin),
                                          hostExecutable: PluginPaths.pluginHost, dataDirectory: PluginPaths.data(entry.id).path,
                                          baseEnvironment: ProcessInfo.processInfo.environment, loginPath: loginPath)
        switch LaunchPlanner.plan(inputs, isExecutable: FileManager.default.isExecutableFile(atPath:)) {
        case .failure(.needsConfirmation(let reasons)):
            info.state = .needsConfirmation(reasons.map { "\($0)" }.joined(separator: ", "))
        case .failure(.toolMissing(let tool)):
            info.state = .toolMissing(tool)
        case .failure(.sourceUnavailable(let file)):
            info.state = .failed("\(file) cannot be read")
        case .success(let registered):
            if supervisor.isDisabled(entry.id) { info.state = .crashedRepeatedly }
            supervisor.register(registered)
            services.register(manifest: manifest)
            if let path = manifest.conditionsFile,
               let source = try? fs.contents(of: (entry.location as NSString).appendingPathComponent(path)) {
                conditions.load(entry.id, source: String(decoding: source, as: UTF8.self)) { [log] result in
                    if case .failure(let e) = result { log.warn("conditions of \(entry.id) did not load: \(e.message)") }
                }
            }
        }
        return info
    }

    /// The files a development plugin's manifest points at (read fresh each load).
    private func manifestFiles(_ entry: InstalledPlugin) throws -> [String] {
        let data = try fs.contents(of: (entry.location as NSString).appendingPathComponent(PluginManifest.fileName))
        return ManifestReader(qduoVersion: SemanticVersion("9999.0.0")!, ownURLSchemes: []).read(data).manifest?.referencedFiles ?? []
    }

    // MARK: Calls (from main)

    /// One call in flight, as the main thread knows it. Its fields belong to `queue`.
    final class Call {
        fileprivate var id: CallID?
        fileprivate var cancelled = false
        let plugin: PluginID
        init(plugin: PluginID) { self.plugin = plugin }
    }

    /// Starts an action. `ui` receives the panel's updates; `completion` runs
    /// on main, once.
    @discardableResult
    func runAction(_ plugin: PluginID, action: String, context: PluginContext, data: PluginModel.JSONValue?,
                   ui: PluginCallUI, completion: @escaping (CallOutcome) -> Void) -> Call {
        let call = Call(plugin: plugin)
        queue.async { [self] in
            guard started, let supervisor else {
                return DispatchQueue.main.async { completion(.failed(.pluginNotRegistered)) }
            }
            let id = supervisor.runAction(plugin, action: action, context: context, data: data) { outcome in
                DispatchQueue.main.async { completion(outcome) }
            }
            call.id = id
            services.attach(ui, to: id)
            if call.cancelled { supervisor.cancel(id) }
        }
        return call
    }

    /// Starts a translator call; `completion` on main.
    func translate(_ plugin: PluginID, translator: String, text: String, from: String?, to: String,
                   completion: @escaping (CallOutcome) -> Void) {
        queue.async { [self] in
            guard started, let supervisor else { return DispatchQueue.main.async { completion(.failed(.pluginNotRegistered)) } }
            supervisor.translate(plugin, translator: translator, text: text, from: from, to: to) { outcome in
                DispatchQueue.main.async { completion(outcome) }
            }
        }
    }

    func cancel(_ call: Call) {
        queue.async { [self] in
            call.cancelled = true
            if let id = call.id { supervisor?.cancel(id) }
        }
    }

    func panelDidRender(_ call: Call, duration: TimeInterval) {
        queue.async { [self] in
            if let id = call.id { supervisor?.panelDidRender(id, duration: duration) }
        }
    }

    /// The panel's per-call handlers, kept until the call ends.
    func detach(_ call: Call) {
        queue.async { [self] in
            if let id = call.id { services.detach(id) }
        }
    }

    /// QDuo is quitting: every process gets the stop sequence.
    func stopAll() {
        queue.async { [self] in
            supervisor?.stopAll {}
            conditions?.stop {}
        }
    }
}

/// The plugins part of the config: `plugins.<id>.enabled` and
/// `plugins.<id>.preferences` (the id contains dots, so the keys are read by
/// hand, not by path). Read on main, handed to the queue as a value.
struct PluginSettings {
    var entries: [String: JSONValue]

    static func current() -> PluginSettings {
        PluginSettings(entries: ConfigStore.shared.value("plugins")?.objectValue ?? [:])
    }

    func enabled(_ id: PluginID) -> Bool {
        if case .bool(let on)? = entries[id.rawValue]?.objectValue?["enabled"] { return on }
        return true
    }

    func preferences(_ id: PluginID) -> [String: JSONValue] {
        entries[id.rawValue]?.objectValue?["preferences"]?.objectValue ?? [:]
    }
}

/// The main thread's list of plugins.
/// Main thread only, by convention (like `PopBarSession`).
final class PluginsModel: ObservableObject {
    @Published var plugins: [PluginInfo] = []
}

/// The per-call surface a plugin call writes to: the result panel of the
/// window that started it. Called on main.
protocol PluginCallUI: AnyObject {
    func pluginPanel(_ snapshot: PanelSnapshot)
    func pluginProgress(message: String?, fraction: Double?)
    func pluginButton(title: String, action: String, data: PluginModel.JSONValue?)
    func pluginNotify(title: String, body: String?)
    func pluginChoose(title: String?, items: [ChooseItem], multiple: Bool,
                      reply: @escaping (Result<[PluginModel.JSONValue], RPCError>) -> Void)
    func pluginInput(title: String?, placeholder: String?, multiline: Bool,
                     reply: @escaping (Result<String, RPCError>) -> Void)
    func pluginPerform(_ effect: Effect, reply: @escaping (Result<Void, RPCError>) -> Void)
}

/// Remembers every plugin process QDuo starts, so the next launch can end the
/// ones left behind by a crash or a force-quit (docs section 7).
final class RecordingLauncher: ProcessLauncher {
    private let inner: ProcessLauncher
    private let file: URL
    private var sweep: OrphanSweep

    init(inner: ProcessLauncher, record file: URL) {
        self.inner = inner
        self.file = file
        let data = (try? Data(contentsOf: file)).flatMap { try? PluginModel.JSONValue.parse($0) }
        sweep = data.map(OrphanSweep.parse) ?? OrphanSweep()
    }

    /// Ends the process groups recorded by an earlier run that are still alive
    /// with the recorded start time (a reused pid is someone else's).
    func sweepStrays() {
        for pid in sweep.strays(actualStartTime: PosixSpawnLauncher.startTime(of:)) { kill(-pid, SIGKILL) }
        sweep = OrphanSweep()
        save()
    }

    func launch(_ spec: LaunchSpec, events: ProcessEvents) throws -> RunningProcess {
        let watcher = ExitWatcher(target: events)
        let process = try inner.launch(spec, events: watcher)
        if let start = PosixSpawnLauncher.startTime(of: process.pid) {
            sweep.add(.init(pid: process.pid, startTime: start))
            save()
        }
        watcher.onExit = { [weak self, pid = process.pid] in
            self?.sweep.remove(pid: pid)
            self?.save()
        }
        return WatchedProcess(process: process, watcher: watcher)
    }

    private func save() {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? sweep.json.serialized().write(to: file, options: .atomic)
    }

    private final class ExitWatcher: ProcessEvents {
        weak var target: ProcessEvents?
        var onExit: (() -> Void)?
        init(target: ProcessEvents) { self.target = target }
        func processWroteStdout(_ data: Data) { target?.processWroteStdout(data) }
        func processWroteStderr(_ data: Data) { target?.processWroteStderr(data) }
        func processClosedStdout() { target?.processClosedStdout() }
        func processExited(_ status: ExitStatus) {
            onExit?()
            target?.processExited(status)
        }
    }

    /// Keeps the watcher alive as long as the process is.
    private final class WatchedProcess: RunningProcess {
        let process: RunningProcess
        let watcher: ExitWatcher
        init(process: RunningProcess, watcher: ExitWatcher) { self.process = process; self.watcher = watcher }
        var pid: Int32 { process.pid }
        func enqueueWrite(_ data: Data) -> Bool { process.enqueueWrite(data) }
        var queuedWriteBytes: Int { process.queuedWriteBytes }
        func closeStdin() { process.closeStdin() }
        func send(_ signal: ProcessSignal) { process.send(signal) }
    }
}
