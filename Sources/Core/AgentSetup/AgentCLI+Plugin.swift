import Foundation
import PluginModel
import PluginProtocol
import PluginSupervisor
import PluginStore
import PluginJSRuntime
import PluginCLI
import AppAdapters
import HostAdapters

/// `cli plugin …` in the app's own executable (docs/plugin-system.html,
/// section 14): the plugin package's command line with the real pieces —
/// the running app over `AgentIPC`, the real QDuoPluginHost in Contents/Helpers,
/// the install record and the keychain, and the app's model service for
/// `--ai-live`. Not compiled into the unit tests (they do not link the package).
extension AgentCLIEnvironment {

    static let livePlugin: (([String], AgentCLIEnvironment, @escaping (String) -> Void, @escaping (String) -> Void) -> Int32) = {
        arguments, env, out, err in
        // The command line drives its own loop until a run is over. That loop
        // runs on a thread of its own so that this, the main thread, keeps
        // serving the main queue and the main actor: the model service and
        // AppKit-free callbacks land there.
        var code: Int32 = 0
        var finished = false
        let lock = NSLock()
        let thread = Thread {
            let result = PluginCLI.execute(arguments, environment: pluginEnvironment(env), out: out, err: err)
            lock.lock()
            code = result.rawValue
            finished = true
            lock.unlock()
        }
        thread.stackSize = 8 << 20
        thread.start()
        while true {
            lock.lock()
            let done = finished
            lock.unlock()
            if done { break }
            _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
        return code
    }

    private static func pluginEnvironment(_ env: AgentCLIEnvironment) -> CLIEnvironment {
        // Inside an agent's sandbox the host is not started (JS runs in this
        // process), and the support folder may not be writable.
        if !env.sandboxed, case .failure(let problem) = HostCopies.prepare("QDuoPluginHost") {
            FileHandle.standardError.write(Data("note: \(problem)\n".utf8))
        }
        let fs = LocalFileSystem()
        let loop = ThreadRunLoop()
        let records = {
            InstallRecordStore(fileSystem: fs,
                               keys: KeychainRecordKeyStore(service: PluginPaths.recordKeyService,
                                                            accessGroup: KeychainAccessGroup.resolved),
                               directory: PluginPaths.pluginsDirectory.path, now: Date.init).load()
        }
        let run = RunEnvironment(
            fileSystemRead: { try fs.contents(of: $0) }, resolve: { fs.resolvingSymlinks($0) },
            launcher: RunLoopLauncher(loop: loop), loop: loop,
            watchdog: ProcessWatchdog(exitCode: ExitCode.environment.rawValue),
            inProcessLauncher: InProcessHostLauncher(network: URLSessionNetworkClient(scheduler: loop), loop: loop),
            limiter: SPIExecutionLimiter(lookup: { dlsym(UnsafeMutableRawPointer(bitPattern: -2), $0) }),
            memory: RusageMemoryProbe(),
            records: records,
            realSecret: { id, key in env.sandboxed ? nil : KeychainStore(service: PluginPaths.secretService(id)).get(key) },
            liveAI: env.sandboxed ? nil : CLILiveAI(loop: loop),
            hostExecutable: PluginPaths.pluginHost, sandboxed: env.sandboxed, qduoVersion: Brand.version,
            locale: language(env), ownURLSchemes: ["qduo", "qduo-debug", Brand.urlScheme],
            toolPath: loginPath())
        let channel = IPCPluginChannel(ipc: env.ipc, configPath: AgentIPC.canonicalPath(env.location.configURL),
                                       canReach: env.canReachApp, wait: env.confirmWait)
        return CLIEnvironment(app: channel, run: run, fileSystem: fs, reader: PluginRuntime.manifestReader,
                              sandboxed: env.sandboxed, currentDirectory: FileManager.default.currentDirectoryPath,
                              readStandardInput: {
                                  String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
                              })
    }

    /// The language the app would send a plugin: the language setting in the
    /// config (`general.language`), else the one the app shows. The command
    /// line runs before the app's language override is applied, so it reads
    /// the setting itself.
    private static func language(_ env: AgentCLIEnvironment) -> String {
        if let data = try? Data(contentsOf: env.location.configURL),
           let document = try? JSONDecoder().decode(JSONValue.self, from: data),
           let code = document[path: "general.language"]?.stringValue, !code.isEmpty {
            return code
        }
        return Bundle.main.preferredLocalizations.first ?? "en"
    }

    /// The PATH a process plugin gets in the app: the login shell's. Asked once,
    /// waited for at most 3 seconds (a command line, not the app's main thread).
    private static func loginPath() -> String {
        var path: String?
        let done = DispatchSemaphore(value: 0)
        LoginShellRunner.path(shell: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh") {
            path = $0
            done.signal()
        }
        _ = done.wait(timeout: .now() + 3)
        return path ?? ProcessInfo.processInfo.environment["PATH"] ?? ProcessPluginEnvironment.fallbackPath
    }
}

/// `--ai-live`: the app's model service, its answers handed back on the loop.
private final class CLILiveAI: LiveAIProvider {
    private let loop: RunLoopDriver
    private let llm: LLMService

    init(loop: RunLoopDriver) {
        self.loop = loop
        llm = LLMService()
    }

    func run(_ request: AIRequest, stream: Bool, onCumulative: @escaping (String) -> Void,
             reply: @escaping (Result<AIAnswer, RPCError>) -> Void) -> Cancellable {
        let loop = self.loop
        return AppPluginServices.runAI(llm: llm, request, stream: stream,
                                       onCumulative: { text in loop.schedule(after: 0) { onCumulative(text) } },
                                       reply: { result in loop.schedule(after: 0) { reply(result) } })
    }
}

/// The running app, as `plugin install | dev | uninstall | list | logs` reach
/// it: one request, one answer, over `AgentIPC`.
final class IPCPluginChannel: AppChannel {
    private let ipc: AgentIPCClient
    private let configPath: String
    private let canReach: Bool
    private let wait: TimeInterval
    private lazy var target: AgentIPC.Instance? = {
        guard canReach else { return nil }
        let running = ipc.ping(configPath: configPath)
        // Release before Debug when both run on the same config.
        return running.first { !$0.bundleID.hasSuffix(".debug") } ?? running.first
    }()

    init(ipc: AgentIPCClient, configPath: String, canReach: Bool, wait: TimeInterval) {
        self.ipc = ipc
        self.configPath = configPath
        self.canReach = canReach
        self.wait = wait
    }

    var isAppRunning: Bool { target != nil }

    private func request(_ op: String, _ argument: String, wait: TimeInterval) -> (AppReply, [AgentIPC.PluginListingWire]?) {
        guard let target else { return (.unreachable, nil) }
        guard (target.protocolVersion ?? 1) >= 3 else {
            return (.failed("The running \(Brand.name) (\(target.version)) is too old for plugins. Update it, then try again."), nil)
        }
        let message = AgentIPC.PluginRequest(requestID: UUID().uuidString, configPath: configPath, targetPID: target.pid,
                                             op: op, argument: argument)
        guard let reply = ipc.plugin(message, wait: wait) else {
            if !ipc.isRunning(pid: target.pid) { return (.unreachable, nil) }
            return (.failed("No answer from \(Brand.name) within \(Int(wait)) s. If it showed a window, the window stays "
                            + "open and what the user answers takes effect; check with `cli plugin list`."), nil)
        }
        switch reply.outcome {
        case "done": return (.done(reply.message), reply.listings)
        case "declined": return (.declined, nil)
        default: return (.failed(reply.message), nil)
        }
    }

    func install(path: String) -> AppReply { request("install", path, wait: wait).0 }
    func startDevelopment(folder: String) -> AppReply { request("dev", folder, wait: wait).0 }
    func stopDevelopment(id: String) -> AppReply { request("dev-stop", id, wait: 10).0 }
    func restartDevelopment(id: String) -> AppReply { request("dev-restart", id, wait: 10).0 }
    func uninstall(id: String) -> AppReply { request("uninstall", id, wait: wait).0 }

    func listPlugins() -> Result<[PluginListing], AppChannelError> {
        switch request("list", "", wait: 10) {
        case (.done, let listings?):
            return .success(listings.map { PluginListing(id: $0.id, version: $0.version, mode: $0.mode, state: $0.state) })
        case (.failed(let message), _): return .failure(.failed(message))
        default: return .failure(.unreachable)
        }
    }

    func logPath(id: String) -> String? {
        // The log lives in this build's log folder; the CLI is the same build.
        guard case .success(let plugin) = PluginID.parse(id) else { return nil }
        return PluginPaths.log(plugin).path
    }
}
