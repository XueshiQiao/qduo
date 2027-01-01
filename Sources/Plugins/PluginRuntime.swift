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
    /// Where installed plugins and their data live; the self-test's own folder
    /// in its isolated mode (`Brand.selfTestRoot`).
    private static var root: URL { Brand.selfTestRoot ?? Brand.sharedSupportDirectory }
    static var pluginsDirectory: URL { root.appendingPathComponent("plugins", isDirectory: true) }
    static var dataDirectory: URL { root.appendingPathComponent("plugin-data", isDirectory: true) }
    /// The keychain names: the install record's key, and each plugin's secrets.
    private static var keychainSuffix: String { Brand.selfTestRoot == nil ? "" : ".selftest" }
    static var recordKeyService: String { "\(Brand.baseID).plugins" + keychainSuffix }
    static var logsDirectory: URL { Brand.logDirectory.appendingPathComponent("plugins", isDirectory: true) }
    /// The pids of plugin processes this build started, for the next launch's cleanup.
    static var processRecord: URL {
        (Brand.selfTestRoot ?? Brand.supportDirectory).appendingPathComponent("plugin-processes.json")
    }
    static var helpers: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers", isDirectory: true) }
    /// The plugins QDuo ships (plugins/builtin in the repository).
    static var builtinDirectory: URL? { Bundle.main.resourceURL?.appendingPathComponent("builtin", isDirectory: true) }
    /// Which built-in plugins QDuo installed, and at what version: one the
    /// user uninstalled stays uninstalled.
    static var builtinRecord: URL { pluginsDirectory.appendingPathComponent(".builtin.json") }

    /// The copies that run, outside QDuo.app (`HostCopies`, which makes them).
    static var pluginHost: String { HostCopies.directory.appendingPathComponent("QDuoPluginHost").path }
    static var conditionHost: String { HostCopies.directory.appendingPathComponent("QDuoConditionHost").path }
    static func log(_ id: PluginID) -> URL { logsDirectory.appendingPathComponent("\(id.rawValue).log") }
    static func data(_ id: PluginID) -> URL { dataDirectory.appendingPathComponent(id.rawValue, isDirectory: true) }
    /// Secrets: one keychain service per plugin, the preference id as the account.
    static func secretService(_ id: PluginID) -> String { "\(Brand.baseID).plugin.\(id.rawValue)" + keychainSuffix }
}

/// The language plugin texts are shown in: QDuo's own interface language (the
/// language setting, else the one the app is showing), then the system's list.
/// Not the system's list alone: on an English Mac with QDuo set to Chinese,
/// a plugin's Chinese names must win, like every other label in QDuo.
enum PluginLanguage {
    static var preferred: [String] { [code] + Locale.preferredLanguages }
    /// Sent to plugins as `locale` (`input.locale`, `initialize`).
    static var code: String { LocalizationOverride.locale.identifier }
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

        /// For `cli plugin list` (English, like the rest of the command line).
        var text: String {
            switch self {
            case .ready: return "ready"
            case .switchedOff: return "switched off"
            case .needsConfirmation(let why): return "needs confirmation (\(why))"
            case .filesChanged(let why): return "files changed (\(why))"
            case .toolMissing(let tool): return "tool missing: \(tool)"
            case .failed(let why): return "failed: \(why)"
            case .crashedRepeatedly: return "switched off after crashing repeatedly"
            case .needsNewerQDuo: return "needs a newer QDuo"
            }
        }
    }
    var id: PluginID
    var manifest: PluginManifest?
    var installed: InstalledPlugin
    var state: State
    /// Shipped with QDuo and installed by it.
    var builtIn = false
    var name: String {
        manifest?.name.resolved(preferredLanguages: PluginLanguage.preferred) ?? installed.id.rawValue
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
    let fs = LocalFileSystem()
    let log = FileLog("Plugins")

    // Everything below belongs to `queue` (PluginManagement.swift uses it too).
    var supervisor: PluginSupervisor!
    private(set) var conditions: ConditionHostClient!
    var records: InstallRecordStore!
    var services: AppPluginServices!
    private var launcher: RecordingLauncher!
    var loginPath = ProcessPluginEnvironment.fallbackPath
    var started = false
    /// What was loaded, by id.
    var loaded: [PluginID: PluginInfo] = [:]
    /// What the supervisor was given, by id: a reload registers a plugin again
    /// only when this changed, so saving the config does not restart every
    /// plugin process or clear a crash count. Preferences alone are sent with
    /// `preferences.changed`.
    var registered: [PluginID: RegisteredPlugin] = [:]
    /// Development-mode plugins whose files are watched.
    var watchers: [PluginID: DevelopmentWatcher] = [:]
    /// One install, development or uninstall window at a time.
    var approvalOpen = false

    /// The main thread's view, for the settings page and the action editor.
    let model = PluginsModel()
    /// The ring's actions, for "also remove the actions that use it". Main only.
    weak var actions: ActionStore?

    static var manifestReader: ManifestReader {
        ManifestReader(qduoVersion: SemanticVersion(Brand.version) ?? SemanticVersion("0.0.0")!,
                       ownURLSchemes: ["qduo", "qduo-debug", Brand.urlScheme])
    }

    /// Starts everything in the background: the orphan cleanup, the condition
    /// host, the login PATH, the installed plugins. Called once at launch.
    func start(llm: LLMService, actions: ActionStore) {
        self.actions = actions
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
                                                                                 locale: PluginLanguage.code,
                                                                                 ownURLSchemes: ["qduo", "qduo-debug", Brand.urlScheme]))
            conditions = ConditionHostClient(launcher: launcher, clock: clock, scheduler: clock, memory: RusageMemoryProbe(),
                                             launch: LaunchSpec(executable: PluginPaths.conditionHost, arguments: [], environment: [:],
                                                                workingDirectory: "/"),
                                             log: { [log] in log.warn("conditions: \($0)") })
            for host in ["QDuoPluginHost", "QDuoConditionHost"] {
                if case .failure(let problem) = HostCopies.prepare(host) { log.error("plugins: \(problem)") }
            }
            if FileManager.default.isExecutableFile(atPath: PluginPaths.conditionHost) { conditions.start() }
            records = InstallRecordStore(fileSystem: fs, keys: KeychainRecordKeyStore(service: PluginPaths.recordKeyService,
                                                                                       accessGroup: KeychainAccessGroup.resolved),
                                         directory: PluginPaths.pluginsDirectory.path, now: Date.init)
            try? fs.createDirectory(PluginPaths.pluginsDirectory.path)
            _ = try? records.repairSequenceIfNeeded()
            LoginShellRunner.path(shell: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh") { [self] path in
                queue.async { [self] in
                    if let path { loginPath = path }
                    installBuiltins()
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
        for id in loaded.keys where infos[id] == nil { drop(id) }
        let builtIns = Set(readBuiltinRecord().keys)
        for id in infos.keys where builtIns.contains(id.rawValue) && infos[id]?.installed.mode == .installed {
            infos[id]?.builtIn = true
        }
        loaded = infos
        updateWatchers()
        let snapshot = infos.values.sorted { $0.id < $1.id }
        DispatchQueue.main.async { [self] in
            model.plugins = snapshot
            placeOnRing()
        }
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
            drop(entry.id)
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
        let reader = Self.manifestReader
        guard let manifestData = files[PluginManifest.fileName] ?? (try? fs.contents(of: (entry.location as NSString).appendingPathComponent(PluginManifest.fileName))),
              let manifest = reader.read(manifestData).manifest else {
            info.state = .failed("the manifest cannot be read")
            drop(entry.id)
            return info
        }
        info.manifest = manifest
        guard settings.enabled(entry.id) else {
            info.state = .switchedOff
            drop(entry.id)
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
            drop(entry.id)
        case .failure(.toolMissing(let tool)):
            info.state = .toolMissing(tool)
            drop(entry.id)
        case .failure(.sourceUnavailable(let file)):
            info.state = .failed("\(file) cannot be read")
            drop(entry.id)
        case .success(let plan):
            var samePlanOtherPreferences = registered[entry.id]
            samePlanOtherPreferences?.preferences = plan.preferences
            if registered[entry.id] == plan {
                // Nothing changed: the process and its crash count stay.
            } else if samePlanOtherPreferences == plan {
                supervisor.updatePreferences(entry.id, plan.preferences)
            } else {
                supervisor.register(plan)
                loadConditions(entry, manifest: manifest)
            }
            registered[entry.id] = plan
            services.register(manifest: manifest)
            if supervisor.isDisabled(entry.id) { info.state = .crashedRepeatedly }
        }
        return info
    }

    private func loadConditions(_ entry: InstalledPlugin, manifest: PluginManifest) {
        conditions.unload(entry.id)
        guard let path = manifest.conditionsFile,
              let source = try? fs.contents(of: (entry.location as NSString).appendingPathComponent(path)) else { return }
        conditions.load(entry.id, source: String(decoding: source, as: UTF8.self)) { [log] result in
            if case .failure(let e) = result { log.warn("conditions of \(entry.id) did not load: \(e.message)") }
        }
    }

    /// Takes a plugin out of the supervisor: running calls fail with "removed",
    /// its process is stopped.
    func drop(_ id: PluginID) {
        guard registered.removeValue(forKey: id) != nil else { return }
        supervisor.unregister(id)
        conditions.unload(id)
    }

    /// Development plugins: watch the files the manifest points at (docs
    /// section 13). A change, after 300 ms of quiet, reloads; a JS plugin's new
    /// code means a new plan, so the next call runs on a new process.
    private func updateWatchers() {
        var wanted: [PluginID: [String]] = [:]
        for info in loaded.values where info.installed.mode == .development {
            let names = info.manifest.map(DevelopmentWatch.files(for:)) ?? [PluginManifest.fileName]
            wanted[info.id] = names.map { (info.installed.location as NSString).appendingPathComponent($0) }
        }
        for (id, watcher) in watchers where wanted[id] != watcher.paths {
            watcher.stop()
            watchers[id] = nil
        }
        for (id, paths) in wanted where watchers[id] == nil {
            watchers[id] = DevelopmentWatcher(paths: paths, queue: queue) { [weak self] in
                self?.log.info("plugins: \(id) changed on disk; reloading")
                self?.reload()
            }
        }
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

        /// Translator calls: main only. An outcome that arrives first waits here.
        var onFinish: ((CallOutcome) -> Void)? {
            didSet { if let outcome = early, let onFinish { early = nil; onFinish(outcome) } }
        }
        private var early: CallOutcome?
        fileprivate func finish(_ outcome: CallOutcome) {
            if let onFinish { onFinish(outcome) } else { early = outcome }
        }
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

    /// Starts a translator call. Set `onFinish` (main) right away: the outcome
    /// is delivered on main, after this returns, exactly once.
    func translate(_ plugin: PluginID, translator: String, text: String, from: String?, to: String) -> Call {
        let call = Call(plugin: plugin)
        let finish: (CallOutcome) -> Void = { outcome in DispatchQueue.main.async { call.finish(outcome) } }
        queue.async { [self] in
            guard started, let supervisor else { return finish(.failed(.pluginNotRegistered)) }
            let id = supervisor.translate(plugin, translator: translator, text: text, from: from, to: to, completion: finish)
            call.id = id
            if call.cancelled { supervisor.cancel(id) }
        }
        return call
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

    /// The ids of the plugins switched off in the config. Main only.
    static func switchedOff() -> Set<String> {
        Set(current().entries.compactMap { id, entry in entry.objectValue?["enabled"] == .bool(false) ? id : nil })
    }

    /// The plugin's action ids that have been put on the ring once
    /// (`PluginRing.toAdd`): one the user deleted from the ring is not added back.
    func placed(_ id: PluginID) -> Set<String> {
        Set(entries[id.rawValue]?.objectValue?["placed"]?.arrayValue?.compactMap(\.stringValue) ?? [])
    }
}

/// The main thread's list of plugins.
/// Main thread only, by convention (like `PopBarSession`).
final class PluginsModel: ObservableObject {
    @Published var plugins: [PluginInfo] = []

    /// The mark a ring action of kind `plugin` gets (`ActionIconView.Badge`).
    func badge(for action: PopBarActionConfig) -> ActionIconView.Badge? {
        guard let plugin = plugins.first(where: { $0.id.rawValue == action.plugin }), plugin.state == .ready,
              plugin.manifest?.actions.contains(where: { $0.id == action.pluginAction }) == true else { return .warning }
        return plugin.installed.mode == .development ? .development : nil
    }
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
    func pluginInput(title: String?, placeholder: String?, multiline: Bool, menus: [InputMenu],
                     reply: @escaping (Result<InputAnswer, RPCError>) -> Void)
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

/// Watches a few files for changes (development mode). A file saved by
/// replacing it (most editors) ends the watch on the old file, so every change
/// re-arms the watch on the path. Lives on the runtime's queue.
final class DevelopmentWatcher {
    let paths: [String]
    private let queue: DispatchQueue
    private let onChange: () -> Void
    private var sources: [DispatchSourceFileSystemObject] = []
    private var pending: DispatchWorkItem?

    init(paths: [String], queue: DispatchQueue, onChange: @escaping () -> Void) {
        self.paths = paths
        self.queue = queue
        self.onChange = onChange
        arm()
    }

    private func arm() {
        sources.forEach { $0.cancel() }
        sources = paths.compactMap { path in
            let fd = open(path, O_EVTONLY)
            guard fd >= 0 else { return nil }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                                                                   eventMask: [.write, .extend, .delete, .rename, .attrib],
                                                                   queue: queue)
            source.setEventHandler { [weak self] in self?.changed() }
            source.setCancelHandler { close(fd) }
            source.resume()
            return source
        }
    }

    private func changed() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.arm()
            self.onChange()
        }
        pending = work
        queue.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    func stop() {
        pending?.cancel()
        sources.forEach { $0.cancel() }
        sources = []
    }
}
