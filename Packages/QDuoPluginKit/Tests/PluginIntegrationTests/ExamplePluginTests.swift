import XCTest
import Network
import PluginModel
import PluginProtocol
import PluginSupervisor
import PluginStore
import PluginJSRuntime
import PluginCLI
import HostAdapters
@testable import AppAdapters

/// A tiny HTTP/1.1 server on localhost for the example plugins' requests.
final class FakeHTTPServer {
    struct Request { var method: String; var path: String; var headers: [String: String]; var body: Data }
    typealias Handler = (Request) -> (status: Int, contentType: String, body: String)
    private let listener: NWListener
    private let queue = DispatchQueue(label: "test.http")
    private let handler: Handler
    private(set) var requests: [Request] = []
    var port: UInt16 { listener.port!.rawValue }

    init(handler: @escaping Handler) throws {
        self.handler = handler
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 5)
    }

    deinit { listener.cancel() }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        var buffer = Data()
        func read() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, _ in
                guard let self else { return }
                if let data { buffer.append(data) }
                if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                    let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                    var headers: [String: String] = [:]
                    for line in head.dropFirst() {
                        if let colon = line.firstIndex(of: ":") {
                            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                        }
                    }
                    let length = Int(headers["content-length"] ?? "0") ?? 0
                    if buffer.count - end.upperBound >= length {
                        let parts = head[0].split(separator: " ")
                        let request = Request(method: String(parts[0]), path: String(parts[1]), headers: headers,
                                              body: Data(buffer[end.upperBound..<(end.upperBound + length)]))
                        self.requests.append(request)
                        let (status, type, body) = self.handler(request)
                        let bytes = Data(body.utf8)
                        let response = "HTTP/1.1 \(status) X\r\nContent-Type: \(type)\r\nContent-Length: \(bytes.count)\r\nConnection: close\r\n\r\n"
                        connection.send(content: Data(response.utf8) + bytes, completion: .contentProcessed { _ in connection.cancel() })
                        return
                    }
                }
                if done { connection.cancel() } else { read() }
            }
        }
        read()
    }
}

/// The three plugins in plugins/examples, run the way `plugin run` runs them:
/// the real hosts and processes, the real network (to the fake server).
final class ExamplePluginTests: XCTestCase {

    let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../../../plugins/examples").standardizedFileURL.path
    var scratch: String!
    let fs = LocalFileSystem()

    override func setUpWithError() throws {
        scratch = fs.resolvingSymlinks(FileManager.default.temporaryDirectory.appendingPathComponent("qduo-examples-\(UUID().uuidString)").path)
        try fs.createDirectory(scratch)
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: scratch) }

    var host: String {
        Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("QDuoPluginHost").path
    }

    /// A copy of an example whose manifest also allows the fake server and
    /// whose preferences default to it.
    func copy(_ name: String, server: FakeHTTPServer?, preferences: [String: JSONValue] = [:]) throws -> String {
        let folder = scratch + "/" + name
        try fs.copyItem(from: examples + "/" + name, to: folder)
        guard let server else { return folder }
        let path = folder + "/qduo-plugin.json"
        var doc = try JSONValue.parse(fs.contents(of: path)).objectValue!
        var permissions = doc["permissions"]?.objectValue ?? [:]
        permissions["network"] = .array((permissions["network"]?.arrayValue ?? []) + [.string("localhost:\(server.port)")])
        doc["permissions"] = .object(permissions)
        if case .array(let prefs)? = doc["preferences"] {
            doc["preferences"] = .array(prefs.map { pref in
                guard var o = pref.objectValue, let id = o["id"]?.stringValue, let value = preferences[id] else { return pref }
                o["default"] = value
                return .object(o)
            })
        }
        try fs.write(JSONValue.object(doc).serialized(), to: path)
        return folder
    }

    func environment(sandboxed: Bool = false) -> RunEnvironment {
        let loop = ThreadRunLoop()
        return RunEnvironment(
            fileSystemRead: { [fs] in try fs.contents(of: $0) }, resolve: { [fs] in fs.resolvingSymlinks($0) },
            launcher: RunLoopLauncher(loop: loop), loop: loop, watchdog: ProcessWatchdog(exitCode: 99),
            inProcessLauncher: InProcessHostLauncher(network: URLSessionNetworkClient(scheduler: DispatchQueueScheduler(queue: .main)), loop: loop),
            limiter: SPIExecutionLimiter(lookup: { dlsym(UnsafeMutableRawPointer(bitPattern: -2), $0) }), memory: RusageMemoryProbe(),
            records: { .empty }, realSecret: { _, _ in nil }, liveAI: nil, hostExecutable: host, sandboxed: sandboxed,
            qduoVersion: "26.12.40", locale: "en", ownURLSchemes: ["qduo"],
            toolPath: ProcessInfo.processInfo.environment["PATH"] ?? ProcessPluginEnvironment.fallbackPath)
    }

    func requireHost() throws {
        guard FileManager.default.isExecutableFile(atPath: host) else { throw XCTSkip("QDuoPluginHost is not built") }
    }

    func testEveryExampleValidates() throws {
        try requireHost()
        // claude-handoff requires `python3` and `claude`. Whether they are installed depends
        // on the machine (CI's has no `claude`), so every required tool is stood in for here.
        var run = environment()
        run.toolPath = "/stand-in/bin"
        run.isExecutable = { $0.hasPrefix("/stand-in/bin/") }
        for name in ["deepl", "web-summary", "claude-handoff"] {
            var out: [String] = []
            let env = CLIEnvironment(app: NoApp(), run: run, fileSystem: fs,
                                     reader: ManifestReader(qduoVersion: SemanticVersion("26.12.40")!, ownURLSchemes: ["qduo"]),
                                     sandboxed: false, currentDirectory: "/", readStandardInput: { "" })
            let code = PluginCLI.execute(["validate", examples + "/" + name], environment: env, out: { out.append($0) }, err: { out.append($0) })
            XCTAssertEqual(code, .success, "\(name): \(out.joined())")
        }
    }

    func testDeepLTranslatesThroughTheRealHost() throws {
        try requireHost()
        let server = try FakeHTTPServer { request in
            if request.headers["authorization"] != "DeepL-Auth-Key test:fx" { return (403, "application/json", "{}") }
            return (200, "application/json", #"{"translations":[{"detected_source_language":"FR","text":"Hello"}]}"#)
        }
        let folder = try copy("deepl", server: server, preferences: ["endpoint": .string("http://localhost:\(server.port)")])
        var options = RunOptions(folder: folder, mode: .action("translate"), text: "Bonjour")
        options.fakeSecrets = ["apiKey": "test:fx"]
        options.timeout = 30
        let (code, transcript) = RunHarness(environment: environment()).run(options, configPath: nil)
        XCTAssertEqual(code, .success, transcript.map { $0.text() }.joined(separator: "\n"))
        XCTAssertEqual(transcript.last, .outcome(.finished(.text("Hello"), panel: nil)))
        let body = try JSONValue.parse(XCTUnwrap(server.requests.first?.body))
        XCTAssertEqual(body.objectValue?["target_lang"], "ZH-HANS")
        XCTAssertEqual(server.requests.first?.path, "/v2/translate")

        // As a translation engine, with a wrong key: the error the user sees.
        var translate = RunOptions(folder: folder, mode: .translate(translator: "deepl", from: "fr", to: "en"), text: "Bonjour")
        translate.fakeSecrets = ["apiKey": "wrong"]
        let (failed, failure) = RunHarness(environment: environment()).run(translate, configPath: nil)
        XCTAssertEqual(failed, .pluginError)
        XCTAssertTrue(failure.last?.text().contains("refused the API key (403)") ?? false, failure.map { $0.text() }.joined(separator: "\n"))
    }

    func testWebSummaryStreamsAndOffersACopyButton() throws {
        try requireHost()
        let server = try FakeHTTPServer { _ in
            (200, "text/html", "<html><head><style>x{}</style><script>evil()</script></head><body><h1>Title</h1><p>First &amp; second.</p></body></html>")
        }
        let folder = try copy("web-summary", server: server)
        var options = RunOptions(folder: folder, mode: .action("summarize"), text: "http://localhost:\(server.port)/page")
        options.aiReplies = ["A short gist"]
        options.timeout = 30
        let (code, transcript) = RunHarness(environment: environment()).run(options, configPath: nil)
        let text = transcript.map { $0.text() }.joined(separator: "\n")
        XCTAssertEqual(code, .success, text)
        XCTAssertTrue(text.contains("← ui.addButton"), text)
        XCTAssertEqual(transcript.last, .outcome(.finished(.keep, panel: PanelSnapshot(markdown: "A short gist", truncated: false))))
        XCTAssertTrue(text.contains(#"Title\nFirst & second."#), "the page text reached the model: \(text)")
        XCTAssertFalse(text.contains("evil()"), "scripts are stripped")

        var copy = RunOptions(folder: folder, mode: .action("copySummary"), text: "")
        copy.data = ["summary": "A short gist"]
        let (copied, copyTranscript) = RunHarness(environment: environment()).run(copy, configPath: nil)
        XCTAssertEqual(copied, .success)
        XCTAssertTrue(copyTranscript.contains(.received(method: "effect.copy", params: ["text": "A short gist"])))
    }

    func testClaudeHandoffAsksStreamsAndNotifies() throws {
        let python = ["/usr/bin/python3", "/opt/homebrew/bin/python3", "/usr/local/bin/python3"].first { FileManager.default.isExecutableFile(atPath: $0) }
        guard python != nil, (try? Process.run(URL(fileURLWithPath: "/usr/bin/env"), arguments: ["python3", "-c", "1"]))
            .map({ $0.waitUntilExit(); return $0.terminationStatus == 0 }) == true else { throw XCTSkip("python3 is not available") }
        let bin = scratch + "/bin"
        try fs.createDirectory(bin)
        try fs.write(Data("#!/bin/sh\necho \"line one\"\necho \"you said: $2\" | head -c 40\necho\n".utf8), to: bin + "/claude")
        try fs.setPermissions(bin + "/claude", posix: 0o755)
        let oldPath = ProcessInfo.processInfo.environment["PATH"] ?? ""
        setenv("PATH", bin + ":" + oldPath, 1)
        defer { setenv("PATH", oldPath, 1) }

        let folder = try copy("claude-handoff", server: nil)
        var options = RunOptions(folder: folder, mode: .action("ask"), text: "the selected text")
        options.inputAnswers = ["explain"]
        options.timeout = 30
        let (code, transcript) = RunHarness(environment: environment()).run(options, configPath: nil)
        let text = transcript.map { $0.text() }.joined(separator: "\n")
        XCTAssertEqual(code, .success, text)
        XCTAssertTrue(text.contains("← ui.input"), text)
        XCTAssertTrue(text.contains("← ui.notify"), text)
        guard case .outcome(.finished(.keep, let panel?))? = transcript.last else { return XCTFail(text) }
        XCTAssertTrue(panel.markdown.hasPrefix("line one\nyou said: explain"), panel.markdown)

        // No answer to the question: the plugin stops quietly.
        var cancelled = RunOptions(folder: folder, mode: .action("ask"), text: "x")
        cancelled.timeout = 30
        let (quiet, quietTranscript) = RunHarness(environment: environment()).run(cancelled, configPath: nil)
        XCTAssertEqual(quiet, .success, quietTranscript.map { $0.text() }.joined(separator: "\n"))
        XCTAssertEqual(quietTranscript.last, .outcome(.finished(.nothing, panel: nil)))
    }

    // MARK: - The two in the skill, which other agents copy

    /// Run from a copy, so that nothing is left in the skill QDuo ships.
    private func runSkillExample(_ name: String, _ action: String, text: String,
                                 _ change: (inout RunOptions) -> Void = { _ in }) throws -> (ExitCode, [TranscriptEvent]) {
        let folder = scratch + "/" + name
        if !FileManager.default.fileExists(atPath: folder) { try fs.copyItem(from: examples + "/../../skill/references/examples/" + name, to: folder) }
        var options = RunOptions(folder: folder, mode: .action(action), text: text)
        options.timeout = 30
        change(&options)
        return RunHarness(environment: environment()).run(options, configPath: nil)
    }

    func testTheSkillsJSExampleAsksWithMenusAndOffersButtons() throws {
        let (code, transcript) = try runSkillExample("rewrite-js", "rewrite", text: "We ship late.") {
            $0.inputAnswers = ["say sorry"]; $0.menuPicks = ["tone": 1]; $0.aiReplies = ["We apologise."]
        }
        let text = transcript.map { $0.text() }.joined(separator: "\n")
        XCTAssertEqual(code, .success, text)
        XCTAssertTrue(text.contains("a formal tone, about as long. say sorry"), text)
        guard case .outcome(.finished(.keep, let panel?))? = transcript.last else { return XCTFail(text) }
        XCTAssertEqual(panel.markdown, "We apologise.")

        let (closed, closedTranscript) = try runSkillExample("rewrite-js", "rewrite", text: "x")
        XCTAssertEqual(closed, .success)
        XCTAssertEqual(closedTranscript.last, .outcome(.finished(.nothing, panel: nil)))
    }

    func testTheSkillsPythonExampleAsksWithAMenuAndSaves() throws {
        let (code, transcript) = try runSkillExample("save-note-python", "save", text: "a line") {
            $0.inputAnswers = ["try this"]; $0.menuPicks = ["file": 1]
        }
        let text = transcript.map { $0.text() }.joined(separator: "\n")
        XCTAssertEqual(code, .success, text)
        guard case .outcome(.finished(.keep, let panel?))? = transcript.last else { return XCTFail(text) }
        XCTAssertEqual(panel.markdown, "Saved to **ideas.md**.")

        let (closed, closedTranscript) = try runSkillExample("save-note-python", "save", text: "x")
        XCTAssertEqual(closed, .success)
        XCTAssertEqual(closedTranscript.last, .outcome(.finished(.nothing, panel: nil)))
    }
}

final class NoApp: AppChannel {
    var isAppRunning = false
    func install(path: String) -> AppReply { .unreachable }
    func startDevelopment(folder: String) -> AppReply { .unreachable }
    func stopDevelopment(id: String) -> AppReply { .unreachable }
    func restartDevelopment(id: String) -> AppReply { .unreachable }
    func uninstall(id: String) -> AppReply { .unreachable }
    func listPlugins() -> Result<[PluginListing], AppChannelError> { .failure(.unreachable) }
    func logPath(id: String) -> String? { nil }
}
