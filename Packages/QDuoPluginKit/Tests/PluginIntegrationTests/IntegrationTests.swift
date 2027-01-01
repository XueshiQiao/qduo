import XCTest
import ApplicationServices
import PluginModel
import PluginProtocol
import PluginSupervisor
import PluginStore
import PluginJSRuntime
import Conditions
import HostAdapters
@testable import AppAdapters

/// Collects a process's events.
final class Sink: ProcessEvents {
    let lock = NSLock()
    var stdout = Data()
    var stderr = Data()
    var stdoutClosed = false
    var exit: ExitStatus?
    let exited: XCTestExpectation
    init(_ exited: XCTestExpectation) { self.exited = exited }
    func processWroteStdout(_ data: Data) { lock.lock(); stdout.append(data); lock.unlock() }
    func processWroteStderr(_ data: Data) { lock.lock(); stderr.append(data); lock.unlock() }
    func processClosedStdout() { lock.lock(); stdoutClosed = true; lock.unlock() }
    func processExited(_ status: ExitStatus) { lock.lock(); exit = status; lock.unlock(); exited.fulfill() }
    var text: String { lock.lock(); defer { lock.unlock() }; return String(decoding: stdout, as: UTF8.self) }
}

final class SpawnIntegrationTests: XCTestCase {

    let queue = DispatchQueue(label: "test.supervisor")
    lazy var launcher = PosixSpawnLauncher(queue: queue)

    func spawn(_ script: String, env: [String: String] = ["PATH": "/usr/bin:/bin"], cwd: String = "/",
               disclaim: Bool = true) throws -> (RunningProcess, Sink) {
        let sink = Sink(expectation(description: "exit"))
        let p = try launcher.launch(LaunchSpec(executable: "/bin/sh", arguments: ["-c", script], environment: env,
                                               workingDirectory: cwd, disclaimResponsibility: disclaim), events: sink)
        return (p, sink)
    }

    func testOutputInputAndExitCode() throws {
        let (p, sink) = try spawn("echo hi; read x; echo \"got $x\"; echo oops 1>&2; exit 3")
        XCTAssertTrue(p.enqueueWrite(Data("abc\n".utf8)))
        p.closeStdin()
        XCTAssertFalse(p.enqueueWrite(Data("late".utf8)), "nothing after closing")
        wait(for: [sink.exited], timeout: 10)
        XCTAssertEqual(sink.text, "hi\ngot abc\n")
        XCTAssertEqual(String(decoding: sink.stderr, as: UTF8.self), "oops\n")
        XCTAssertEqual(sink.exit, .exited(code: 3))
        XCTAssertTrue(sink.stdoutClosed)
        XCTAssertEqual(p.queuedWriteBytes, 0)
    }

    func testOnlyTheGivenEnvironmentAndTheWorkingDirectory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("qduo-it-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let (_, sink) = try spawn("/usr/bin/env | sort; pwd -P", env: ["PATH": "/usr/bin:/bin", "ONLY": "this"], cwd: dir.path)
        wait(for: [sink.exited], timeout: 10)
        let lines = sink.text.split(separator: "\n").map(String.init)
        XCTAssertTrue(lines.contains("ONLY=this"))
        XCTAssertFalse(lines.contains { $0.hasPrefix("HOME=") }, "nothing inherited from the test process")
        XCTAssertEqual(lines.last, LocalFileSystem().resolvingSymlinks(dir.path))
    }

    func testTerminateEndsTheWholeGroup() throws {
        let (p, sink) = try spawn("sleep 30 & echo $!; wait")
        let deadline = Date().addingTimeInterval(5)
        while sink.text.isEmpty && Date() < deadline { usleep(10_000) }
        let child = Int32(sink.text.trimmingCharacters(in: .whitespacesAndNewlines))!
        p.send(.terminate)
        wait(for: [sink.exited], timeout: 10)
        XCTAssertEqual(sink.exit, .signaled(signal: SIGTERM))
        var gone = false
        for _ in 0..<100 where !gone { gone = kill(child, 0) != 0; usleep(10_000) }
        XCTAssertTrue(gone, "the grandchild in the same process group is ended too")
    }

    func testSpawnFailure() {
        XCTAssertThrowsError(try launcher.launch(LaunchSpec(executable: "/nonexistent/tool", arguments: [], environment: [:],
                                                            workingDirectory: "/"), events: Sink(XCTestExpectation()))) {
            guard case LaunchError.spawnFailed = $0 else { return XCTFail("\($0)") }
        }
    }

    func testProcessFacts() {
        let me = getpid()
        XCTAssertGreaterThan(RusageMemoryProbe().footprint(of: me) ?? 0, 0)
        XCTAssertNil(RusageMemoryProbe().footprint(of: 999_999))
        let start = PosixSpawnLauncher.startTime(of: me)
        XCTAssertNotNil(start)
        XCTAssertLessThan(start!, Date().timeIntervalSince1970)
        XCTAssertNil(PosixSpawnLauncher.startTime(of: 999_999))
    }
}

/// The real hosts, started the way QDuo starts them.
final class HostIntegrationTests: XCTestCase {

    let queue = DispatchQueue(label: "test.supervisor")
    lazy var launcher = PosixSpawnLauncher(queue: queue)

    func binary(_ name: String) throws -> String {
        let dir = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
        let path = dir.appendingPathComponent(name).path
        guard FileManager.default.isExecutableFile(atPath: path) else { throw XCTSkip("\(name) is not built; run swift build first") }
        return path
    }

    func lines(_ sink: Sink) -> [RPCMessage] {
        sink.text.split(separator: "\n").compactMap { if case .message(let m) = RPCMessage.decode(Data($0.utf8)) { return m } else { return nil } }
    }

    func waitFor(_ sink: Sink, _ condition: ([RPCMessage]) -> Bool) {
        let deadline = Date().addingTimeInterval(10)
        while !condition(lines(sink)) && Date() < deadline { usleep(10_000) }
    }

    /// Disclaimed, the host does not inherit this process's Accessibility or
    /// Screen Recording permission, passes its start-up check and runs a plugin.
    func testDisclaimedPluginHostRunsAPlugin() throws {
        let sink = Sink(expectation(description: "exit"))
        let p = try launcher.launch(LaunchSpec(executable: try binary("QDuoPluginHost"), arguments: [], environment: [:],
                                               workingDirectory: "/"), events: sink)
        let source = """
        module.exports = { actions: { go: async (input, qduo) => {
          qduo.ui.append('working')
          const d = new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode('abc')))
          return input.text.toUpperCase() + ' ' + Array.from(d.slice(0, 2)).map(x => x.toString(16)).join('')
        } } }
        """
        let initialize = InitializeParams(apiVersion: 1, qduoVersion: "26.12.40", locale: "en", pluginID: PluginID(unchecked: "com.example.it"),
                                          pluginVersion: "1.0.0", grants: .none, preferences: [:], source: source)
        _ = p.enqueueWrite(RPCMessage.request(id: .number(1), method: Method.initialize, params: initialize.json).encodedLine())
        let ctx = PluginContext(text: "hello", trigger: .cli, locale: "en")
        _ = p.enqueueWrite(RPCMessage.request(id: .number(2), method: Method.actionRun,
                                              params: ActionRunParams(call: CallID("c1"), action: "go", context: ctx, data: nil).json).encodedLine())
        waitFor(sink) { $0.contains { if case .response(.number(2), _) = $0 { return true }; return false } }
        let messages = lines(sink)
        XCTAssertTrue(messages.contains(.notification(method: "ui.append", params: ["call": "c1", "text": "working"])), "\(messages)")
        XCTAssertTrue(messages.contains(.response(id: .number(2), result: ["type": "text", "text": "HELLO ba78"])), "\(messages)")
        p.closeStdin()
        wait(for: [sink.exited], timeout: 10)
        XCTAssertEqual(sink.exit, .exited(code: 0), "EOF on stdin ends the host")
    }

    /// Without disclaim the host inherits this process's permissions; when this
    /// process has Accessibility, the host must refuse to run.
    func testUndisclaimedHostRefusesWhenItInheritsPermissions() throws {
        guard AXIsProcessTrusted() else { throw XCTSkip("this test process has no Accessibility permission to inherit") }
        let sink = Sink(expectation(description: "exit"))
        _ = try launcher.launch(LaunchSpec(executable: try binary("QDuoPluginHost"), arguments: [], environment: [:],
                                           workingDirectory: "/", disclaimResponsibility: false), events: sink)
        wait(for: [sink.exited], timeout: 10)
        XCTAssertEqual(sink.exit, .exited(code: 78))
    }

    func testConditionHostThroughTheClient() throws {
        let path = try binary("QDuoConditionHost")
        let clientQueue = DispatchQueue(label: "test.conditions")
        let clock = DispatchSupervisorClock(queue: clientQueue)
        var logs: [String] = []
        let client = clientQueue.sync {
            ConditionHostClient(launcher: PosixSpawnLauncher(queue: clientQueue), clock: clock, scheduler: clock,
                                memory: RusageMemoryProbe(), launch: LaunchSpec(executable: path, arguments: [], environment: [:], workingDirectory: "/"),
                                log: { logs.append($0) })
        }
        let plugin = PluginID(unchecked: "com.example.it")
        let loaded = expectation(description: "loaded")
        clientQueue.async {
            client.start()
            client.load(plugin, source: "module.exports = { issue: s => /^[A-Z]+-\\d+$/.test(s.text), spin: s => { while (true) {} } }") { result in
                XCTAssertEqual(try? result.get(), ["issue", "spin"])
                loaded.fulfill()
            }
        }
        wait(for: [loaded], timeout: 10)
        let runner = BlockingConditionRunner(client: client, plugin: plugin, clientQueue: clientQueue, timeLimit: 0.01)
        let sel = ConditionSelection(text: "QDUO-12", length: 7, lines: 1, lang: "en", scripts: [.latin], appBundleID: nil, hasLink: false)
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        XCTAssertEqual(runner.evaluate(functions: ["issue"], selection: sel, deadline: deadline), ["issue": .yes])
        let spin = runner.evaluate(functions: ["spin"], selection: sel, deadline: ProcessInfo.processInfo.systemUptime + 2)
        XCTAssertEqual(spin, ["spin": .unknown(.timedOut)])
        let stopped = expectation(description: "stopped")
        clientQueue.async { client.stop { stopped.fulfill() } }
        wait(for: [stopped], timeout: 10)
        _ = logs
    }

    func testBlockingRunnerGivesUpAtTheDeadline() {
        let clientQueue = DispatchQueue(label: "test.conditions.idle")
        let clock = DispatchSupervisorClock(queue: clientQueue)
        let client = ConditionHostClient(launcher: PosixSpawnLauncher(queue: clientQueue), clock: clock, scheduler: clock,
                                         memory: RusageMemoryProbe(), launch: LaunchSpec(executable: "/bin/cat", arguments: [], environment: [:], workingDirectory: "/"),
                                         log: { _ in })
        let runner = BlockingConditionRunner(client: client, plugin: PluginID(unchecked: "a.b"), clientQueue: clientQueue, timeLimit: 0.01)
        let sel = ConditionSelection(text: "x", length: 1, lines: 1, lang: nil, scripts: [], appBundleID: nil, hasLink: false)
        XCTAssertEqual(runner.evaluate(functions: ["f"], selection: sel, deadline: ProcessInfo.processInfo.systemUptime + 1),
                       ["f": .unknown(.hostUnavailable)], "not started: answered at once")
        clientQueue.sync { }   // let the client queue settle
        let blocked = DispatchSemaphore(value: 0)
        clientQueue.async { blocked.wait() }       // a busy client queue
        XCTAssertEqual(runner.evaluate(functions: ["f"], selection: sel, deadline: ProcessInfo.processInfo.systemUptime + 0.05),
                       ["f": .unknown(.timedOut)])
        blocked.signal()
    }
}

final class FileSystemIntegrationTests: XCTestCase {

    var root: String!
    let fs = LocalFileSystem()

    override func setUpWithError() throws {
        root = fs.resolvingSymlinks(FileManager.default.temporaryDirectory.appendingPathComponent("qduo-fs-\(UUID().uuidString)").path)
        try fs.createDirectory(root + "/a/b")
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: root) }

    func testWalkingSizesAndTypes() throws {
        try fs.write(Data("12345".utf8), to: root + "/a/b/f.txt")
        try fs.write(Data("x".utf8), to: root + "/top.js")
        try FileManager.default.createSymbolicLink(atPath: root + "/a/link", withDestinationPath: "/usr/bin")
        let entries = try fs.entries(in: root)
        XCTAssertEqual(entries.map(\.relativePath), ["a", "a/b", "a/b/f.txt", "a/link", "top.js"], "a linked folder is not entered")
        XCTAssertEqual(entries.first { $0.relativePath == "a/link" }?.type, .symlink)
        XCTAssertEqual(entries.first { $0.relativePath == "a/b/f.txt" }?.size, 5)
        XCTAssertEqual(try fs.size(of: root + "/a/b/f.txt"), 5)
        XCTAssertEqual(fs.itemType(at: root + "/a"), .directory)
        XCTAssertNil(fs.itemType(at: root + "/none"))
        XCTAssertThrowsError(try fs.entries(in: root + "/top.js"))
        XCTAssertThrowsError(try fs.contents(of: root + "/none"))
        XCTAssertThrowsError(try fs.size(of: root + "/none"))
    }

    func testMoveRefusesToReplace() throws {
        try fs.write(Data("1".utf8), to: root + "/one")
        try fs.write(Data("2".utf8), to: root + "/two")
        XCTAssertThrowsError(try fs.moveItem(from: root + "/one", to: root + "/two"))
        try fs.moveItem(from: root + "/one", to: root + "/three")
        XCTAssertEqual(try fs.contents(of: root + "/three"), Data("1".utf8))
    }

    func testCopyKeepsModeAndQuarantine() throws {
        try fs.write(Data("#!/bin/sh".utf8), to: root + "/a/run.sh")
        try fs.setPermissions(root + "/a/run.sh", posix: 0o755)
        let q = Data("0081;00000000;Test;".utf8)
        try fs.setQuarantine(q, on: root + "/a/run.sh")
        try fs.copyItem(from: root + "/a", to: root + "/copy")
        XCTAssertTrue(fs.isExecutable(root + "/copy/run.sh"))
        XCTAssertEqual(fs.quarantine(of: root + "/copy/run.sh"), q)
        XCTAssertFalse(fs.isExecutable(root + "/copy"), "a folder is not an executable")
        XCTAssertNil(fs.quarantine(of: root + "/copy"))
        try fs.removeItem(root + "/copy")
        XCTAssertNil(fs.itemType(at: root + "/copy"))
    }

    func testResolvingPathsThatDoNotExistYet() throws {
        try FileManager.default.createSymbolicLink(atPath: root + "/ln", withDestinationPath: root + "/a")
        XCTAssertEqual(fs.resolvingSymlinks(root + "/ln/b/new/file"), root + "/a/b/new/file")
    }
}

final class LoopAndWatchdogIntegrationTests: XCTestCase {

    func testThreadRunLoop() {
        let loop = ThreadRunLoop()
        var order: [Int] = []
        loop.async(after: 0.05) { order.append(2) }
        loop.async { order.append(1) }
        let cancelled = loop.async(after: 0.01) { order.append(99) }
        cancelled.cancel()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.02) { loop.async { order.append(3) } }
        XCTAssertTrue(loop.run(until: { order.count == 3 }, timeout: 5))
        XCTAssertEqual(order.sorted(), [1, 2, 3])
        XCTAssertFalse(loop.run(until: { false }, timeout: 0.05))
    }

    func testWatchdogThatIsDisarmedInTime() {
        let dog = ProcessWatchdog(exitCode: 99)
        dog.arm(timeout: 0.2)
        dog.pet()
        dog.disarm()
        usleep(300_000)        // still alive: it was disarmed
    }

    func testLoginShellPath() {
        let done = expectation(description: "path")
        LoginShellRunner.path(shell: "/bin/sh") { path in
            XCTAssertTrue(path?.contains("/usr/bin") ?? false)
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        let failed = expectation(description: "no shell")
        LoginShellRunner.path(shell: "/nonexistent/shell") { XCTAssertNil($0); failed.fulfill() }
        wait(for: [failed], timeout: 10)
    }
}

/// The scheduler driving the real JS host with real time: the whole path a
/// click takes, minus the app.
final class SupervisorIntegrationTests: XCTestCase {

    final class Services: HostServices {
        var panels: [PanelSnapshot] = []
        func showPanel(_ call: CallID, _ snapshot: PanelSnapshot) { panels.append(snapshot) }
        func showProgress(_ call: CallID, message: String?, fraction: Double?) {}
        func addButton(_ call: CallID, title: String, action: String, data: JSONValue?) {}
        func notify(_ call: CallID, title: String, body: String?) {}
        func choose(_ call: CallID, title: String?, items: [ChooseItem], multiple: Bool, reply: @escaping (Result<[JSONValue], RPCError>) -> Void) {}
        func input(_ call: CallID, title: String?, placeholder: String?, multiline: Bool, menus: [InputMenu], reply: @escaping (Result<InputAnswer, RPCError>) -> Void) {}
        func perform(_ effect: Effect, for call: CallID, reply: @escaping (Result<Void, RPCError>) -> Void) { reply(.success(())) }
        func runAI(_ request: AIRequest, stream: Bool, for call: CallID, onCumulative: @escaping (String) -> Void,
                   reply: @escaping (Result<AIAnswer, RPCError>) -> Void) -> Cancellable {
            reply(.success(AIAnswer(text: "ai:" + (request.messages.last?.content ?? ""), model: "test/model")))
            return DispatchWorkItemCancellable()
        }
        func storage(_ plugin: PluginID) -> PluginStorage { fatalError("not used") }
        func secret(_ plugin: PluginID, id: String, reply: @escaping (Result<String?, RPCError>) -> Void) { reply(.success(nil)) }
    }
    final class DispatchWorkItemCancellable: Cancellable { func cancel() {} }

    func testAClickThroughTheRealHost() throws {
        let dir = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
        let host = dir.appendingPathComponent("QDuoPluginHost").path
        guard FileManager.default.isExecutableFile(atPath: host) else { throw XCTSkip("QDuoPluginHost is not built") }
        let queue = DispatchQueue(label: "test.supervisor")
        let clock = DispatchSupervisorClock(queue: queue)
        let services = Services()
        let supervisor = queue.sync {
            PluginSupervisor(launcher: PosixSpawnLauncher(queue: queue), clock: clock, scheduler: clock, memory: RusageMemoryProbe(),
                             services: services, delegate: nil,
                             configuration: SupervisorConfiguration(qduoVersion: "26.12.40", locale: "en", ownURLSchemes: ["qduo"]))
        }
        let doc: JSONValue = ["id": "com.example.it", "name": "IT", "version": "1.0.0", "runtime": "js", "main": "main.js",
                              "apiVersion": 1, "permissions": ["ai": true], "actions": [["id": "go", "title": "Go"]]]
        let manifest = try XCTUnwrap(ManifestReader(qduoVersion: SemanticVersion("26.12.40")!, ownURLSchemes: []).read(doc).manifest)
        let source = """
        module.exports = { actions: { go: async (input, qduo) => {
          qduo.ui.set('# thinking')
          const a = await qduo.ai.complete({ text: input.text })
          return a.text + ' via ' + a.model
        } } }
        """
        let done = expectation(description: "outcome")
        var outcome: CallOutcome?
        queue.async {
            supervisor.register(RegisteredPlugin(manifest: manifest, grants: manifest.permissions,
                                                 launch: LaunchSpec(executable: host, arguments: [], environment: [:], workingDirectory: "/"),
                                                 source: source, preferences: [:], isJSHost: true))
            supervisor.runAction(manifest.id, action: "go", context: PluginContext(text: "hello", trigger: .selection, locale: "en"),
                                 data: nil) { outcome = $0; done.fulfill() }
        }
        wait(for: [done], timeout: 15)
        XCTAssertEqual(outcome, .finished(.text("ai:hello via test/model"), panel: PanelSnapshot(markdown: "# thinking", truncated: false)))
        let stopped = expectation(description: "stopped")
        queue.async { supervisor.stopAll { stopped.fulfill() } }
        wait(for: [stopped], timeout: 15)
    }
}
