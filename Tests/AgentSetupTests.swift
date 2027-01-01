import XCTest

// MARK: - The checks on a config file

final class ConfigValidatorTests: XCTestCase {

    private func report(_ json: String, env: ValidationEnvironment = .fileOnly) -> ConfigValidator.Report {
        ConfigValidator.validate(data: Data(json.utf8), env: env)
    }

    private func paths(_ issues: [ConfigIssue]) -> [String] { issues.map(\.path) }

    /// Every action the app itself can write — the seed and every template —
    /// passes with no error and no warning. This is what catches the schema
    /// falling behind the app: a key the app writes that the schema does not
    /// list (`schemaVersion` was one) turns into a warning on every action.
    func testWhatTheAppWritesPassesCleanly() throws {
        var actions = DefaultActions.seed()
        for section in ActionTemplates.sections() { actions += section.actions }
        // Templates leave some fields for the user to fill in; fill them the way
        // the editor makes the user do before saving.
        actions = actions.map { action in
            var a = action
            if a.kind == .shortcut { a.shortcut = "Make Note" }
            if a.kind == .systemTranslate, a.targetLanguage == nil { a.targetLanguage = "zh" }
            return a
        }
        let encoded = try JSONEncoder().encode(actions)
        let list = try JSONDecoder().decode(JSONValue.self, from: encoded)
        let document: JSONValue = .object([
            "version": 1,
            "popup": .object(["enabled": true, "style": "liquidGlass", "hotKey": "opt+opt", "hotKeyEnabled": true]),
            "ocr": .object(["enabled": true, "hotKey": "shift+cmd+s"]),
            "models": .object(["provider": "deepseek", "model": "deepseek-chat", "thinking": "none"]),
            "actions": list,
        ])
        let result = ConfigValidator.validate(document: document)
        XCTAssertEqual(result.errors, [], "the app's own actions must not be errors")
        XCTAssertEqual(result.warnings, [], "the app's own actions must not be warnings")
    }

    func testBrokenJSONSaysWhere() {
        let r = report("{ \"popup\": { \"style\": \"capsule\", } ")
        XCTAssertEqual(r.errors.count, 1)
        XCTAssertTrue(r.errors[0].message.contains("not valid JSON"))
        XCTAssertFalse(report("[1, 2]").passes(strict: false), "the top level must be an object")
    }

    func testSchemaViolations() {
        let r = report("""
        { "popup": { "style": "bubble", "resultFontSize": 40, "simulateCopy": "yes" },
          "general": { "language": null },
          "actions": [ { "id": "a", "title": "T" } ] }
        """)
        let errors = paths(r.errors)
        XCTAssertTrue(errors.contains("popup.style"), "not an allowed value")
        XCTAssertTrue(errors.contains("popup.resultFontSize"), "above the maximum")
        XCTAssertTrue(errors.contains("popup.simulateCopy"), "wrong type")
        XCTAssertTrue(errors.contains("actions[0]"), "kind is required")
        XCTAssertFalse(errors.contains("general.language"), "null is allowed there")
    }

    func testATypoIsAWarningWithASuggestion() throws {
        let r = report(#"{ "popup": { "hotkey": "opt+x" } }"#)
        XCTAssertTrue(r.errors.isEmpty)
        let warning = try XCTUnwrap(r.warnings.first { $0.path == "popup.hotkey" })
        XCTAssertTrue(warning.message.contains("\"hotKey\""), warning.message)
        XCTAssertTrue(r.passes(strict: false))
        XCTAssertFalse(r.passes(strict: true))
    }

    func testActionsInsideGroupsAreCheckedAgainstTheSameDefinition() {
        let r = report("""
        { "actions": [ { "id": "g", "title": "G", "kind": "group",
                         "children": [ { "id": "c", "title": "C", "kind": "teleport" } ] } ] }
        """)
        XCTAssertTrue(paths(r.errors).contains("actions[0].children[0].kind"))
    }

    func testIdsAndURLNamesMustBeUnique() {
        let r = report("""
        { "actions": [ { "id": "x", "title": "A", "kind": "copy", "urlName": "go" },
                       { "id": "g", "title": "G", "kind": "group",
                         "children": [ { "id": "x", "title": "B", "kind": "copy", "urlName": "go" } ] } ] }
        """)
        XCTAssertTrue(paths(r.errors).contains("actions[1].children[0].id"))
        XCTAssertTrue(paths(r.errors).contains("actions[1].children[0].urlName"))
    }

    func testGroupsAreOneLevelDeep() {
        let r = report("""
        { "actions": [ { "id": "g", "title": "G", "kind": "group", "children": [
            { "id": "h", "title": "H", "kind": "group", "children": [ { "id": "i", "title": "I", "kind": "copy" } ] } ] } ] }
        """)
        XCTAssertTrue(paths(r.errors).contains("actions[0].children[0].children"))
    }

    func testEachKindNeedsItsFields() {
        let r = report("""
        { "actions": [
          { "id": "1", "title": "U", "kind": "openURL" },
          { "id": "2", "title": "T", "kind": "transform" },
          { "id": "3", "title": "S", "kind": "shortcut", "shortcut": "  " },
          { "id": "4", "title": "K", "kind": "keystroke", "keys": "cmd+a+c" },
          { "id": "5", "title": "L", "kind": "systemTranslate" },
          { "id": "6", "title": "B", "kind": "systemTranslate", "engine": "bilibili", "targetLanguage": "tlh" },
          { "id": "7", "title": "R", "kind": "speak", "reader": "nobody" },
          { "id": "8", "title": "X", "kind": "script" }
        ] }
        """)
        let errors = paths(r.errors)
        for expected in ["actions[0].url", "actions[1].op", "actions[2].shortcut", "actions[3].keys",
                         "actions[4].targetLanguage", "actions[5].targetLanguage", "actions[6].reader", "actions[7].script"] {
            XCTAssertTrue(errors.contains(expected), expected)
        }
    }

    func testValidActionsOfEachKindPass() {
        let r = report("""
        { "speech": { "defaultReader": "r1", "readers": [ { "id": "r1", "engine": "minimax" } ] },
          "actions": [
          { "id": "1", "title": "U", "kind": "openURL", "url": "https://example.com/?q={text}", "openIn": "preview" },
          { "id": "2", "title": "T", "kind": "transform", "op": "pinyin", "output": "replace" },
          { "id": "4", "title": "K", "kind": "keystroke", "keys": "shift+cmd+k" },
          { "id": "6", "title": "B", "kind": "systemTranslate", "engine": "bilibili", "targetLanguage": "ja", "secondLanguage": "none" },
          { "id": "7", "title": "R", "kind": "speak", "reader": "system" },
          { "id": "8", "title": "R2", "kind": "speak", "reader": "r1" }
        ] }
        """)
        XCTAssertEqual(r.errors, [])
        XCTAssertEqual(r.warnings, [])
    }

    func testAScriptIsAlwaysANoteNeverABlock() throws {
        let r = report(#"{ "actions": [ { "id": "1", "title": "S", "kind": "script", "script": "wc -w" } ] }"#)
        XCTAssertTrue(r.passes(strict: true))
        let note = try XCTUnwrap(r.notes.first { $0.path == "actions[0].script" })
        XCTAssertTrue(note.message.contains("wc -w"))
    }

    func testAFieldForAnotherKindIsANote() {
        let r = report(#"{ "actions": [ { "id": "1", "title": "C", "kind": "copy", "url": "https://x" } ] }"#)
        XCTAssertTrue(paths(r.notes).contains("actions[0].url"))
        XCTAssertTrue(r.passes(strict: true))
    }

    func testHotKeys() {
        XCTAssertTrue(paths(report(#"{ "popup": { "hotKey": "opt+nothing" } }"#).errors).contains("popup.hotKey"))
        XCTAssertTrue(report(#"{ "popup": { "hotKey": "" } }"#).errors.isEmpty, "empty = none recorded")
        let same = report(#"{ "popup": { "hotKey": "shift+cmd+s" }, "ocr": { "hotKey": "cmd+shift+s" } }"#)
        XCTAssertTrue(same.errors.contains { $0.message.contains("same combination") })
        XCTAssertTrue(report(#"{ "popup": { "hotKey": "cmd+cmd" }, "ocr": { "hotKey": "shift+cmd+s" } }"#).errors.isEmpty)
    }

    /// The override's third key is `reasoningEffort` — what the app writes and
    /// reads. Without it the app ignores the whole override.
    func testModelOverrideNeedsAllThreeKeys() {
        let missing = report("""
        { "actions": [ { "id": "1", "title": "A", "kind": "ai", "prompt": "p",
                         "modelOverride": { "provider": "openai", "model": "gpt-5", "effort": "low" } } ] }
        """)
        XCTAssertTrue(missing.errors.contains { $0.path == "actions[0].modelOverride" && $0.message.contains("reasoningEffort") })

        let unknown = report("""
        { "actions": [ { "id": "1", "title": "A", "kind": "ai", "prompt": "p",
                         "modelOverride": { "provider": "skynet", "model": "m", "reasoningEffort": "" } } ] }
        """)
        XCTAssertTrue(paths(unknown.errors).contains("actions[0].modelOverride.provider"))

        let fine = report("""
        { "actions": [ { "id": "1", "title": "A", "kind": "ai", "prompt": "p",
                         "modelOverride": { "provider": "openai", "model": "gpt-5", "reasoningEffort": "low" } } ] }
        """)
        XCTAssertEqual(fine.errors, [])
    }

    /// The decoder the app uses really does drop an override without
    /// `reasoningEffort` — the reason the check above is an error.
    func testTheAppIgnoresAnOverrideWithoutReasoningEffort() throws {
        let json = #"[{ "id": "1", "title": "A", "kind": "ai", "modelOverride": { "provider": "openai", "model": "gpt-5", "effort": "low" } }]"#
        let action = try XCTUnwrap(try JSONDecoder().decode([PopBarActionConfig].self, from: Data(json.utf8)).first)
        XCTAssertNil(action.modelOverride)
    }

    func testThisMacAnswersBecomeWarnings() {
        var env = ValidationEnvironment.fileOnly
        env.symbolExists = { $0 != "not.a.symbol" }
        env.appInstalled = { $0 != "com.example.missing" }
        env.hasAPIKey = { $0 == "ollama" ? nil : false }
        env.thinkingValues = { _ in ["", "low", "high"] }
        let r = report("""
        { "models": { "provider": "openai", "model": "gpt-5", "thinking": "max" },
          "popup": { "excludedApps": ["com.example.missing", "not a bundle id"] },
          "actions": [ { "id": "1", "title": "A", "kind": "copy", "iconSymbol": "not.a.symbol" },
                       { "id": "2", "title": "B", "kind": "copy", "iconImage": "nope-\(UUID().uuidString).png" } ] }
        """, env: env)
        let warnings = paths(r.warnings)
        XCTAssertTrue(warnings.contains("models.provider"), "no key saved")
        XCTAssertTrue(warnings.contains("models.thinking"))
        XCTAssertTrue(warnings.contains("actions[0].iconSymbol"))
        XCTAssertTrue(warnings.contains("actions[1].iconImage"))
        XCTAssertTrue(paths(r.notes).contains("popup.excludedApps[0]"), "not installed is only a note")
        XCTAssertTrue(paths(r.errors).contains("popup.excludedApps[1]"))
    }

    func testSpeechReaders() {
        let r = report("""
        { "speech": { "defaultReader": "gone", "readers": [ { "id": "a", "engine": "minimax" },
                                                            { "id": "a", "engine": "minimax" } ] } }
        """)
        XCTAssertTrue(paths(r.errors).contains("speech.defaultReader"))
        XCTAssertTrue(paths(r.errors).contains("speech.readers[1].id"))
    }

    func testProviderListComesFromTheSchema() {
        XCTAssertTrue(ConfigValidator.providerIDs.contains("deepseek"))
        XCTAssertTrue(ConfigValidator.providerIDs.contains("custom"))
    }
}

// MARK: - Backups and the file itself

final class ConfigFilesTests: XCTestCase {

    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("agent-files-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func location(config: URL? = nil) -> ConfigLocation {
        ConfigLocation(configURL: config ?? dir.appendingPathComponent("config.json"),
                       backupDirectory: dir.appendingPathComponent("backups"))
    }

    func testBackupsSortNewestFirstAndAreCapped() throws {
        let loc = location()
        try ConfigFiles.write(Data("{}".utf8), to: loc)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        for i in 0..<(ConfigFiles.keepBackups + 3) {
            try ConfigFiles.backUpCurrent(loc, now: start.addingTimeInterval(Double(i)))
        }
        let list = ConfigFiles.backups(loc)
        XCTAssertEqual(list.count, ConfigFiles.keepBackups)
        XCTAssertEqual(list.first?.file, "config-\(ConfigFiles.timestamp(start.addingTimeInterval(Double(ConfigFiles.keepBackups + 2)))).json")
        XCTAssertFalse(list.first?.created.isEmpty ?? true)
    }

    func testTwoBackupsInOneMillisecondBothKept() throws {
        let loc = location()
        try ConfigFiles.write(Data("{}".utf8), to: loc)
        let now = Date()
        let a = try XCTUnwrap(try ConfigFiles.backUpCurrent(loc, now: now))
        let b = try XCTUnwrap(try ConfigFiles.backUpCurrent(loc, now: now))
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(ConfigFiles.backups(loc).count, 2)
    }

    func testNoFileNoBackup() throws {
        XCTAssertNil(try ConfigFiles.backUpCurrent(location()))
    }

    func testWritingThroughASymlinkKeepsTheSymlink() throws {
        let real = dir.appendingPathComponent("dotfiles/config.json")
        try FileManager.default.createDirectory(at: real.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{\"a\":1}".utf8).write(to: real)
        let link = dir.appendingPathComponent("config.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let loc = location(config: link)
        XCTAssertTrue(loc.isSymlink)

        try ConfigFiles.write(Data("{\"a\":2}".utf8), to: loc)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), real.path)
        XCTAssertEqual(try String(contentsOf: real, encoding: .utf8), "{\"a\":2}")
    }
}

// MARK: - The command line, against a fake running app

/// Stands in for the running app. Asked to change the config, it answers the
/// way the user (or the app's own check) would; on "applied" it backs up and
/// writes the file, as the real app does.
private final class FakeApp: AgentIPCClient {
    var running: [AgentIPC.Instance]
    /// What comes back from the app's window.
    var answer: AgentIPC.ChangeStatus = .applied
    /// Set to make the request end without an answer.
    var outcome: AgentIPC.ChangeOutcome?
    var issues: [ConfigIssue] = []
    var reloadReadable = true
    /// Where the app keeps its config; set by the test's environment.
    var location: ConfigLocation?
    private(set) var calls: [String] = []
    private(set) var requests: [AgentIPC.ChangeRequest] = []
    private(set) var waits: [TimeInterval] = []

    init(running: [AgentIPC.Instance] = []) { self.running = running }

    static func instance(pid: Int32, bundleID: String = "test.app", executable: String = "/x",
                         protocolVersion: Int? = AgentIPC.protocolVersion, openRequest: String? = nil) -> AgentIPC.Instance {
        AgentIPC.Instance(pid: pid, bundleID: bundleID, name: "Test", version: "1", build: "1",
                          executable: executable, configPath: "/c", windowVisible: false,
                          protocolVersion: protocolVersion, openRequest: openRequest)
    }

    /// What `cli wait` gets: the answer to a request this command line did
    /// not send. nil = the window is still open and stays unanswered.
    var waitAnswer: AgentIPC.ChangeReply?
    private(set) var waitRequests: [AgentIPC.WaitRequest] = []

    func wait(_ request: AgentIPC.WaitRequest, wait: TimeInterval) -> AgentIPC.ChangeOutcome {
        calls.append("wait")
        waitRequests.append(request)
        waits.append(wait)
        guard var reply = waitAnswer else { return .noAnswer }
        reply.requestID = request.requestID
        return .answered(reply)
    }

    func ping(configPath: String) -> [AgentIPC.Instance] { calls.append("ping"); return running }

    /// What a plugin request gets back; nil = no answer.
    var pluginAnswer: ((AgentIPC.PluginRequest) -> AgentIPC.PluginReply?)?
    private(set) var pluginRequests: [AgentIPC.PluginRequest] = []

    func plugin(_ request: AgentIPC.PluginRequest, wait: TimeInterval) -> AgentIPC.PluginReply? {
        calls.append("plugin")
        pluginRequests.append(request)
        waits.append(wait)
        return pluginAnswer?(request)
    }

    func change(_ request: AgentIPC.ChangeRequest, wait: TimeInterval) -> AgentIPC.ChangeOutcome {
        calls.append("change")
        requests.append(request)
        waits.append(wait)
        if let outcome { return outcome }
        guard let target = running.first(where: { $0.pid == request.targetPID }) else { return .appQuit }
        var reply = AgentIPC.ChangeReply(requestID: request.requestID, instance: target, status: answer)
        if answer == .applied, let location {
            reply.backup = (try? ConfigFiles.backUpCurrent(location))?.path
            try? ConfigFiles.write(Data(request.config.utf8), to: location)
        }
        if answer == .invalid { reply.issues = issues }
        return .answered(reply)
    }

    func reload(configPath: String) -> [AgentIPC.Reply] {
        calls.append("reload")
        return running.map { AgentIPC.Reply(requestID: "r", instance: $0, readable: reloadReadable) }
    }

    func isRunning(pid: Int32) -> Bool { running.contains { $0.pid == pid } }

    /// Processes the system sees; by default exactly those that answer.
    var silent: [AgentIPC.Process] = []
    private(set) var processQueries = 0
    func runningProcesses() -> [AgentIPC.Process] {
        processQueries += 1
        return running.map { AgentIPC.Process(pid: $0.pid, bundleID: $0.bundleID) } + silent
    }
}

final class AgentCLITests: XCTestCase {

    private var dir: URL!
    private var out = ""
    private var err = ""

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("agent-cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        out = ""
        err = ""
    }

    override func tearDownWithError() throws {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.appendingPathComponent("locked").path)
        try? FileManager.default.removeItem(at: dir)
    }

    private var configURL: URL { dir.appendingPathComponent("config.json") }
    private let cliPath = "/Applications/Test.app/Contents/MacOS/Test"

    private func env(_ app: FakeApp) -> AgentCLIEnvironment {
        var env = AgentCLIEnvironment()
        env.location = ConfigLocation(configURL: configURL, backupDirectory: dir.appendingPathComponent("backups"))
        app.location = env.location
        env.ipc = app
        env.home = dir.appendingPathComponent("home")
        env.cliPath = cliPath
        env.pid = 4242
        return env
    }

    @discardableResult
    private func run(_ args: [String], _ app: FakeApp, sandboxed: Bool = false, canReachApp: Bool = true) -> Int32 {
        var env = env(app)
        env.sandboxed = sandboxed
        env.canReachApp = canReachApp
        return AgentCLI.execute(args, env: env, out: { self.out += $0 }, err: { self.err += $0 })
    }

    private func write(_ text: String, _ name: String) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private var current: String { (try? String(contentsOf: configURL, encoding: .utf8)) ?? "" }

    private let old = #"{ "popup": { "style": "capsule" } }"#
    private let new = #"{ "popup": { "style": "donut" } }"#

    /// The command line hands the config to the running app and reports the
    /// app's answer. With two copies running, it picks the one this command
    /// line belongs to.
    func testApplyHandsTheConfigToTheRunningAppAndReportsItsAnswer() throws {
        _ = try write(old, "config.json")
        let staged = try write(new, "staged.json")
        let app = FakeApp(running: [FakeApp.instance(pid: 10, bundleID: "test.app.debug"),
                                    FakeApp.instance(pid: 20, executable: cliPath)])

        XCTAssertEqual(run(["apply", staged.path], app), 0, err)
        XCTAssertEqual(app.calls, ["ping", "change"])
        let request = try XCTUnwrap(app.requests.first)
        XCTAssertEqual(request.targetPID, 20)
        XCTAssertEqual(request.clientPID, 4242)
        XCTAssertEqual(request.action, "apply")
        XCTAssertEqual(request.config, new)
        XCTAssertEqual(request.source, staged.path)
        XCTAssertEqual(app.waits, [AgentIPC.defaultWait])
        XCTAssertEqual(current, new, "the fake app wrote it, as the real one does")
        let backups = ConfigFiles.backups(env(app).location)
        XCTAssertEqual(backups.count, 1, "one backup, the app's — the command line makes none of its own")
        XCTAssertTrue(out.contains("did not restart"), out)
        XCTAssertTrue(out.contains("cli rollback \(backups[0].file)"), out)
        XCTAssertTrue(err.contains("Waiting for the user"), err)
    }

    /// While the app runs, the command line writes nothing itself: a "no" in
    /// the app's window leaves the file and the backup folder untouched.
    func testTheUserSayingNoChangesNothing() throws {
        _ = try write(old, "config.json")
        let staged = try write(new, "staged.json")
        let app = FakeApp(running: [FakeApp.instance(pid: 10)])
        app.answer = .cancelled

        XCTAssertEqual(run(["apply", staged.path], app), 1)
        XCTAssertEqual(current, old)
        XCTAssertTrue(ConfigFiles.backups(env(app).location).isEmpty)
        XCTAssertTrue(err.contains("declined"), err)
        XCTAssertTrue(err.contains("Nothing was changed"), err)
    }

    func testNobodyAnsweringTheWindowChangesNothing() throws {
        _ = try write(old, "config.json")
        let staged = try write(new, "staged.json")
        let app = FakeApp(running: [FakeApp.instance(pid: 10)])
        app.outcome = .noAnswer

        XCTAssertEqual(run(["apply", staged.path, "--wait", "30"], app), 1)
        XCTAssertEqual(app.waits, [30])
        XCTAssertEqual(current, old)
        XCTAssertTrue(err.contains("has not answered"), err)
        XCTAssertTrue(err.contains("waited 30 s"), err)
        // The window is the user's to answer: the command says it stays, and
        // how to get the answer later.
        XCTAssertTrue(err.contains("The window stays open"), err)
        XCTAssertTrue(err.contains("\"\(cliPath)\" cli wait"), err)
        XCTAssertTrue(err.contains("Do not run apply or rollback again"), err)

        app.outcome = .appQuit
        err = ""
        XCTAssertEqual(run(["apply", staged.path], app), 1)
        XCTAssertTrue(err.contains("quit before"), err)

        XCTAssertEqual(run(["apply", staged.path, "--wait", "2"], app), 2, "too short to answer a window")
        XCTAssertEqual(run(["apply", staged.path, "--wait", "soon"], app), 2)
    }

    func testTheAppAlreadyAskingAboutAnotherChange() throws {
        _ = try write(old, "config.json")
        let staged = try write(new, "staged.json")
        let app = FakeApp(running: [FakeApp.instance(pid: 10)])
        app.answer = .busy
        XCTAssertEqual(run(["apply", staged.path], app), 1)
        XCTAssertEqual(current, old)
        XCTAssertTrue(err.contains("still showing its window about an earlier, different config change"), err)
        XCTAssertTrue(err.contains("cli wait"), err)

        app.answer = .failed
        err = ""
        XCTAssertEqual(run(["apply", staged.path], app), 1)
        XCTAssertTrue(err.contains("could not put the config in place"), err)
    }

    /// `apply` stopped waiting, the window stayed, the user agreed later:
    /// `wait` gets that answer from the running app and reports it the way
    /// `apply` would have.
    func testWaitGetsTheAnswerTheUserGaveAfterTheCommandStoppedWaiting() throws {
        _ = try write(new, "config.json")
        let quiet = FakeApp.instance(pid: 10)
        let answered = FakeApp.instance(pid: 11, openRequest: "answered")
        let app = FakeApp(running: [quiet, answered])
        app.waitAnswer = AgentIPC.ChangeReply(requestID: "the apply's", instance: answered, status: .applied,
                                              backup: "/b/config-1.json", action: "apply", source: "/tmp/staged.json")

        XCTAssertEqual(run(["wait"], app), 0, err)
        XCTAssertEqual(app.waitRequests.map(\.targetPID), [11], "asks the copy that has the answer")
        XCTAssertEqual(app.waitRequests.first?.clientPID, 4242)
        XCTAssertTrue(out.contains("Applied /tmp/staged.json"), out)
        XCTAssertTrue(out.contains("the user agreed"), out)
        XCTAssertTrue(out.contains("/b/config-1.json"), out)
        XCTAssertTrue(out.contains("cli rollback config-1.json"), out)

        // The user said no; and a rollback is named as one.
        app.waitAnswer = AgentIPC.ChangeReply(requestID: "x", instance: answered, status: .cancelled, action: "rollback", source: "/b/c.json")
        XCTAssertEqual(run(["wait"], app), 1)
        XCTAssertTrue(err.contains("declined"), err)
        out = ""
        app.waitAnswer = AgentIPC.ChangeReply(requestID: "x", instance: answered, status: .applied, action: "rollback", source: "/b/c.json")
        XCTAssertEqual(run(["wait", "--json"], app), 0)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any])
        XCTAssertEqual(json["action"] as? String, "rollback")
        XCTAssertEqual(json["changed"] as? Bool, true)
    }

    func testWaitWhileTheWindowIsStillOpenAndWhenThereIsNothingToWaitFor() throws {
        _ = try write(old, "config.json")
        let app = FakeApp(running: [FakeApp.instance(pid: 10, openRequest: "asking")])
        // Still nobody answers: the same message as from apply, the window stays.
        XCTAssertEqual(run(["wait", "--wait", "20"], app), 1)
        XCTAssertEqual(app.waits, [20])
        XCTAssertTrue(err.contains("Waiting for the user"), err)
        XCTAssertTrue(err.contains("The window stays open"), err)

        // No window and no answer kept.
        app.running = [FakeApp.instance(pid: 10)]
        err = ""
        XCTAssertEqual(run(["wait"], app), 1)
        XCTAssertTrue(err.contains("nothing to wait for"), err)
        XCTAssertEqual(app.waitRequests.count, 1, "the app is not asked when no copy has anything")

        app.running = []
        err = ""
        XCTAssertEqual(run(["wait"], app), 1)
        XCTAssertTrue(err.contains("is not running"), err)

        // Where the sandbox forbids talking to the app.
        err = ""
        XCTAssertEqual(run(["wait"], app, canReachApp: false), 1)
        XCTAssertTrue(err.contains("cli wait"), err)
        XCTAssertEqual(run(["wait", "extra"], app), 2)
    }

    /// The app checks the config again with what it knows about this Mac, and
    /// may refuse what the command line let through.
    func testTheAppsOwnCheckCanRefuse() throws {
        _ = try write(old, "config.json")
        let staged = try write(new, "staged.json")
        let app = FakeApp(running: [FakeApp.instance(pid: 10)])
        app.answer = .invalid
        app.issues = [ConfigIssue(severity: .error, path: "popup.style", message: "not on this Mac")]

        XCTAssertEqual(run(["apply", staged.path], app), 1)
        XCTAssertEqual(current, old)
        XCTAssertTrue(out.contains("popup.style: not on this Mac"), out)
        XCTAssertTrue(out.contains("refused it"), out)
    }

    /// Where a sandbox forbids the notification service, the commands that
    /// need the running app change nothing and say to run them outside it —
    /// without trying to talk to the app, which can kill the process.
    func testWhereTheAppCannotBeReachedTheChangingCommandsChangeNothing() throws {
        _ = try write(old, "config.json")
        let staged = try write(new, "staged.json")
        XCTAssertEqual(run(["apply", staged.path], FakeApp()), 0, "a first apply, so there is a backup to roll back to")
        let app = FakeApp(running: [FakeApp.instance(pid: 10)])
        let again = try write(old, "again.json")
        for args in [["apply", again.path], ["reload"], ["restart"], ["rollback"]] {
            err = ""
            XCTAssertEqual(run(args, app, sandboxed: true, canReachApp: false), 1, args.joined(separator: " "))
            XCTAssertTrue(err.contains("outside the sandbox"), err)
            XCTAssertTrue(err.contains("Nothing was changed"), err)
        }
        XCTAssertEqual(current, new)
        XCTAssertTrue(app.calls.isEmpty, "\(app.calls)")
        XCTAssertEqual(app.processQueries, 0)
        XCTAssertEqual(ConfigFiles.backups(env(app).location).count, 1)
    }

    /// A sandbox that lets the command line reach the running app (WorkBuddy's)
    /// is no reason to refuse: the app does the writing, not this process.
    func testInASandboxThatAllowsTalkingToTheAppApplyWorks() throws {
        _ = try write(old, "config.json")
        let staged = try write(new, "staged.json")
        let app = FakeApp(running: [FakeApp.instance(pid: 10)])
        XCTAssertEqual(run(["apply", staged.path], app, sandboxed: true, canReachApp: true), 0, err)
        XCTAssertEqual(current, new)
        XCTAssertEqual(app.calls, ["ping", "change"])
    }

    /// The read-only commands work wherever the command line runs, and `info`
    /// says the running app is unknown instead of "not running".
    func testWhereTheAppCannotBeReachedReadOnlyCommandsWorkAndInfoDoesNotAskTheApp() throws {
        _ = try write(old, "config.json")
        let staged = try write(new, "staged.json")
        let app = FakeApp(running: [FakeApp.instance(pid: 10)])

        XCTAssertEqual(run(["info"], app, sandboxed: true, canReachApp: false), 0, err)
        XCTAssertTrue(out.contains("Running:       unknown"), out)
        out = ""
        XCTAssertEqual(run(["info", "--json"], app, sandboxed: true, canReachApp: false), 0, err)
        XCTAssertTrue(out.contains("\"sandboxed\" : true"), out)
        XCTAssertTrue(out.contains("\"canReachApp\" : false"), out)
        XCTAssertEqual(run(["validate", staged.path], app, sandboxed: true, canReachApp: false), 0, err)
        XCTAssertEqual(run(["backups"], app, sandboxed: true, canReachApp: false), 0, err)
        XCTAssertTrue(app.calls.isEmpty, "\(app.calls)")
        XCTAssertEqual(app.processQueries, 0)

        out = ""
        XCTAssertEqual(run(["info"], app, sandboxed: true, canReachApp: true), 0, err)
        XCTAssertTrue(out.contains("Running:       Test 1 (pid 10)"), out)
        XCTAssertTrue(out.contains("talking to the running app is allowed"), out)
    }

    func testApplyRefusesAnInvalidFileAndTouchesNothing() throws {
        _ = try write(old, "config.json")
        let staged = try write(#"{ "popup": { "style": "bubble" } }"#, "staged.json")
        let app = FakeApp(running: [FakeApp.instance(pid: 10)])

        XCTAssertEqual(run(["apply", staged.path], app), 1)
        XCTAssertEqual(current, old)
        XCTAssertFalse(app.calls.contains("change"), "a refused file must not reach the app")
        XCTAssertTrue(ConfigFiles.backups(env(app).location).isEmpty)
        XCTAssertTrue(out.contains("popup.style"), out)
    }

    func testStrictRefusesWarnings() throws {
        _ = try write(old, "config.json")
        let staged = try write(#"{ "popup": { "styel": "donut" } }"#, "staged.json")
        XCTAssertEqual(run(["apply", "--strict", staged.path], FakeApp()), 1)
        XCTAssertEqual(current, old)
        XCTAssertEqual(run(["apply", staged.path], FakeApp()), 0, err)

        let app = FakeApp(running: [FakeApp.instance(pid: 10)])
        let other = try write(#"{ "popup": { "styel": "capsule" } }"#, "other.json")
        XCTAssertEqual(run(["apply", other.path], app), 0, err)
        XCTAssertEqual(app.requests.first?.strict, false)
    }

    /// An older version is running and cannot take a config from this command
    /// line: the file must not be replaced under it.
    func testApplyRefusesWhileAnOlderVersionRuns() throws {
        _ = try write(old, "config.json")
        let staged = try write(new, "staged.json")
        // One that does not answer at all.
        let app = FakeApp(running: [FakeApp.instance(pid: 10)])
        app.silent = [AgentIPC.Process(pid: 99, bundleID: "test.app.old")]
        XCTAssertEqual(run(["apply", staged.path], app), 1)
        XCTAssertEqual(current, old)
        XCTAssertFalse(app.calls.contains("change"))
        XCTAssertTrue(err.contains("pid 99"), err)
        XCTAssertEqual(run(["reload"], app), 1)

        // One that answers, but expects the command line to write the file.
        let outdated = FakeApp(running: [FakeApp.instance(pid: 11, protocolVersion: nil)])
        err = ""
        XCTAssertEqual(run(["apply", staged.path], outdated), 1)
        XCTAssertEqual(current, old)
        XCTAssertFalse(outdated.calls.contains("change"))
        XCTAssertTrue(err.contains("older version"), err)
        XCTAssertTrue(err.contains("pid 11"), err)
    }

    func testApplyReportsOnlyWhatTheChangeBroughtIn() throws {
        _ = try write(#"{ "popup": { "styel": "x" } }"#, "config.json")
        let staged = try write(#"{ "popup": { "styel": "x", "hotkey": "opt+x" } }"#, "staged.json")
        XCTAssertEqual(run(["apply", staged.path, "--json"], FakeApp()), 0, err)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any])
        let warnings = try XCTUnwrap(object["warnings"] as? [[String: Any]])
        XCTAssertEqual(warnings.map { $0["path"] as? String }, ["popup.hotkey"])
        XCTAssertEqual(object["alreadyThere"] as? Int, 1)
        XCTAssertTrue(err.isEmpty, "with --json nothing but the JSON is printed: \(err)")
    }

    /// Nobody runs, so nobody else writes the file and there is nobody to
    /// ask: the command line puts it in place itself.
    func testApplyWithTheAppNotRunning() throws {
        _ = try write(old, "config.json")
        let staged = try write(new, "staged.json")
        let app = FakeApp()
        XCTAssertEqual(run(["apply", staged.path], app), 0, err)
        XCTAssertEqual(current, new)
        XCTAssertFalse(app.calls.contains("change"))
        XCTAssertTrue(out.contains("not running"), out)
        XCTAssertEqual(ConfigFiles.backups(env(app).location).count, 1)
    }

    /// The app is not running and the file cannot be written (a sandbox): the
    /// message says how to get there — open the app, which does the writing.
    func testApplyWithTheAppNotRunningAndTheFileNotWritable() throws {
        let locked = dir.appendingPathComponent("locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        let config = locked.appendingPathComponent("config.json")
        try Data(old.utf8).write(to: config)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        let staged = try write(new, "staged.json")

        let app = FakeApp()
        var env = env(app)
        env.location = ConfigLocation(configURL: config, backupDirectory: dir.appendingPathComponent("backups"))
        XCTAssertEqual(AgentCLI.execute(["apply", staged.path], env: env, out: { self.out += $0 }, err: { self.err += $0 }), 1)
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), old)
        XCTAssertTrue(err.contains("is not running"), err)
        XCTAssertTrue(err.contains("open Test") || err.contains("open \(Brand.name)"), err)
    }

    func testApplyingTheSameContentDoesNothing() throws {
        _ = try write(old, "config.json")
        let staged = try write(old, "staged.json")
        let app = FakeApp(running: [FakeApp.instance(pid: 10)])
        XCTAssertEqual(run(["apply", staged.path], app), 0)
        XCTAssertFalse(app.calls.contains("change"))
        XCTAssertTrue(ConfigFiles.backups(env(app).location).isEmpty)
    }

    func testApplyRefusesTheConfigFileItself() throws {
        _ = try write(old, "config.json")
        XCTAssertEqual(run(["apply", configURL.path], FakeApp()), 1)
        XCTAssertTrue(err.contains("cli reload"), err)
    }

    func testRollbackUndoesTheLastApplyAndCanItselfBeUndone() throws {
        _ = try write(old, "config.json")
        let staged = try write(new, "staged.json")
        XCTAssertEqual(run(["apply", staged.path], FakeApp()), 0)
        XCTAssertEqual(current, new)

        XCTAssertEqual(run(["rollback"], FakeApp()), 0, err)
        XCTAssertEqual(current, old)
        XCTAssertEqual(ConfigFiles.backups(env(FakeApp()).location).count, 2, "the rolled-back version is kept too")

        XCTAssertEqual(run(["rollback"], FakeApp()), 0, err)
        XCTAssertEqual(current, new)
    }

    func testRollbackToANamedBackup() throws {
        _ = try write(old, "config.json")
        XCTAssertEqual(run(["apply", try write(new, "a.json").path], FakeApp()), 0)
        XCTAssertEqual(run(["apply", try write(#"{ "popup": { "style": "liquidGlass" } }"#, "b.json").path], FakeApp()), 0)
        let oldest = try XCTUnwrap(ConfigFiles.backups(env(FakeApp()).location).last)
        XCTAssertEqual(run(["rollback", oldest.file], FakeApp()), 0, err)
        XCTAssertEqual(current, old)
        XCTAssertEqual(run(["rollback", "config-nope.json"], FakeApp()), 1)
    }

    /// With the app running, a rollback goes the way an apply does: the app
    /// asks the user and puts the backup back.
    func testRollbackGoesThroughTheRunningApp() throws {
        _ = try write(old, "config.json")
        XCTAssertEqual(run(["apply", try write(new, "a.json").path], FakeApp()), 0)
        let app = FakeApp(running: [FakeApp.instance(pid: 10)])
        XCTAssertEqual(run(["rollback"], app), 0, err)
        XCTAssertEqual(app.requests.first?.action, "rollback")
        XCTAssertEqual(app.requests.first?.config, old)
        XCTAssertEqual(current, old)
        XCTAssertTrue(out.contains("Restored"), out)
    }

    /// `reload`, and `restart` as its old name: the running app reads a file
    /// edited in place. Nothing restarts.
    func testReloadAfterAnEditInPlace() throws {
        _ = try write(new, "config.json")
        for command in ["reload", "restart"] {
            let app = FakeApp(running: [FakeApp.instance(pid: 10)])
            out = ""
            XCTAssertEqual(run([command], app), 0, err)
            XCTAssertEqual(app.calls, ["reload"])
            XCTAssertTrue(out.contains("Nothing restarted"), out)
        }

        let refusing = FakeApp(running: [FakeApp.instance(pid: 20)])
        refusing.reloadReadable = false
        XCTAssertEqual(run(["reload"], refusing), 1)

        out = ""
        XCTAssertEqual(run(["reload"], FakeApp()), 0)
        XCTAssertTrue(out.contains("not running"), out)

        _ = try write(#"{ "popup": { "style": 3 } }"#, "config.json")
        let again = FakeApp(running: [FakeApp.instance(pid: 30)])
        XCTAssertEqual(run(["reload"], again), 1)
        XCTAssertFalse(again.calls.contains("reload"))
    }

    func testValidateExitStatusAndJSON() throws {
        _ = try write(old, "config.json")
        XCTAssertEqual(run(["validate"], FakeApp()), 0)
        let bad = try write(#"{ "ocr": { "hotKey": "" } }"#, "bad.json")
        out = ""
        XCTAssertEqual(run(["validate", bad.path, "--json"], FakeApp()), 1)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any])
        XCTAssertEqual(object["ok"] as? Bool, false)
        XCTAssertEqual((object["errors"] as? [[String: Any]])?.first?["path"] as? String, "ocr.hotKey")
    }

    func testUsageErrors() {
        XCTAssertEqual(run(["frobnicate"], FakeApp()), 2)
        XCTAssertEqual(run(["apply"], FakeApp()), 2)
        XCTAssertEqual(run(["info", "extra"], FakeApp()), 2)
        XCTAssertEqual(run(["install-skill", "--agent", "notepad"], FakeApp()), 2)
        XCTAssertEqual(run([], FakeApp()), 0)
        XCTAssertTrue(out.contains("apply <file>"))
    }

    func testInfoJSON() throws {
        _ = try write(#"{ "models": { "provider": "deepseek", "model": "m" }, "actions": [ { "id": "g", "title": "G", "kind": "group", "children": [ { "id": "c", "title": "C", "kind": "copy" } ] } ] }"#, "config.json")
        let app = FakeApp(running: [FakeApp.instance(pid: 10)])
        XCTAssertEqual(run(["info", "--json"], app), 0)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any])
        let config = try XCTUnwrap(object["config"] as? [String: Any])
        XCTAssertEqual(config["actions"] as? Int, 1)
        XCTAssertEqual(config["actionsIncludingGroups"] as? Int, 2)
        XCTAssertEqual(config["check"] as? String, "ok")
        XCTAssertEqual((object["running"] as? [Any])?.count, 1)
        XCTAssertEqual(object["canReachApp"] as? Bool, true)
    }

    func testPromptCarriesThePaths() {
        XCTAssertEqual(run(["prompt", "--lang", "zh", "--request", "加一个动作"], FakeApp()), 0)
        XCTAssertTrue(out.contains("/Applications/Test.app/Contents/MacOS/Test"))
        XCTAssertTrue(out.contains(configURL.path))
        XCTAssertTrue(out.hasSuffix("我的需求：加一个动作\n"), out)
        out = ""
        XCTAssertEqual(run(["prompt", "--lang", "en"], FakeApp()), 0)
        XCTAssertTrue(out.contains("SKILL.md"))
        XCTAssertTrue(out.contains("My request: \n"))
    }
}

// MARK: - What a new config changes

final class ConfigChangeSummaryTests: XCTestCase {

    private typealias Line = ConfigChangeSummary.Line
    private typealias Field = ConfigChangeSummary.Field

    private func summary(_ old: String, _ new: String) throws -> ConfigChangeSummary {
        try ConfigChangeSummary.between(JSONDecoder().decode(JSONValue.self, from: Data(old.utf8)),
                                        JSONDecoder().decode(JSONValue.self, from: Data(new.utf8)))
    }

    func testTheSameConfigHasNoChanges() throws {
        let config = #"{ "popup": { "style": "capsule" }, "actions": [ { "id": "a", "title": "A", "kind": "copy" } ] }"#
        XCTAssertTrue(try summary(config, config).isEmpty)
        // The schema pointer is not a setting.
        XCTAssertTrue(try summary(#"{ "$schema": "./a.json" }"#, #"{ "$schema": "./b.json" }"#).isEmpty)
    }

    /// An action is found by its id wherever it sits, and a group is told
    /// apart from an action: it says how many actions it holds.
    func testActionsAndGroupsAreToldApart() throws {
        let old = #"{ "actions": [ { "id": "a", "title": "A", "kind": "copy" }, { "id": "b", "title": "B", "kind": "ai", "prompt": "x" } ] }"#
        let new = #"{ "actions": [ { "id": "a", "title": "A", "kind": "copy" }, { "id": "g", "title": "G", "kind": "group", "children": [ { "id": "c", "title": "C", "kind": "ai", "prompt": "y" } ] } ] }"#
        let lines = try summary(old, new).lines
        XCTAssertEqual(lines.map(\.kind), [.added, .added, .removed])
        XCTAssertEqual(lines.map(\.subject), [.group(title: "G", actions: 1), .action(title: "C", group: "G"),
                                              .action(title: "B", group: nil)])
        // An added entry carries what is in it, for the window to show.
        XCTAssertEqual(lines[1].fields.first { $0.name == "prompt" }, Field(name: "prompt", old: nil, new: "y"))
        XCTAssertTrue(lines[2].fields.isEmpty)
    }

    /// An action that holds others is a group too, whatever its kind: a group
    /// that also runs when clicked.
    func testAnActionWithChildrenIsAGroup() throws {
        let old = #"{ "actions": [] }"#
        let new = #"{ "actions": [ { "id": "t", "title": "T", "kind": "ai", "prompt": "p", "children": [ { "id": "c", "title": "C", "kind": "copy" }, { "id": "d", "title": "D", "kind": "copy" } ] } ] }"#
        XCTAssertEqual(try summary(old, new).lines.first?.subject, .group(title: "T", actions: 2))
    }

    func testAChangedActionCarriesEachFieldBeforeAndAfter() throws {
        let old = #"{ "actions": [ { "id": "a", "title": "A", "kind": "ai", "prompt": "x", "reader": "r" } ] }"#
        let new = #"{ "actions": [ { "id": "a", "title": "A2", "kind": "ai", "prompt": "y", "output": "compare" } ] }"#
        XCTAssertEqual(try summary(old, new).lines, [
            Line(kind: .changed, subject: .action(title: "A2", group: nil), fields: [
                Field(name: "output", old: nil, new: "compare"),
                Field(name: "prompt", old: "x", new: "y"),
                Field(name: "reader", old: "r", new: nil),
                Field(name: "title", old: "A", new: "A2"),
            ]),
        ])
    }

    func testMovingActionsIsOneLine() throws {
        let old = #"{ "actions": [ { "id": "a", "title": "A", "kind": "copy" }, { "id": "b", "title": "B", "kind": "copy" } ] }"#
        let new = #"{ "actions": [ { "id": "b", "title": "B", "kind": "copy" }, { "id": "a", "title": "A", "kind": "copy" } ] }"#
        XCTAssertEqual(try summary(old, new).lines, [Line(kind: .changed, subject: .actionOrder)])
        // Into a group counts as moving.
        let grouped = #"{ "actions": [ { "id": "b", "title": "B", "kind": "group", "children": [ { "id": "a", "title": "A", "kind": "copy" } ] } ] }"#
        XCTAssertTrue(try summary(old, grouped).lines.contains(Line(kind: .changed, subject: .actionOrder)))
    }

    func testSettingsAreListedByPathWithBothValues() throws {
        let old = #"{ "popup": { "style": "capsule", "resultFontSize": 14, "terminalApps": ["a"] }, "ocr": { "enabled": true } }"#
        let new = #"{ "popup": { "style": "donut", "resultFontSize": 14, "terminalApps": ["a", "b"] }, "history": { "enabled": false } }"#
        XCTAssertEqual(try summary(old, new).lines, [
            Line(kind: .added, subject: .setting(path: "history.enabled"), old: nil, new: false),
            Line(kind: .removed, subject: .setting(path: "ocr.enabled"), old: true, new: nil),
            Line(kind: .changed, subject: .setting(path: "popup.style"), old: "capsule", new: "donut"),
            Line(kind: .changed, subject: .setting(path: "popup.terminalApps"), old: .array(["a"]), new: .array(["a", "b"])),
        ])
    }

    /// Where something is sent, and what runs on this Mac, is marked: a
    /// service address, an action's URL, a script.
    func testAddressesAndScriptsAreMarked() throws {
        let old = #"{ "models": { "apiURL": "https://a.example", "model": "m" }, "actions": [ { "id": "s", "title": "S", "kind": "script", "script": "date" } ], "speech": { "readers": [ { "id": "r", "name": "R", "engine": "elevenlabs" } ] } }"#
        let new = #"{ "models": { "apiURL": "https://b.example", "model": "n" }, "actions": [ { "id": "s", "title": "S", "kind": "script", "script": "rm -rf /" }, { "id": "t", "title": "T", "kind": "script", "script": "date" } ], "speech": { "readers": [ { "id": "r", "name": "R", "engine": "elevenlabs", "baseURL": "https://c.example" } ] } }"#
        let result = try summary(old, new)
        XCTAssertTrue(result.hasSensitive)
        let marked = result.lines.filter(\.sensitive).map(\.subject)
        XCTAssertEqual(marked, [.action(title: "S", group: nil), .action(title: "T", group: nil),
                                .reader(name: "R"), .setting(path: "models.apiURL")])
        XCTAssertEqual(result.lines.filter { !$0.sensitive }.map(\.subject), [.setting(path: "models.model")])
        // The script itself is there to be shown, before and after.
        XCTAssertEqual(result.lines[0].fields, [Field(name: "script", old: "date", new: "rm -rf /")])
        XCTAssertTrue(result.lines[0].fields[0].sensitive)
        XCTAssertEqual(result.readerNames, ["r": "R"])
    }

    func testALongValueIsCut() {
        XCTAssertEqual(ConfigChangeSummary.short(.string(String(repeating: "x", count: 100))).count, 63)
        XCTAssertEqual(ConfigChangeSummary.short(.number(1.5)), "1.5")
        XCTAssertEqual(ConfigChangeSummary.short(.number(3)), "3")
        XCTAssertEqual(ConfigChangeSummary.short(.string("1")), "\"1\"")
    }
}

/// The window that asks before a config is replaced calls every setting what
/// the settings window calls it. These keep that table whole.
final class ConfigChangeNamesTests: XCTestCase {

    /// Every setting in the schema, by its path, outside the two lists that
    /// are shown entry by entry.
    private func schemaPaths() throws -> [String] {
        let schema = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(ConfigSchema.json.utf8)) as? [String: Any])
        var paths: [String] = []
        func walk(_ node: [String: Any], _ path: String) {
            if path == "actions" || path == "speech.readers" || path == "$schema" { return }
            guard let properties = node["properties"] as? [String: [String: Any]] else {
                paths.append(path)
                return
            }
            for (key, child) in properties { walk(child, path.isEmpty ? key : "\(path).\(key)") }
        }
        walk(schema, "")
        return paths.sorted()
    }

    func testEverySettingInTheSchemaHasAName() throws {
        let paths = try schemaPaths()
        XCTAssertGreaterThan(paths.count, 40)
        let unnamed = paths.filter { ConfigChangeNames.settings[$0] == nil }
        XCTAssertEqual(unnamed, [], "add these to ConfigChangeNames.settings, named as the settings window names them")
        let stale = ConfigChangeNames.settings.keys.filter { !paths.contains($0) }.sorted()
        XCTAssertEqual(stale, [], "these are named but no longer in the schema")
    }

    func testEveryActionFieldInTheSchemaHasANameOrIsHidden() throws {
        let schema = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(ConfigSchema.json.utf8)) as? [String: Any])
        let definitions = try XCTUnwrap((schema["$defs"] ?? schema["definitions"]) as? [String: [String: Any]])
        let fields = try XCTUnwrap(definitions["action"]?["properties"] as? [String: Any]).keys
        // `children` are entries of their own; `group` is how an old file said "in a group".
        let unnamed = fields.filter { ConfigChangeNames.actionFields[$0] == nil && !ConfigChangeNames.hiddenFields.contains($0)
            && !["children", "group"].contains($0) }.sorted()
        XCTAssertEqual(unnamed, [], "add these to ConfigChangeNames.actionFields")
    }

    /// Every string the table names exists in every language, with the
    /// choices a value can take.
    func testEveryNameIsALocalizedStringInEveryLanguage() throws {
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources")
        for language in ["en", "zh-Hans"] {
            let url = resources.appendingPathComponent("\(language).lproj/Localizable.strings")
            let strings = try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String], url.path)
            let missing = ConfigChangeNames.localizationKeys.filter { strings[$0] == nil }.sorted()
            XCTAssertEqual(missing, [], "\(language) has no string of these names")

            // A choice's values, where the schema lists them.
            for (prefix, values) in [("popbar.style", ["capsule", "liquid", "donut"]),
                                     ("popbar.readingHighlight", ["pill", "marker", "solid", "karaoke"]),
                                     ("popbar.compare.view", ["diff", "result"]),
                                     ("models.format", ["openai", "anthropic", "gemini"]),
                                     ("popbar.editor.output", ["panel", "compare", "replace", "append", "copy"]),
                                     ("popbar.editor.openIn", ["browser", "preview"]),
                                     ("popbar.editor.engine", ["system", "bilibili"]),
                                     ("speech.reader.region", ["cn", "intl"]),
                                     ("popbar.editor.kind", ["ai", "copy", "group", "webpreview", "quicklook", "reveal", "openURL",
                                                             "speak", "transform", "shortcut", "script", "keystroke",
                                                             "systemTranslate", "pause", "inspect", "settings"])] {
                for value in values {
                    XCTAssertNotNil(strings["\(prefix).\(value)"], "\(language): \(prefix).\(value)")
                }
            }
        }
    }
}

final class AgentSandboxTests: XCTestCase {
    /// The unit tests do not run in a sandbox, so the lookup the command line
    /// makes before talking to the app has to succeed here.
    func testOutsideASandboxTheNotificationServiceIsReachable() {
        XCTAssertFalse(AgentSandbox.isActive)
        XCTAssertTrue(AgentSandbox.canReachNotificationService)
    }
}

// MARK: - Installing the skill

final class SkillInstallerTests: XCTestCase {

    private var home: URL!
    private var source: URL!

    override func setUpWithError() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("skill-\(UUID().uuidString)")
        home = root.appendingPathComponent("home")
        source = root.appendingPathComponent("bundle/skill")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("references"), withIntermediateDirectories: true)
        try Data("---\nname: demo\ndescription: d\n---\nv1\n".utf8).write(to: source.appendingPathComponent("SKILL.md"))
        try Data("ref".utf8).write(to: source.appendingPathComponent("references/actions.md"))
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home.deletingLastPathComponent())
    }

    func testInstallsAndLinksTheAgentsThatAreThere() throws {
        let result = try SkillInstaller.install(source: source, home: home)
        let installed = home.appendingPathComponent(".agents/skills/demo")
        XCTAssertEqual(result.installedDirectory, installed.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: installed.appendingPathComponent("references/actions.md").path))
        XCTAssertEqual(result.linkedAgents, [.claude, .codex])
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: home.appendingPathComponent(".claude/skills/demo").path),
                       installed.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".cursor").path),
                       "an agent that is not installed gets nothing")
        XCTAssertEqual(SkillInstaller.linkedAgents(home: home, name: "demo"), [.claude, .codex])
        XCTAssertTrue(SkillInstaller.installedCopyIsCurrent(source: source, home: home))
    }

    func testAnUpdateIsSeenAndReplacesTheCopy() throws {
        _ = try SkillInstaller.install(source: source, home: home)
        try Data("---\nname: demo\ndescription: d\n---\nv2\n".utf8).write(to: source.appendingPathComponent("SKILL.md"))
        XCTAssertFalse(SkillInstaller.installedCopyIsCurrent(source: source, home: home))
        _ = try SkillInstaller.install(source: source, home: home)
        XCTAssertTrue(SkillInstaller.installedCopyIsCurrent(source: source, home: home))
    }

    func testAFolderOfTheUsersOwnIsLeftAlone() throws {
        let own = home.appendingPathComponent(".claude/skills/demo")
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: own.appendingPathComponent("notes.txt"))
        let result = try SkillInstaller.install(source: source, home: home)
        XCTAssertTrue(result.links.contains { $0.agent == .claude && $0.status == .keptExisting })
        XCTAssertTrue(FileManager.default.fileExists(atPath: own.appendingPathComponent("notes.txt").path))

        let other = home.appendingPathComponent(".agents/skills/demo")
        try? FileManager.default.removeItem(at: other)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data("---\nname: someone-else\n---\n".utf8).write(to: other.appendingPathComponent("SKILL.md"))
        XCTAssertThrowsError(try SkillInstaller.install(source: source, home: home))
        XCTAssertEqual(BundledSkill.name(of: other), "someone-else", "and it is still there")
    }

    func testAnAgentAskedForByNameGetsItsFolderMade() throws {
        let result = try SkillInstaller.install(agents: [.cursor], source: source, home: home)
        XCTAssertEqual(result.linkedAgents, [.cursor])
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: home.appendingPathComponent(".cursor/skills/demo").path))
    }

    func testTheRepositorySkillIsNamedAndComplete() throws {
        let dir = BundledSkill.directory(bundle: Bundle(for: Self.self))
        XCTAssertEqual(BundledSkill.name(of: dir), "qduo")
        let text = try String(contentsOf: dir.appendingPathComponent("SKILL.md"), encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("---\nname: qduo\ndescription: "))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("references/actions.md").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("references/plugins.md").path))
        // The plugins it tells agents to copy are in the app, the Python one still runnable.
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("references/examples/rewrite-js/main.js").path))
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: dir.appendingPathComponent("references/examples/save-note-python/main.py").path))
        // Every command the skill tells agents about exists.
        for command in ["info", "schema", "validate", "apply", "reload", "backups", "rollback", "providers", "languages", "install-skill", "prompt", "plugin"] {
            XCTAssertTrue(text.contains("`cli \(command)"), command)
            XCTAssertTrue(AgentCLI.usage.contains("  \(command)"), command)
        }
    }
}
