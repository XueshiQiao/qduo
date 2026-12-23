import XCTest
import PluginModel
import PluginProtocol
import PluginStore
import PluginSupervisor
import PluginJSRuntime
import PluginTestSupport
import JavaScriptCore
@testable import PluginCLI

final class FakeApp: AppChannel {
    var isAppRunning = true
    var reply: AppReply = .done("installed com.example.p 1.0.0")
    var calls: [String] = []
    var listing: [PluginListing] = [PluginListing(id: "com.example.p", version: "1.0.0", mode: "installed", state: "ready")]
    func install(path: String) -> AppReply { calls.append("install \(path)"); return reply }
    func startDevelopment(folder: String) -> AppReply { calls.append("dev \(folder)"); return reply }
    func stopDevelopment(id: String) -> AppReply { calls.append("dev-stop \(id)"); return reply }
    func restartDevelopment(id: String) -> AppReply { calls.append("dev-restart \(id)"); return reply }
    func uninstall(id: String) -> AppReply { calls.append("uninstall \(id)"); return reply }
    func listPlugins() -> Result<[PluginListing], AppChannelError> { calls.append("list"); return .success(listing) }
    func logPath(id: String) -> String? { "/logs/\(id).log" }
}

final class NoNetwork: NetworkClient {
    var requests: [URLRequest] = []
    final class C: Cancellable { func cancel() {} }
    func start(_ request: URLRequest, allow: @escaping (URL) -> Bool, onResponse: @escaping (HTTPURLResponse) -> Void,
               onData: @escaping (Data) -> Void, onComplete: @escaping (NetworkFailure?) -> Void) -> Cancellable {
        requests.append(request); onComplete(.transport("offline in tests")); return C()
    }
}

final class RefusingLauncher: ProcessLauncher {
    var launched = 0
    func launch(_ spec: LaunchSpec, events: ProcessEvents) throws -> RunningProcess {
        launched += 1
        throw LaunchError.spawnFailed(code: 1, message: "not in tests")
    }
}

final class NoMemory: MemoryProbe { func footprint(of pid: Int32) -> UInt64? { 1 } }

final class ExecuteTests: XCTestCase {

    var fs: MemoryFileSystem!
    var app: FakeApp!
    var realLauncher: RefusingLauncher!
    var out: [String] = []
    var err: [String] = []
    var sandboxed = false
    var stdin = ""

    override func setUp() {
        fs = MemoryFileSystem()
        app = FakeApp()
        realLauncher = RefusingLauncher()
        out = []; err = []; sandboxed = false
    }

    /// By default the "real" launcher is a working in-process host, so commands
    /// outside the sandbox can reach a host; tests about launch failures switch
    /// to `realLauncher` (which refuses and counts).
    var useRefusingLauncher = false
    var records: InstallRecordStore.LoadResult = .empty
    var realSecrets: [String: String] = [:]
    let watchdog = FakeWatchdog()

    func environment() -> CLIEnvironment {
        let loop = ManualRunLoop()
        let inProcess = InProcessHostLauncher(network: NoNetwork(), loop: loop)
        let run = RunEnvironment(
            fileSystemRead: { [unowned self] in try self.fs.contents(of: $0) },
            resolve: { [unowned self] in self.fs.resolvingSymlinks($0) },
            launcher: useRefusingLauncher ? realLauncher : inProcess, loop: loop, watchdog: watchdog,
            inProcessLauncher: inProcess,
            limiter: SPIExecutionLimiter(lookup: { dlsym(UnsafeMutableRawPointer(bitPattern: -2), $0) }),
            memory: NoMemory(),
            records: { [unowned self] in self.records }, realSecret: { [unowned self] _, id in self.realSecrets[id] },
            liveAI: nil, hostExecutable: "/App/QDuo.app/Contents/Helpers/QDuoPluginHost",
            sandboxed: sandboxed, qduoVersion: "26.12.40", locale: "en", ownURLSchemes: ["qduo"])
        return CLIEnvironment(app: app, run: run, fileSystem: fs,
                              reader: ManifestReader(qduoVersion: SemanticVersion("26.12.40")!, ownURLSchemes: ["qduo"]),
                              sandboxed: sandboxed, currentDirectory: "/work", readStandardInput: { [unowned self] in self.stdin })
    }

    @discardableResult
    func exec(_ args: [String]) -> ExitCode {
        PluginCLI.execute(args, environment: environment(), out: { [unowned self] in self.out.append($0) },
                          err: { [unowned self] in self.err.append($0) })
    }

    func addJSPlugin(_ dir: String, code: String = "module.exports = { actions: { go: (input) => input.text.toUpperCase() } }") {
        fs.addFile("\(dir)/qduo-plugin.json", #"{"id":"com.example.p","name":"P","version":"1.0.0","runtime":"js","main":"main.js","apiVersion":1,"actions":[{"id":"go","title":"Go"}]}"#)
        fs.addFile("\(dir)/main.js", code)
    }

    // MARK: Usage

    func testNoArgumentsPrintsUsage() {
        XCTAssertEqual(exec([]), .success)
        XCTAssertTrue(out.joined().contains("validate"))
        for name in PluginCLI.commandNames { XCTAssertTrue(PluginCLI.usage.contains(name), name) }
    }

    func testUsageErrorExitCode() {
        XCTAssertEqual(exec(["explode"]), .usage)
        XCTAssertFalse(err.isEmpty)
    }

    // MARK: new

    func testNewWritesAValidPlugin() {
        XCTAssertEqual(exec(["new", "com.example.fresh", "--runtime", "js", "--dir", "/work/fresh"]), .success)
        XCTAssertNotNil(fs.text("/work/fresh/qduo-plugin.json"))
        XCTAssertNotNil(fs.text("/work/fresh/qduo.d.ts"))
        XCTAssertEqual(exec(["validate", "/work/fresh"]), .success)
    }

    func testNewDefaultsToAFolderNamedAfterTheID() {
        XCTAssertEqual(exec(["new", "com.example.fresh", "--runtime", "process"]), .success)
        XCTAssertTrue(fs.isExecutable("/work/com.example.fresh/main.py"))
    }

    func testNewRefusesANonEmptyFolderAndABadID() {
        fs.addFile("/work/taken/x", "x")
        XCTAssertEqual(exec(["new", "com.example.x", "--runtime", "js", "--dir", "/work/taken"]), .usage)
        XCTAssertEqual(exec(["new", "BadID", "--runtime", "js"]), .usage)
    }

    // MARK: validate

    func testValidateReportsEverything() throws {
        fs.addFile("/work/p/qduo-plugin.json", #"{"id":"Bad","version":"1","runtime":"js","main":"main.js","apiVersion":1}"#)
        XCTAssertEqual(exec(["validate", "/work/p", "--json"]), .validationFailed)
        let v = try JSONValue.parse(Data(out.joined().utf8))
        let codes = v.objectValue?["issues"]?.arrayValue?.compactMap { $0.objectValue?["code"]?.stringValue } ?? []
        XCTAssertTrue(codes.contains("invalid-plugin-id"))
        XCTAssertTrue(codes.contains("invalid-version"))
        XCTAssertTrue(codes.contains("file-missing"))
    }

    func testValidateChecksExports() {
        addJSPlugin("/work/p", code: "module.exports = { actions: {} }")
        XCTAssertEqual(exec(["validate", "/work/p"]), .validationFailed)
        XCTAssertTrue(out.joined().contains("export-missing") || out.joined().contains("go"))
    }

    func testValidateRelativeFolder() {
        addJSPlugin("/work/p")
        XCTAssertEqual(exec(["validate", "p"]), .success)
    }

    func testValidateInsideTheSandboxInspectsInProcess() {
        sandboxed = true
        useRefusingLauncher = true
        addJSPlugin("/work/p", code: "module.exports = { actions: {} }")
        XCTAssertEqual(exec(["validate", "/work/p"]), .validationFailed)
        XCTAssertEqual(realLauncher.launched, 0)
    }

    func testValidateOutsideTheSandboxNeedsAHost() {
        useRefusingLauncher = true
        addJSPlugin("/work/p")
        XCTAssertEqual(exec(["validate", "/work/p"]), .environment)
        XCTAssertEqual(realLauncher.launched, 1)
    }

    // MARK: Commands relayed to the app

    func testInstall() {
        XCTAssertEqual(exec(["install", "/work/p"]), .success)
        XCTAssertEqual(app.calls, ["install /work/p"])
        app.reply = .declined
        XCTAssertEqual(exec(["install", "/work/p"]), .userDeclined)
        app.reply = .failed("not a plugin")
        XCTAssertEqual(exec(["install", "/work/p"]), .validationFailed)
        app.reply = .unreachable
        XCTAssertEqual(exec(["install", "/work/p"]), .environment)
    }

    func testInstallWhenQDuoIsNotRunning() {
        app.isAppRunning = false
        XCTAssertEqual(exec(["install", "/work/p"]), .environment)
        XCTAssertTrue(app.calls.isEmpty, "never writes files itself")
        XCTAssertTrue(err.joined().contains("QDuo"))
    }

    func testAppCommandsRefusedInsideAnAgentSandbox() {
        sandboxed = true
        for args in [["install", "/p"], ["dev", "/p"], ["uninstall", "a.b"], ["list"], ["dev", "--stop", "a.b"]] {
            XCTAssertEqual(exec(args), .environment, "\(args)")
        }
        XCTAssertTrue(app.calls.isEmpty)
    }

    func testDevUninstallList() {
        XCTAssertEqual(exec(["dev", "/work/p"]), .success)
        XCTAssertEqual(exec(["dev", "--restart", "com.example.p"]), .success)
        XCTAssertEqual(exec(["dev", "--stop", "com.example.p"]), .success)
        XCTAssertEqual(exec(["uninstall", "com.example.p"]), .success)
        XCTAssertEqual(exec(["list", "--json"]), .success)
        XCTAssertEqual(app.calls, ["dev /work/p", "dev-restart com.example.p", "dev-stop com.example.p", "uninstall com.example.p", "list"])
        XCTAssertTrue(out.last?.contains("com.example.p") ?? false)
    }

    func testLogs() {
        fs.addFile("/logs/com.example.p.log", "line 1\nline 2\n")
        XCTAssertEqual(exec(["logs", "com.example.p"]), .success)
        XCTAssertTrue(out.joined().contains("line 2"))
        // Nothing logged yet: said, not an error.
        XCTAssertEqual(exec(["logs", "com.example.none"]), .success)
        XCTAssertTrue(out.last?.contains("has not written to its log yet") ?? false)
    }

    // MARK: pack

    func testPack() throws {
        addJSPlugin("/work/p")
        fs.addFile("/work/p/.DS_Store", "x")
        XCTAssertEqual(exec(["pack", "/work/p", "--output", "/work/p.qduoplugin"]), .success)
        let zip = try ZipArchive(data: fs.contents(of: "/work/p.qduoplugin"))
        XCTAssertEqual(Set(zip.entries.map(\.path)), ["qduo-plugin.json", "main.js"])
    }

    func testPackRefusesAnInvalidPlugin() {
        fs.addFile("/work/p/qduo-plugin.json", "{}")
        XCTAssertEqual(exec(["pack", "/work/p"]), .validationFailed)
    }

    // MARK: run

    func testRunInsideTheSandboxUsesTheInProcessHost() {
        sandboxed = true
        useRefusingLauncher = true
        addJSPlugin("/work/p")
        XCTAssertEqual(exec(["run", "/work/p", "go", "--text", "hello"]), .success)
        XCTAssertEqual(realLauncher.launched, 0)
        let all = out.joined(separator: "\n")
        XCTAssertTrue(all.contains("HELLO"))
        XCTAssertTrue(all.contains("沙箱") || all.contains("sandbox"))
    }

    func testRunReadsTextFromStandardInput() {
        sandboxed = true
        addJSPlugin("/work/p")
        stdin = "from stdin"
        XCTAssertEqual(exec(["run", "/work/p", "go", "--text", "-"]), .success)
        XCTAssertTrue(out.joined(separator: "\n").contains("FROM STDIN"))
    }

    func testRunReportsPluginFailure() {
        sandboxed = true
        addJSPlugin("/work/p", code: "module.exports = { actions: { go: () => { throw new Error('nope') } } }")
        XCTAssertEqual(exec(["run", "/work/p", "go", "--text", "x"]), .pluginError)
        XCTAssertTrue(out.joined(separator: "\n").contains("nope"))
    }

    func testRunJSONTranscriptIsOneObjectPerLine() throws {
        sandboxed = true
        addJSPlugin("/work/p")
        XCTAssertEqual(exec(["run", "/work/p", "go", "--text", "x", "--json"]), .success)
        for line in out.joined().split(separator: "\n") {
            XCTAssertNotNil(try JSONValue.parse(Data(line.utf8)).objectValue?["event"])
        }
    }

    func testRunValidatesFirst() {
        fs.addFile("/work/p/qduo-plugin.json", "{}")
        XCTAssertEqual(exec(["run", "/work/p", "go", "--text", "x"]), .validationFailed)
    }

    func testRunUsesTheRealHostOutsideTheSandbox() {
        useRefusingLauncher = true
        addJSPlugin("/work/p")
        XCTAssertEqual(exec(["run", "/work/p", "go", "--text", "x"]), .environment)   // RefusingLauncher → launch error
        XCTAssertEqual(realLauncher.launched, 1)
    }

    /// A development-mode plugin gets its real secret, and the transcript still
    /// never shows it.
    func testRealSecretsNeverReachTheOutput() {
        sandboxed = true
        let id = PluginID(unchecked: "com.example.p")
        fs.addFile("/work/p/qduo-plugin.json", #"{"id":"com.example.p","name":"P","version":"1.0.0","runtime":"js","main":"main.js","apiVersion":1,"actions":[{"id":"go","title":"Go"}],"preferences":[{"id":"apiKey","type":"secret","title":"K"}]}"#)
        fs.addFile("/work/p/main.js", "module.exports = { actions: { go: async (i, q) => { const k = await q.secrets.get('apiKey'); console.log('key ' + k); return 'used ' + k } } }")
        records = .loaded(InstallRecord(sequence: 1, plugins: [id: InstalledPlugin(
            id: id, version: SemanticVersion("1.0.0")!, mode: .development, location: "/work/p",
            source: .development(path: "/work/p"), runtime: .js(main: "main.js"), granted: .none, pinnedFiles: [:], installedAt: 0)]))
        realSecrets = ["apiKey": "sk-real-abcdef"]
        XCTAssertEqual(exec(["run", "/work/p", "go", "--text", "x"]), .success)
        let all = (out + err).joined(separator: "\n")
        XCTAssertFalse(all.contains("sk-real-abcdef"))
        XCTAssertTrue(all.contains("<secret>"))
        XCTAssertTrue(watchdog.disarmed)
    }

    func testLiveAIRefusedWithAConfigOverride() {
        sandboxed = false
        addJSPlugin("/work/p")
        XCTAssertEqual(exec(["run", "/work/p", "go", "--text", "x", "--ai-live", "--config", "/tmp/other.json"]), .environment)
        XCTAssertTrue(err.joined().contains("--config"))
    }

    func testRunLiveAIRefusedForAnUnknownFolder() {
        sandboxed = false
        addJSPlugin("/work/p")
        XCTAssertEqual(exec(["run", "/work/p", "go", "--text", "x", "--ai-live"]), .environment)
        XCTAssertTrue(err.joined().contains("--ai-live"))
    }
}
