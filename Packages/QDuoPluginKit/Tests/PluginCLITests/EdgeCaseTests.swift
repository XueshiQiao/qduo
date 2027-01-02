import XCTest
import PluginModel
import PluginProtocol
import PluginStore
import PluginSupervisor
import PluginJSRuntime
import PluginTestSupport
import Conditions
import JavaScriptCore
@testable import PluginCLI

/// Boundaries found while implementing step 3, the command-line block.
final class CLIEdgeCaseTests: XCTestCase {

    final class App: AppChannel {
        var isAppRunning = true
        var listing: Result<[PluginListing], AppChannelError> = .success([PluginListing(id: "a.b", version: "1.0.0", mode: "installed", state: "ready")])
        var logs: [String: String] = [:]
        func install(path: String) -> AppReply { .done("ok") }
        func startDevelopment(folder: String) -> AppReply { .done("ok") }
        func stopDevelopment(id: String) -> AppReply { .done("ok") }
        func restartDevelopment(id: String) -> AppReply { .done("ok") }
        func uninstall(id: String) -> AppReply { .done("ok") }
        func listPlugins() -> Result<[PluginListing], AppChannelError> { listing }
        func logPath(id: String) -> String? { logs[id] }
    }

    final class Live: LiveAIProvider {
        func run(_ request: AIRequest, stream: Bool, onCumulative: @escaping (String) -> Void,
                 reply: @escaping (Result<AIAnswer, RPCError>) -> Void) -> Cancellable {
            reply(.success(AIAnswer(text: "live answer", model: "real/model")))
            return NothingToCancel()
        }
    }

    /// A launcher whose processes do whatever the test says.
    final class ScriptedLauncher: ProcessLauncher {
        enum Behaviour { case exitAtOnce, silent, oddReply }
        var behaviour: Behaviour
        let loop: ManualRunLoop
        init(_ behaviour: Behaviour, loop: ManualRunLoop) { self.behaviour = behaviour; self.loop = loop }
        final class P: RunningProcess {
            let pid: Int32 = 1
            var queuedWriteBytes = 0
            var onWrite: () -> Void = {}
            func enqueueWrite(_ data: Data) -> Bool { onWrite(); return true }
            func closeStdin() {}
            func send(_ signal: ProcessSignal) {}
        }
        func launch(_ spec: LaunchSpec, events: ProcessEvents) throws -> RunningProcess {
            if behaviour == .exitAtOnce { loop.async { events.processExited(.exited(code: 2)) } }
            let p = P()
            if behaviour == .oddReply {
                p.onWrite = { [loop] in loop.async { events.processWroteStdout(RPCMessage.response(id: .number(1), result: "x").encodedLine()) } }
            }
            return p
        }
    }

    var fs: MemoryFileSystem!
    var app: App!
    var loop: ManualRunLoop!
    var out: [String] = []
    var err: [String] = []
    var sandboxed = true
    var launcherOverride: ProcessLauncher?
    var records: InstallRecordStore.LoadResult = .empty
    var liveAI: LiveAIProvider?
    let id = PluginID(unchecked: "com.example.p")

    override func setUp() {
        fs = MemoryFileSystem(); app = App(); loop = ManualRunLoop(); out = []; err = []; sandboxed = true
        launcherOverride = nil; records = .empty; liveAI = nil
    }

    func environment() -> CLIEnvironment {
        let inProcess = InProcessHostLauncher(network: NoNetwork(), loop: loop)
        let run = RunEnvironment(
            fileSystemRead: { [unowned self] in try self.fs.contents(of: $0) }, resolve: { [unowned self] in self.fs.resolvingSymlinks($0) },
            launcher: launcherOverride ?? inProcess, loop: loop, watchdog: FakeWatchdog(), inProcessLauncher: inProcess,
            limiter: SPIExecutionLimiter(lookup: { dlsym(UnsafeMutableRawPointer(bitPattern: -2), $0) }), memory: NoMemory(),
            records: { [unowned self] in self.records }, realSecret: { _, _ in "s3cret-value" }, liveAI: liveAI,
            hostExecutable: "/h", sandboxed: sandboxed, qduoVersion: "26.12.40", locale: "en", ownURLSchemes: ["qduo"])
        return CLIEnvironment(app: app, run: run, fileSystem: fs,
                              reader: ManifestReader(qduoVersion: SemanticVersion("26.12.40")!, ownURLSchemes: ["qduo"]),
                              sandboxed: sandboxed, currentDirectory: "/work", readStandardInput: { "" })
    }

    @discardableResult
    func exec(_ args: [String]) -> ExitCode {
        PluginCLI.execute(args, environment: environment(), out: { [unowned self] in self.out.append($0) },
                          err: { [unowned self] in self.err.append($0) })
    }

    var output: String { out.joined() }

    func plugin(_ manifest: [String: JSONValue] = [:], code: String = "module.exports = { actions: { go: (i) => i.text } }",
                files: [String: String] = [:]) {
        var doc: [String: JSONValue] = ["id": "com.example.p", "name": "P", "version": "1.0.0", "runtime": "js", "main": "main.js",
                                        "apiVersion": 1, "actions": [["id": "go", "title": "Go"]]]
        for (k, v) in manifest { doc[k] = v }
        fs.addFile("/work/p/qduo-plugin.json", doc.isEmpty ? Data() : JSONValue.object(doc).serialized())
        fs.addFile("/work/p/main.js", code)
        for (path, text) in files { fs.addFile("/work/p/\(path)", text) }
    }

    // MARK: run --when

    func testWhenReportsEveryLeaf() {
        plugin(["conditions": "conditions.js",
                "actions": [["id": "go", "title": "Go", "when": ["all": [["js": "isIssue"], ["length": ["min": 1]], ["not": ["app": ["com.apple.Terminal"]]]]]],
                            ["id": "plain", "title": "Plain"]]],
               code: "module.exports = { actions: { go: (i) => i.text, plain: (i) => i.text } }",
               files: ["conditions.js": "module.exports = { isIssue: s => /^[A-Z]+-\\d+$/.test(s.text) }"])
        XCTAssertEqual(exec(["run", "/work/p", "go", "--when", "--text", "QDUO-12"]), .success)
        XCTAssertTrue(output.contains("js(\"isIssue\") → yes"), output)
        XCTAssertTrue(output.contains("the action is shown"), output)
        XCTAssertEqual(exec(["run", "/work/p", "plain", "--when", "--text", "x"]), .success)
        XCTAssertTrue(output.contains("always shown"))
        XCTAssertEqual(exec(["run", "/work/p", "nope", "--when", "--text", "x"]), .usage)
    }

    func testWhenWithoutAConditionsFileAnswersUnknownForJS() {
        plugin(["actions": [["id": "go", "title": "Go", "when": ["lang": "en"]]]])
        XCTAssertEqual(exec(["run", "/work/p", "go", "--when", "--text", "This is an English sentence about the weather."]), .success)
        XCTAssertTrue(output.contains("lang([\"en\"]) → yes"), output)
    }

    func testSelectionFacts() {
        var o = RunOptions(folder: "/p", mode: .action("go"), text: "")
        o.context = ["app": ["bundleID": "a.b", "name": "B"], "links": ["inText": []]]
        let empty = CLISelectionFacts(options: o)
        XCTAssertEqual(empty.lineCount, 0)
        XCTAssertNil(empty.isLanguage("en", deadline: 0))
        XCTAssertNil(empty.primaryLanguage(deadline: 0))
        XCTAssertEqual(empty.appBundleID, "a.b")
        XCTAssertTrue(empty.hasLink)
        o.text = "Hello Привет ひらがな カタカナ 한국어 中文 https://example.com /usr/bin 42 +1 (415) 555-0100 tomorrow at 5pm"
        o.context = nil
        let f = CLISelectionFacts(options: o)
        XCTAssertEqual(f.scripts(deadline: 0), [.latin, .cyrillic, .hiragana, .katakana, .hangul, .han])
        XCTAssertTrue(f.hasLink)
        for kind in TextKind.allCases where ![.address, .email, .math, .json, .code].contains(kind) {
            XCTAssertEqual(f.matches(kind, whole: false, deadline: 0), true, "\(kind)")
            XCTAssertEqual(f.matches(kind, whole: true, deadline: 0), false, "\(kind)")
        }
        o.text = "someone@example.com"
        XCTAssertEqual(CLISelectionFacts(options: o).matches(.email, whole: true, deadline: 0), true)
        o.text = "~/notes.txt"
        XCTAssertEqual(CLISelectionFacts(options: o).matches(.path, whole: true, deadline: 0), true)
        o.text = "see\n12 * 3"
        XCTAssertEqual(CLISelectionFacts(options: o).matches(.math, whole: false, deadline: 0), true)
        XCTAssertEqual(CLISelectionFacts(options: o).matches(.math, whole: true, deadline: 0), false)
        XCTAssertNil(CLISelectionFacts(options: o).isEditable)
        o.text = "1,234.5"
        XCTAssertEqual(CLISelectionFacts(options: o).matches(.number, whole: true, deadline: 0), true)
        o.text = "1 Infinite Loop, Cupertino, CA 95014"
        XCTAssertNotNil(CLISelectionFacts(options: o).matches(.address, whole: false, deadline: 0))
        o.text = "Guten Morgen, wie geht es Ihnen heute?"
        let german = CLISelectionFacts(options: o)
        XCTAssertEqual(german.isLanguage("de", deadline: 0), true)
        XCTAssertEqual(german.isLanguage("en", deadline: 0), false)
    }

    func testLocalConditionRunnerVerdicts() {
        let runner = LocalConditionRunner(plugin: id, source: "module.exports = { y: s => true, n: s => false, t: s => { throw 1 }, b: s => 'x' }",
                                          limiter: SPIExecutionLimiter(lookup: { _ in nil }))
        let sel = ConditionSelection(text: "x", length: 1, lines: 1, lang: nil, scripts: [], appBundleID: nil, hasLink: false)
        XCTAssertEqual(runner.evaluate(functions: ["y", "n", "t", "b", "m"], selection: sel, deadline: 0),
                       ["y": .yes, "n": .no, "t": .unknown(.threw), "b": .unknown(.notBoolean), "m": .unknown(.functionMissing)])
        let broken = LocalConditionRunner(plugin: id, source: "module.exports = {", limiter: SPIExecutionLimiter(lookup: { _ in nil }))
        XCTAssertEqual(broken.evaluate(functions: ["y"], selection: sel, deadline: 0), ["y": .unknown(.functionMissing)])
        broken.send(.notification(method: "x", params: nil))
        XCTAssertEqual(broken.evaluate(functions: ["y"], selection: sel, deadline: 0), ["y": .unknown(.functionMissing)])
        XCTAssertEqual(UnknownReason(.timedOut), .timedOut)
    }

    // MARK: run

    func testTranslate() {
        plugin(["actions": [], "services": ["translators": [["id": "t", "title": "T", "languages": ["en", "zh"]]]]],
               code: "module.exports = { services: { translators: { t: (r) => r.text + '→' + r.to } } }")
        XCTAssertEqual(exec(["run", "/work/p", "--translate", "t", "--to", "zh", "--text", "hi"]), .success)
        XCTAssertTrue(output.contains("hi→zh"))
    }

    func testRunTimesOut() {
        plugin(code: "module.exports = { actions: { go: () => new Promise(() => {}) } }")
        XCTAssertEqual(exec(["run", "/work/p", "go", "--text", "x", "--timeout", "1"]), .pluginError)
        XCTAssertTrue(output.contains("no answer within 1 s"))
    }

    func testProcessPluginIsStartedWithItsCommand() {
        sandboxed = false
        let refusing = RefusingLauncher()
        launcherOverride = refusing
        fs.addFile("/work/p/qduo-plugin.json", #"{"id":"com.example.p","name":"P","version":"1.0.0","runtime":"process","command":["./main.py","--serve"],"apiVersion":1,"actions":[{"id":"go","title":"Go"}]}"#)
        fs.addFile("/work/p/main.py", "#!/usr/bin/env python3", mode: 0o755)
        XCTAssertEqual(exec(["run", "/work/p", "go", "--text", "x"]), .environment)
        XCTAssertEqual(refusing.launched, 1)
    }

    func testContextIsMergedAndFiltered() throws {
        plugin(["permissions": ["context": ["richText", "links", "app", "browser", "paths", "screenshot"]]],
               code: "module.exports = { actions: { go: (i) => { const c = Object.assign({}, i); delete c.signal; return JSON.stringify(c) } } }")
        let context = #"{"html":"<b>x</b>","rtf":"r","links":{"inText":["https://a"],"associated":"https://b"},"app":{"bundleID":"a.b","name":"B","windowTitle":"W"},"browser":{"url":"https://c","title":"T"},"paths":["/p"],"screenshot":"AA==","modifiers":["option"],"trigger":"hotkey","locale":"zh-Hans"}"#
        XCTAssertEqual(exec(["run", "/work/p", "go", "--text", "x", "--context", context, "--json"]), .success)
        let outcomeLine = try XCTUnwrap(out.last)
        let text = try XCTUnwrap(JSONValue.parse(Data(outcomeLine.utf8)).objectValue?["result"]?.objectValue?["text"]?.stringValue)
        let input = try JSONValue.parse(Data(text.utf8)).objectValue!
        XCTAssertEqual(input["trigger"], "hotkey")
        XCTAssertEqual(input["locale"], "zh-Hans")
        XCTAssertEqual(input["modifiers"], ["option"])
        XCTAssertEqual(input["app"], ["bundleID": "a.b", "name": "B", "windowTitle": "W"])
        XCTAssertEqual(input["links"], ["inText": ["https://a"], "associated": "https://b"])
        XCTAssertEqual(input["browser"], ["url": "https://c", "title": "T"])
        XCTAssertEqual(input["paths"], ["/p"])
        XCTAssertEqual(input["screenshot"], "AA==")
        XCTAssertEqual(input["html"], "<b>x</b>")
        XCTAssertEqual(input["rtf"], "r")
    }

    func testLiveAIForADevelopmentPlugin() {
        plugin(["permissions": ["ai": true]], code: "module.exports = { actions: { go: async (i, q) => (await q.ai.complete({ text: i.text })).text } }")
        records = .loaded(InstallRecord(sequence: 1, plugins: [id: InstalledPlugin(
            id: id, version: SemanticVersion("1.0.0")!, mode: .development, location: "/work/p", source: .development(path: "/work/p"),
            runtime: .js(main: "main.js"), granted: Permissions(ai: true), pinnedFiles: [:], installedAt: 0)]))
        liveAI = Live()
        XCTAssertEqual(exec(["run", "/work/p", "go", "--text", "q", "--ai-live"]), .success)
        XCTAssertTrue(output.contains("live answer"))
    }

    func testTranscriptShowsTheConversation() {
        plugin(code: "module.exports = { actions: { go: (i, q) => { q.ui.append('step'); q.ui.progress(); q.ui.notify('n'); console.log('hello'); return 'done' } } }")
        XCTAssertEqual(exec(["run", "/work/p", "go", "--text", "x"]), .success)
        XCTAssertTrue(output.contains("→ initialize"), output)
        XCTAssertTrue(output.contains("<main.js,"), "main.js is shown by size only")
        XCTAssertTrue(output.contains("→ action.run"))
        XCTAssertTrue(output.contains("← ui.append"))
        XCTAssertTrue(output.contains("[info] hello"))
        XCTAssertTrue(output.contains(#"result: {"text":"done","type":"text"}"#), output)
    }

    func testTapForwardsEverything() throws {
        final class Inner: ProcessLauncher, RunningProcess {
            var pid: Int32 = 42
            var queuedWriteBytes = 7
            var signals: [ProcessSignal] = []
            var closed = false
            var events: ProcessEvents?
            func launch(_ spec: LaunchSpec, events: ProcessEvents) throws -> RunningProcess { self.events = events; return self }
            func enqueueWrite(_ data: Data) -> Bool { true }
            func closeStdin() { closed = true }
            func send(_ signal: ProcessSignal) { signals.append(signal) }
        }
        final class Events: ProcessEvents {
            var log: [String] = []
            func processWroteStdout(_ data: Data) { log.append("out") }
            func processWroteStderr(_ data: Data) { log.append("err") }
            func processClosedStdout() { log.append("closed") }
            func processExited(_ status: ExitStatus) { log.append("exit") }
        }
        var recorded: [TranscriptEvent] = []
        let inner = Inner()
        let events = Events()
        let tap = try TappingLauncher(inner: inner, record: { recorded.append($0) })
            .launch(LaunchSpec(executable: "/x", arguments: [], environment: [:], workingDirectory: "/"), events: events)
        XCTAssertEqual(tap.pid, 42)
        XCTAssertEqual(tap.queuedWriteBytes, 7)
        tap.send(.kill)
        tap.closeStdin()
        XCTAssertEqual(inner.signals, [.kill])
        XCTAssertTrue(inner.closed)
        inner.events?.processWroteStderr(Data("line one\nhalf".utf8))
        inner.events?.processWroteStdout(RPCMessage.request(id: .number(3), method: "ui.input", params: [:]).encodedLine())
        inner.events?.processClosedStdout()
        inner.events?.processExited(.exited(code: 0))
        XCTAssertEqual(events.log, ["err", "out", "closed", "exit"])
        XCTAssertEqual(recorded, [.stderr("line one"), .received(method: "ui.input", params: [:])])
        TranscriptDelegate(record: { recorded.append($0) }).pluginWasDisabled(id, reason: .crashedRepeatedly)
        XCTAssertEqual(recorded.last, .note("the plugin was switched off (crashedRepeatedly)"))
    }

    func testInProcessHostEndsOnCloseOrSignal() throws {
        final class Events: ProcessEvents {
            var exits: [ExitStatus] = []
            func processWroteStdout(_ data: Data) {}
            func processWroteStderr(_ data: Data) {}
            func processClosedStdout() {}
            func processExited(_ status: ExitStatus) { exits.append(status) }
        }
        let launcher = InProcessHostLauncher(network: NoNetwork(), loop: loop)
        let spec = LaunchSpec(executable: "/h", arguments: [], environment: [:], workingDirectory: "/")
        let a = Events(), b = Events()
        let first = try launcher.launch(spec, events: a)
        XCTAssertEqual(first.queuedWriteBytes, 0)
        first.closeStdin()
        let second = try launcher.launch(spec, events: b)
        second.send(.terminate)
        _ = loop.run(until: { !a.exits.isEmpty && !b.exits.isEmpty }, timeout: 1)
        XCTAssertEqual(a.exits, [.exited(code: 0)])
        XCTAssertEqual(b.exits, [.signaled(signal: SIGTERM)])
        XCTAssertFalse(first.enqueueWrite(Data("x\n".utf8)), "nothing after the end")
        second.send(.kill)
        _ = loop.run(until: { false }, timeout: 0.1)
        XCTAssertEqual(b.exits.count, 1, "ends once")
    }

    func testRedactingEveryKindOfEvent() {
        var r = SecretRedactor()
        r.register("s3cret")
        let events: [TranscriptEvent] = [
            .sent(method: "m", params: ["k": "s3cret"]), .sent(method: "m", params: nil), .answered(method: "m", with: "s3cret"),
            .dropped(method: "m", reason: "s3cret"), .log(level: .info, message: "s3cret"), .stderr("s3cret"), .note("s3cret"),
            .outcome(.finished(.text("s3cret"), panel: PanelSnapshot(markdown: "s3cret", truncated: true))),
            .outcome(.failed(.pluginError(RPCError(code: 1, message: "s3cret", data: ["x": "s3cret"])))),
            .outcome(.failed(.cancelled)), .pending(fetches: 1, timers: 0),
        ]
        for event in events {
            let cleaned = r.redact(event)
            XCTAssertFalse(cleaned.text().contains("s3cret"), "\(event)")
            XCTAssertFalse(String(decoding: cleaned.json.serialized(), as: UTF8.self).contains("s3cret"), "\(event)")
        }
        var shape = SecretRedactor()
        shape.register("text")
        XCTAssertEqual(shape.redact(TranscriptEvent.outcome(.finished(.text("hello"), panel: nil))),
                       .outcome(.finished(.text(#"{"<secret>":"hello","type":"<secret>"}"#), panel: nil)))
    }

    func testEveryFailureDescribes() {
        let failures: [CallFailure] = [.pluginError(RPCError(code: 1, message: "m")), .timedOut(.wallClockLimit), .cancelled,
                                       .processExited(.exited(code: 1), stderrTail: ""), .processExited(.signaled(signal: 9), stderrTail: "tail"),
                                       .couldNotStart(.initializeTimedOut), .busy, .tooManyLongTasks, .pluginDisabled, .pluginNotRegistered,
                                       .notExported("x"), .invalidResult(.unknownType("v")), .memoryLimit(9), .protocolViolation("p"), .pluginRemoved]
        XCTAssertEqual(Set(failures.map(TranscriptEvent.describe)).count, failures.count)
        XCTAssertEqual(TranscriptEvent.received(method: "m", params: nil).json.objectValue?["params"], .null)
    }

    func testScriptedServicesOddCorners() {
        var o = RunOptions(folder: "/p", mode: .action("go"), text: "t")
        o.aiReplies = ["a"]
        var events: [TranscriptEvent] = []
        let s = ScriptedServices(options: o, secrets: [:], liveAI: Live(), record: { events.append($0) })
        let req = AIRequest(system: nil, messages: [.init(role: .user, content: "q")], model: .default)
        var answer: String?
        let c = s.runAI(req, stream: true, for: CallID("c"), onCumulative: { _ in }) { answer = try? $0.get().text }
        c.cancel()
        XCTAssertEqual(answer, "live answer")
        s.showProgress(CallID("c"), message: nil, fraction: nil)
        s.notify(CallID("c"), title: "t", body: "b")
        s.perform(.openURL(URL(string: "https://a")!, inPreview: true), for: CallID("c")) { _ in }
        s.perform(.quickLook(path: "/a"), for: CallID("c")) { _ in }
        s.perform(.revealInFinder(path: "/a"), for: CallID("c")) { _ in }
        s.perform(.speak("x"), for: CallID("c")) { _ in }
        var sizes: [String: Int]?
        let storage = s.storage(id)
        storage.set("k", "v") { _ in }
        storage.storedSizes { sizes = $0 }
        XCTAssertEqual(sizes, ["k": 3])
        let failing = ScriptedServices(options: o, secrets: [:], liveAI: FailingLive(), record: { events.append($0) })
        var failed = false
        _ = failing.runAI(req, stream: false, for: CallID("c"), onCumulative: { _ in }) { if case .failure = $0 { failed = true } }
        XCTAssertTrue(failed)
    }

    final class FailingLive: LiveAIProvider {
        func run(_ request: AIRequest, stream: Bool, onCumulative: @escaping (String) -> Void,
                 reply: @escaping (Result<AIAnswer, RPCError>) -> Void) -> Cancellable {
            reply(.failure(RPCError(code: -32603, message: "down")))
            return NothingToCancel()
        }
    }

    // MARK: validate

    func testValidateVariants() {
        XCTAssertEqual(exec(["validate", "/work/none"]), .validationFailed)
        XCTAssertTrue(output.contains("qduo-plugin.json was not found"))

        plugin(["actions": [["id": "go", "title": "Go", "icon": "icon.png"]], "conditions": "c.js",
                "services": ["translators": [["id": "t", "title": "T", "languages": ["en"]]]]],
               files: ["icon.png": "not a png", "c.js": "module.exports = {}"])
        XCTAssertEqual(exec(["validate", "/work/p"]), .validationFailed)
        XCTAssertTrue(output.contains("icon \"icon.png\" cannot be used"), output)

        out = []
        fs.addFile("/work/p/icon.png", makePNG(16))
        fs.addFile("/work/p/c.js", String(repeating: "x", count: PluginLimits.maxConditionsFileBytes + 1))
        XCTAssertEqual(exec(["validate", "/work/p"]), .validationFailed)
        XCTAssertTrue(output.contains("larger than"), output)

        out = []
        fs.addFile("/work/p/c.js", "module.exports = { known: s => true }")
        fs.addFile("/work/p/qduo-plugin.json", JSONValue.object([
            "id": "com.example.p", "name": "P", "version": "1.0.0", "runtime": "js", "main": "main.js", "apiVersion": 1,
            "conditions": "c.js", "actions": [["id": "go", "title": "Go", "when": ["js": "unknown"],
                                                "suggest": ["rule": ["js": "known"]], "takes": "json"]],
            "services": ["translators": [["id": "t", "title": "T", "languages": ["en"]]]]]).serialized())
        XCTAssertEqual(exec(["validate", "/work/p"]), .validationFailed)
        XCTAssertTrue(output.contains("no function \"unknown\""), output)
        // A plugin's function is not run to recommend, whether it exists or not.
        XCTAssertTrue(output.contains("actions[0].suggest.rule.js"), output)
        XCTAssertTrue(output.contains("actions[0].takes"), output)
        XCTAssertTrue(output.contains("translator \"t\""), output)
    }

    func makePNG(_ edge: UInt32) -> Data {
        var d = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52])
        d += withUnsafeBytes(of: edge.bigEndian) { Data($0) } + withUnsafeBytes(of: edge.bigEndian) { Data($0) }
        return d + Data([8, 6, 0, 0, 0, 0, 0, 0, 0])
    }

    func testValidateOkAndJSON() throws {
        plugin()
        XCTAssertEqual(exec(["validate", "/work/p"]), .success)
        XCTAssertTrue(output.contains("ok: com.example.p 1.0.0"))
        out = []
        XCTAssertEqual(exec(["validate", "/work/p", "--json"]), .success)
        XCTAssertEqual(try JSONValue.parse(Data(output.utf8)).objectValue?["plugin"], ["id": "com.example.p", "version": "1.0.0"])
    }

    func testSymlinkedMainAndNonUTF8Main() {
        plugin()
        fs.addFile("/secrets/x.js", "module.exports = {}")
        fs.addSymlink("/work/p/main.js", to: "/secrets/x.js")
        XCTAssertEqual(exec(["validate", "/work/p"]), .validationFailed)
        XCTAssertTrue(output.contains("must be a relative path inside the plugin folder"), output)
        out = []
        fs.addFile("/work/p/main.js", Data([0xFF, 0xFE]))
        XCTAssertEqual(exec(["validate", "/work/p"]), .validationFailed)
        XCTAssertTrue(output.contains("not UTF-8"), output)
    }

    func testValidateWithTheRealHostPath() {
        sandboxed = false       // the "real" launcher is the in-process host here
        plugin(code: "fetch('https://a.com').catch(() => {}); module.exports = { actions: { go: () => 'x' } }")
        XCTAssertEqual(exec(["validate", "/work/p"]), .success)
        XCTAssertTrue(output.contains("only work during a call"), output)
        out = []
        plugin(code: "module.exports = { actions: { go: ( } }")
        XCTAssertEqual(exec(["validate", "/work/p"]), .validationFailed)
        XCTAssertTrue(output.contains("SyntaxError"), output)
    }

    func testExportProbeFailures() {
        sandboxed = false
        plugin()
        launcherOverride = ScriptedLauncher(.exitAtOnce, loop: loop)
        XCTAssertEqual(exec(["validate", "/work/p"]), .validationFailed)
        XCTAssertTrue(output.contains("ended before answering"), output)
        out = []
        launcherOverride = ScriptedLauncher(.silent, loop: loop)
        XCTAssertEqual(exec(["validate", "/work/p"]), .validationFailed)
        XCTAssertTrue(output.contains("did not finish loading"), output)
        out = []
        launcherOverride = ScriptedLauncher(.oddReply, loop: loop)
        XCTAssertEqual(exec(["validate", "/work/p"]), .validationFailed)
        XCTAssertTrue(output.contains("must be"), output)
        ExportProbe.Sink().processWroteStderr(Data())
        ExportProbe.Sink().processClosedStdout()
    }

    func testRequiredToolsAreLookedFor() {
        sandboxed = false
        fs.addFile("/work/p/qduo-plugin.json", #"{"id":"com.example.p","name":"P","version":"1.0.0","runtime":"process","command":["./main.py"],"requires":["python3","no-such-tool"],"apiVersion":1,"actions":[{"id":"go","title":"Go"}]}"#)
        fs.addFile("/work/p/main.py", "#!/usr/bin/env python3", mode: 0o755)
        XCTAssertEqual(exec(["validate", "/work/p"]), .validationFailed)
        XCTAssertTrue(output.contains("\"no-such-tool\" was not found"), output)
        XCTAssertFalse(output.contains("\"python3\" was not found"), output)
    }

    func testMissingMainWithAValidManifest() {
        plugin()
        try? fs.removeItem("/work/p/main.js")
        XCTAssertEqual(exec(["validate", "/work/p"]), .validationFailed)
        XCTAssertTrue(output.contains("file \"main.js\" does not exist"), output)
    }

    func testAContextWithMissingParts() {
        plugin(["permissions": ["context": ["links", "app", "browser"]]],
               code: "module.exports = { actions: { go: (i) => JSON.stringify([i.links, i.app, i.browser]) } }")
        XCTAssertEqual(exec(["run", "/work/p", "go", "--text", "x", "--context", #"{"links":{},"app":{},"browser":{}}"#]), .success)
        XCTAssertTrue(output.contains(#"[{\"inText\":[]},{\"bundleID\":\"\",\"name\":\"\"},{\"url\":\"\"}]"#), output)
        var notes: [TranscriptEvent] = []
        TranscriptDelegate(record: { notes.append($0) }).plugin(id, protocolProblem: "odd")
        XCTAssertEqual(notes, [.note("protocol problem: odd")])
    }

    func testWhenWithASlowRegex() {
        WhenReport.leafBudget = 0.01
        defer { WhenReport.leafBudget = 1 }
        plugin(["actions": [["id": "go", "title": "Go", "when": ["regex": "^(a+)+$"]]]])
        XCTAssertEqual(exec(["run", "/work/p", "go", "--when", "--text", String(repeating: "a", count: 30) + "b"]), .success)
        XCTAssertTrue(output.contains("ran out of time"), output)
    }

    func testRawReferencedFiles() {
        XCTAssertEqual(FolderCheck.rawReferencedFiles(Data("[]".utf8)), [])
        let doc: JSONValue = ["main": "./m.js", "command": ["../x"], "conditions": "c.js",
                              "actions": [["icon": "symbol:x"], ["icon": "i.png"], ["title": "no icon"]]]
        XCTAssertEqual(FolderCheck.rawReferencedFiles(doc.serialized()), ["m.js", "c.js", "i.png"])
    }

    // MARK: other commands

    func testNewVariants() {
        XCTAssertEqual(exec(["new", "com.example.ts", "--typescript", "--json"]), .success)
        XCTAssertNotNil(fs.text("/work/com.example.ts/src/main.ts"))
        XCTAssertNotNil(fs.text("/work/com.example.ts/tsconfig.json"))
        XCTAssertTrue(output.contains(#"{"created":"/work/com.example.ts"}"#))
        fs.failWrites = ["/work/fail/README.md"]
        XCTAssertEqual(exec(["new", "com.example.fail", "--dir", "fail"]), .environment)
    }

    func testListAndLogs() {
        sandboxed = false
        XCTAssertEqual(exec(["list"]), .success)
        XCTAssertTrue(output.contains("a.b 1.0.0 installed ready"))
        app.listing = .failure(.unreachable)
        XCTAssertEqual(exec(["list"]), .environment)
        XCTAssertEqual(exec(["logs", "not-an-id"]), .usage, "no log path for it")
        app.logs = ["a.b": "/logs/a.log"]
        fs.addFile("/logs/a.log", "first\n")
        loop.schedule(after: 1) { [unowned self] in self.fs.addFile("/logs/a.log", "first\nsecond\n") }
        out = []
        XCTAssertEqual(exec(["logs", "a.b", "--follow"]), .success)
        XCTAssertEqual(out, ["first\n", "second\n"])
    }

    func testPackVariants() throws {
        sandboxed = false
        XCTAssertEqual(exec(["pack", "/work/none"]), .validationFailed)
        fs.addFile("/work/q/qduo-plugin.json", "{}")
        XCTAssertEqual(exec(["pack", "/work/q", "--json"]), .validationFailed)
        fs.addFile("/work/p/qduo-plugin.json", #"{"id":"com.example.p","name":"P","version":"1.0.0","runtime":"process","command":["./main.py"],"apiVersion":1,"actions":[{"id":"go","title":"Go"}]}"#)
        fs.addFile("/work/p/main.py", "#!/usr/bin/env python3", mode: 0o755)
        out = []
        XCTAssertEqual(exec(["pack", "/work/p", "--json"]), .success)
        XCTAssertTrue(output.contains(#""packed":"/work/com.example.p-1.0.0.qduoplugin""#), output)
        let zip = try ZipArchive(data: fs.contents(of: "/work/com.example.p-1.0.0.qduoplugin"))
        XCTAssertEqual(ZipArchive.extractedMode(for: zip.entries.first { $0.path == "main.py" }!), 0o755)
        fs.failWrites = ["/work/x.qduoplugin"]
        XCTAssertEqual(exec(["pack", "/work/p", "--output", "x.qduoplugin"]), .environment)
    }

    func testPathsFromTheCommandLine() {
        let session = Session(env: environment(), json: false, configPath: nil, out: { _ in }, err: { _ in })
        XCTAssertEqual(session.absolute("p"), "/work/p")
        XCTAssertEqual(session.absolute("/abs"), "/abs")
        XCTAssertTrue(session.absolute("~/x").hasPrefix("/"))
        XCTAssertFalse(session.absolute("~/x").contains("~"))
    }

    func testMoreUsageErrors() {
        for bad in [["--config"], ["new", "a.b", "--dir"], ["run", "./p", "go", "--text", "a", "--data", "{"],
                    ["run", "./p", "go", "--text", "a", "--timeout", "-1"], ["run", "./p", "--translate", "t"]] {
            guard case .failure = PluginCommand.parse(bad) else { return XCTFail("\(bad)") }
        }
        XCTAssertEqual(exec(["run", "/work/p", "go", "--text", "a", "--fake-secret", "=x"]), .usage)
    }
}
