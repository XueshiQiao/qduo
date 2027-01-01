import XCTest
import PluginModel
import PluginProtocol
import PluginStore
import PluginSupervisor
@testable import PluginCLI

final class CommandParsingTests: XCTestCase {

    func parse(_ s: String) -> Result<ParsedCommand, UsageError> {
        PluginCommand.parse(s.split(separator: " ").map(String.init))
    }
    func command(_ s: String) -> PluginCommand? { try? parse(s).get().command }

    func testSimpleCommands() {
        XCTAssertEqual(command("new com.example.x --runtime js"), .new(id: "com.example.x", runtime: .js, typescript: false, directory: nil))
        XCTAssertEqual(command("new com.example.x --runtime process --dir /tmp/x"), .new(id: "com.example.x", runtime: .process, typescript: false, directory: "/tmp/x"))
        XCTAssertEqual(command("new com.example.x --runtime js --typescript"), .new(id: "com.example.x", runtime: .js, typescript: true, directory: nil))
        XCTAssertEqual(command("validate ./p"), .validate(folder: "./p"))
        XCTAssertEqual(command("install ~/Downloads/p.qduoplugin"), .install(path: "~/Downloads/p.qduoplugin"))
        XCTAssertEqual(command("dev ./p"), .dev(folder: "./p"))
        XCTAssertEqual(command("dev --stop com.example.x"), .devStop(id: "com.example.x"))
        XCTAssertEqual(command("dev --restart com.example.x"), .devRestart(id: "com.example.x"))
        XCTAssertEqual(command("list"), .list)
        XCTAssertEqual(command("logs com.example.x --follow"), .logs(id: "com.example.x", follow: true))
        XCTAssertEqual(command("logs com.example.x"), .logs(id: "com.example.x", follow: false))
        XCTAssertEqual(command("uninstall com.example.x"), .uninstall(id: "com.example.x"))
        XCTAssertEqual(command("pack ./p --output /tmp/p.qduoplugin"), .pack(folder: "./p", output: "/tmp/p.qduoplugin"))
        XCTAssertEqual(command("pack ./p"), .pack(folder: "./p", output: nil))
    }

    func testGlobalOptionsAnywhere() throws {
        let p = try PluginCommand.parse(["--json", "validate", "./p", "--config", "/tmp/c.json"]).get()
        XCTAssertTrue(p.json)
        XCTAssertEqual(p.configPath, "/tmp/c.json")
        XCTAssertEqual(p.command, .validate(folder: "./p"))
    }

    func testRunOptions() throws {
        let args = ["run", "./p", "translate", "--text", "hello world", "--context", #"{"app":{"bundleID":"a.b","name":"B"}}"#,
                    "--data", #"{"n":1}"#, "--choose", "0", "--choose", "2", "--input", "more", "--pick", "place=2", "--ai-reply", "A", "--ai-reply", "B",
                    "--fake-secret", "apiKey=test", "--fake-secret", "other=x=y", "--timeout", "30"]
        guard case .run(let o) = try PluginCommand.parse(args).get().command else { return XCTFail() }
        XCTAssertEqual(o.folder, "./p")
        XCTAssertEqual(o.mode, .action("translate"))
        XCTAssertEqual(o.text, "hello world")
        XCTAssertEqual(o.context, ["app": ["bundleID": "a.b", "name": "B"]])
        XCTAssertEqual(o.data, ["n": 1])
        XCTAssertEqual(o.chooseAnswers, [0, 2])
        XCTAssertEqual(o.inputAnswers, ["more"])
        XCTAssertEqual(o.menuPicks, ["place": 2])
        XCTAssertEqual(o.aiReplies, ["A", "B"])
        XCTAssertEqual(o.fakeSecrets, ["apiKey": "test", "other": "x=y"])
        XCTAssertEqual(o.timeout, 30)
        XCTAssertFalse(o.aiLive)
    }

    func testRunModes() throws {
        guard case .run(let t) = try PluginCommand.parse(["run", "./p", "--translate", "deepl", "--from", "en", "--to", "zh", "--text", "hi"]).get().command else { return XCTFail() }
        XCTAssertEqual(t.mode, .translate(translator: "deepl", from: "en", to: "zh"))
        guard case .run(let w) = try PluginCommand.parse(["run", "./p", "go", "--when", "--text", "hi"]).get().command else { return XCTFail() }
        XCTAssertEqual(w.mode, .when(action: "go"))
        guard case .run(let l) = try PluginCommand.parse(["run", "./p", "go", "--ai-live", "--text", "hi"]).get().command else { return XCTFail() }
        XCTAssertTrue(l.aiLive)
    }

    func testUsageErrors() {
        for bad in ["", "explode", "new", "new com.x --runtime ruby", "validate", "run ./p", "run ./p go --choose x --text a",
                    "run ./p go --context {bad --text a", "run ./p go --fake-secret novalue --text a", "run ./p go --text",
                    "run ./p --translate t --text a", "logs", "pack", "dev", "run ./p go --ai-live --ai-reply x --text a",
                    "run ./p go --text a --unknown-flag"] {
            guard case .failure = parse(bad) else { return XCTFail("should be a usage error: \(bad)") }
        }
    }

    func testRunTextFromStandardInputMarker() throws {
        // `--text -` means "read the text from standard input" (handled by execute).
        guard case .run(let o) = try PluginCommand.parse(["run", "./p", "go", "--text", "-"]).get().command else { return XCTFail() }
        XCTAssertEqual(o.text, "-")
    }

    func testNeedsRunningApp() {
        XCTAssertTrue(PluginCommand.install(path: "x").needsRunningApp)
        XCTAssertTrue(PluginCommand.dev(folder: "x").needsRunningApp)
        XCTAssertTrue(PluginCommand.devStop(id: "x").needsRunningApp)
        XCTAssertTrue(PluginCommand.devRestart(id: "x").needsRunningApp)
        XCTAssertTrue(PluginCommand.uninstall(id: "x").needsRunningApp)
        XCTAssertTrue(PluginCommand.list.needsRunningApp)
        XCTAssertFalse(PluginCommand.validate(folder: "x").needsRunningApp)
        XCTAssertFalse(PluginCommand.new(id: "a.b", runtime: .js, typescript: false, directory: nil).needsRunningApp)
        XCTAssertFalse(PluginCommand.pack(folder: "x", output: nil).needsRunningApp)
        XCTAssertFalse(PluginCommand.logs(id: "x", follow: false).needsRunningApp)
        XCTAssertFalse(PluginCommand.run(RunOptions(folder: "x", mode: .action("a"), text: "")).needsRunningApp)
    }
}

final class SecretAccessPolicyTests: XCTestCase {

    let id = PluginID(unchecked: "com.example.p")

    func record(location: String, mode: InstalledPlugin.Mode = .development, grants: Permissions = Permissions(ai: true)) -> InstallRecordStore.LoadResult {
        .loaded(InstallRecord(sequence: 3, plugins: [id: InstalledPlugin(id: id, version: SemanticVersion("1.0.0")!, mode: mode,
                                                                          location: location, source: .development(path: location),
                                                                          runtime: .js(main: "main.js"), granted: grants,
                                                                          pinnedFiles: [:], installedAt: 0)]))
    }

    func decide(folder: String, record: InstallRecordStore.LoadResult, live: Bool = false, config: Bool = false,
                manifestID: PluginID? = nil) -> SecretAccessPolicy.Decision {
        SecretAccessPolicy.decide(folder: folder, manifestID: manifestID ?? id, record: record, wantsLiveAI: live,
                                  hasConfigOverride: config, resolve: { $0.replacingOccurrences(of: "/link", with: "/Users/u/Code/p") })
    }

    func testInstalledPluginsDoNotQualify() {
        // An installed plugin's files are verified only when QDuo starts it; the
        // CLI does not verify them, so an edited installed main.js gets nothing.
        let d = decide(folder: "/Users/u/Code/p", record: record(location: "/Users/u/Code/p", mode: .installed), live: true)
        XCTAssertFalse(d.realSecrets)
        guard case .refused = d.liveAI else { return XCTFail() }
    }

    func testKnownFolderGetsRealSecretsAndRecordedGrants() {
        let d = decide(folder: "/Users/u/Code/p", record: record(location: "/Users/u/Code/p"), live: true)
        XCTAssertTrue(d.realSecrets)
        XCTAssertEqual(d.useRecordedGrants, Permissions(ai: true))
        XCTAssertEqual(d.liveAI, .allowed)
    }

    func testRecordLocationsAreResolvedToo() {
        let d = decide(folder: "/Users/u/Code/p", record: record(location: "/link"))
        XCTAssertTrue(d.realSecrets)
    }

    func testUnknownFolderWithTheSameIDGetsNothing() {
        // Anyone can write a manifest claiming an installed plugin's id.
        let d = decide(folder: "/tmp/impostor", record: record(location: "/Users/u/Code/p"), live: true)
        XCTAssertFalse(d.realSecrets)
        XCTAssertNil(d.useRecordedGrants)
        guard case .refused = d.liveAI else { return XCTFail() }
    }

    func testConfigOverrideRefusesLiveAI() {
        let d = decide(folder: "/Users/u/Code/p", record: record(location: "/Users/u/Code/p"), live: true, config: true)
        XCTAssertTrue(d.realSecrets)
        guard case .refused(let why) = d.liveAI else { return XCTFail() }
        XCTAssertTrue(why.contains("--config"))
    }

    func testLiveAINeedsTheAIGrant() {
        let d = decide(folder: "/Users/u/Code/p", record: record(location: "/Users/u/Code/p", grants: .none), live: true)
        guard case .refused = d.liveAI else { return XCTFail() }
    }

    func testIDMismatchWithKnownFolder() {
        // The folder is a known plugin's, but its manifest now claims another id.
        let d = decide(folder: "/Users/u/Code/p", record: record(location: "/Users/u/Code/p"), manifestID: PluginID(unchecked: "com.other.x"))
        XCTAssertFalse(d.realSecrets)
    }

    func testBadRecordsGiveNothing() {
        for r: InstallRecordStore.LoadResult in [.empty, .tampered(.signatureMismatch), .keyUnavailable("x")] {
            let d = decide(folder: "/Users/u/Code/p", record: r, live: true)
            XCTAssertFalse(d.realSecrets)
            guard case .refused = d.liveAI else { return XCTFail() }
        }
    }

    func testNotRequested() {
        XCTAssertEqual(decide(folder: "/Users/u/Code/p", record: record(location: "/Users/u/Code/p")).liveAI, .notRequested)
    }
}

final class TemplatesTests: XCTestCase {

    let reader = { ManifestReader(qduoVersion: SemanticVersion("26.12.40")!, ownURLSchemes: ["qduo"]) }

    func testJSTemplateIsAValidPluginWithoutABuildStep() {
        let files = Templates.files(id: PluginID(unchecked: "com.example.new"), runtime: .js, typescript: false)
        XCTAssertEqual(Set(files.keys), ["qduo-plugin.json", "main.js", "qduo.d.ts", "README.md"])
        let m = reader().read(Data(files["qduo-plugin.json"]!.content.utf8))
        XCTAssertEqual(m.issues, [])
        XCTAssertEqual(m.manifest?.id, PluginID(unchecked: "com.example.new"))
        XCTAssertTrue(files["main.js"]!.content.contains("module.exports"))
        XCTAssertFalse(files["main.js"]!.content.contains("export "))
        XCTAssertEqual(files["qduo.d.ts"]!.content, Templates.typeDefinitions)
    }

    func testTypeScriptTemplate() {
        let files = Templates.files(id: PluginID(unchecked: "com.example.ts"), runtime: .js, typescript: true)
        XCTAssertTrue(files.keys.contains("src/main.ts"))
        XCTAssertTrue(files.keys.contains("package.json"))
        XCTAssertTrue(files["package.json"]!.content.contains("esbuild"))
        XCTAssertTrue(files["package.json"]!.content.contains("--format=cjs"))
    }

    func testProcessTemplate() {
        let files = Templates.files(id: PluginID(unchecked: "com.example.proc"), runtime: .process, typescript: false)
        XCTAssertEqual(Set(files.keys), ["qduo-plugin.json", "main.py", "README.md"])
        XCTAssertTrue(files["main.py"]!.executable)
        XCTAssertTrue(files["main.py"]!.content.hasPrefix("#!/usr/bin/env python3"))
        let m = reader().read(Data(files["qduo-plugin.json"]!.content.utf8))
        XCTAssertEqual(m.issues, [])
        XCTAssertEqual(m.manifest?.runtime, .process(command: ["./main.py"], requires: ["python3"]))
    }

    func testTypeDefinitionsCoverTheAPI() {
        let d = Templates.typeDefinitions
        for name in ["interface Plugin", "interface Input", "interface QDuo", "ui:", "ai:", "storage:", "secrets:",
                     "preferences:", "openURL", "copy", "choose", "input", "addButton", "AIStream", "CallResult"] {
            XCTAssertTrue(d.contains(name), name)
        }
    }
}

final class TranscriptTests: XCTestCase {

    func testTextAndJSON() {
        let events: [TranscriptEvent] = [
            .sent(method: "action.run", params: ["call": "c1"]),
            .received(method: "ui.append", params: ["call": "c1", "text": "hi"]),
            .answered(method: "ui.choose", with: [1]),
            .dropped(method: "ui.append", reason: "call ended"),
            .log(level: .warn, message: "careful"),
            .stderr("Traceback"),
            .note("这次没有套用插件自己的沙箱"),
            .outcome(.finished(.text("done"), panel: nil)),
            .outcome(.failed(.timedOut(.workTimeUsedUp))),
            .pending(fetches: 1, timers: 2),
        ]
        for e in events {
            XCTAssertFalse(e.text().isEmpty)
            XCTAssertFalse(e.text().contains("\n"), "one line per event: \(e)")
            XCTAssertNotNil(e.json.objectValue?["event"], "\(e)")
        }
        XCTAssertTrue(TranscriptEvent.dropped(method: "ui.append", reason: "call ended").text().contains("call ended"))
        XCTAssertEqual(TranscriptEvent.pending(fetches: 1, timers: 2).json.objectValue?["fetches"], 1)
    }

    func testExitCodes() {
        XCTAssertEqual(RunExit.code(for: .finished(.nothing, panel: nil)), .success)
        XCTAssertEqual(RunExit.code(for: .failed(.pluginError(RPCError(code: 1, message: "x")))), .pluginError)
        XCTAssertEqual(RunExit.code(for: .failed(.timedOut(.workTimeUsedUp))), .pluginError)
        XCTAssertEqual(RunExit.code(for: .failed(.couldNotStart(.launch(.disclaimUnavailable)))), .environment)
        XCTAssertEqual(RunExit.code(for: .failed(.couldNotStart(.initializeTimedOut))), .pluginError)
        XCTAssertEqual(ExitCode.userDeclined.rawValue, 5)
    }
}

final class ScriptedServicesTests: XCTestCase {

    var events: [TranscriptEvent] = []

    func services(_ configure: (inout RunOptions) -> Void = { _ in }, secrets: [String: String] = [:]) -> ScriptedServices {
        var o = RunOptions(folder: "/p", mode: .action("go"), text: "t")
        configure(&o)
        return ScriptedServices(options: o, secrets: secrets, liveAI: nil, record: { [unowned self] in self.events.append($0) })
    }

    func testChooseAnswersInOrderThenCancel() {
        let s = services { $0.chooseAnswers = [1, 0] }
        let items = [ChooseItem(title: "a", subtitle: nil, value: "A"), ChooseItem(title: "b", subtitle: nil, value: "B")]
        var got: [Result<[JSONValue], RPCError>] = []
        for _ in 0..<3 { s.choose(CallID("c"), title: nil, items: items, multiple: false) { got.append($0) } }
        XCTAssertEqual(try got[0].get(), ["B"])
        XCTAssertEqual(try got[1].get(), ["A"])
        guard case .failure(let e) = got[2] else { return XCTFail() }
        XCTAssertEqual(e.pluginCode, .userCancelled)
    }

    func testChooseIndexOutOfRange() {
        let s = services { $0.chooseAnswers = [5] }
        var got: Result<[JSONValue], RPCError>?
        s.choose(CallID("c"), title: nil, items: [ChooseItem(title: "a", subtitle: nil, value: 1)], multiple: false) { got = $0 }
        guard case .failure(let e) = got else { return XCTFail() }
        XCTAssertEqual(e.code, -32602)
    }

    func testInputAnswers() {
        let s = services { $0.inputAnswers = ["x"] }
        var got: [Result<InputAnswer, RPCError>] = []
        s.input(CallID("c"), title: nil, placeholder: nil, multiline: false, menus: []) { got.append($0) }
        s.input(CallID("c"), title: nil, placeholder: nil, multiline: false, menus: []) { got.append($0) }
        XCTAssertEqual(try got[0].get(), InputAnswer(text: "x"))
        guard case .failure = got[1] else { return XCTFail() }
    }

    func testInputMenusStandAsPickedOrAsSet() {
        func item(_ value: JSONValue) -> ChooseItem { ChooseItem(title: "t", subtitle: nil, value: value) }
        let menus = [InputMenu(id: "place", title: "P", items: [item("a"), item("b")]), InputMenu(id: "who", title: "W", items: [item(1), item(2)], selected: 1)]
        var got: [Result<InputAnswer, RPCError>] = []
        let s = services { $0.inputAnswers = ["x"]; $0.menuPicks = ["place": 1] }
        s.input(CallID("c"), title: nil, placeholder: nil, multiline: false, menus: menus) { got.append($0) }
        XCTAssertEqual(try got[0].get().json(for: menus), ["text": "x", "menus": ["place": "b", "who": 2]])
        for wrongPick in [["place": 2], ["nowhere": 0]] {
            let wrong = services { $0.inputAnswers = ["x"]; $0.menuPicks = wrongPick }
            wrong.input(CallID("c"), title: nil, placeholder: nil, multiline: false, menus: menus) { got.append($0) }
            guard case .failure = got.last else { return XCTFail("\(wrongPick)") }
        }
    }

    func testEffectsAreRecordedNotPerformed() {
        let s = services()
        var ok = false
        s.perform(.copy("secret text"), for: CallID("c")) { if case .success = $0 { ok = true } }
        XCTAssertTrue(ok)
        XCTAssertTrue(events.contains { if case .received(let m, _) = $0 { return m == "effect.copy" }; return false })
    }

    func testAIRepliesRepeatTheLast() {
        let s = services { $0.aiReplies = ["one", "two"] }
        var answers: [String] = []
        let req = AIRequest(system: nil, messages: [.init(role: .user, content: "q")], model: .default)
        for _ in 0..<3 {
            _ = s.runAI(req, stream: false, for: CallID("c"), onCumulative: { _ in }) { if case .success(let a) = $0 { answers.append(a.text) } }
        }
        XCTAssertEqual(answers, ["one", "two", "two"])
    }

    func testAIStreamsWordByWord() {
        let s = services { $0.aiReplies = ["Hello big world"] }
        var cumulative: [String] = []
        let req = AIRequest(system: nil, messages: [.init(role: .user, content: "q")], model: .default)
        _ = s.runAI(req, stream: true, for: CallID("c"), onCumulative: { cumulative.append($0) }) { _ in }
        XCTAssertEqual(cumulative, ["Hello", "Hello big", "Hello big world"])
    }

    func testAIWithoutRepliesIsADeterministicPlaceholder() {
        let s = services()
        var text: String?
        let req = AIRequest(system: nil, messages: [.init(role: .user, content: "q")], model: .default)
        _ = s.runAI(req, stream: false, for: CallID("c"), onCumulative: { _ in }) { if case .success(let a) = $0 { text = a.text } }
        XCTAssertNotNil(text)
        XCTAssertTrue(text!.contains("--ai-reply"))
    }

    func secret(_ s: ScriptedServices, _ id: String) -> String? {
        var out: String?? = .none
        s.secret(PluginID(unchecked: "a.b"), id: id) { out = try? $0.get() }
        return out ?? nil
    }

    func testSecrets() {
        let s = services({ $0.fakeSecrets = ["apiKey": "fake"] }, secrets: ["other": "real-secret-value"])
        XCTAssertEqual(secret(s, "apiKey"), "fake")
        XCTAssertEqual(secret(s, "other"), "real-secret-value")
        XCTAssertNil(secret(s, "none"))
        XCTAssertEqual(s.redactor.redact("x real-secret-value y"), "x <secret> y", "real secrets are registered for redaction")
        XCTAssertEqual(s.redactor.redact("fake"), "fake", "fake values are not hidden")
    }

    func testRecordedEventsAreRedacted() {
        let s = services(secrets: ["apiKey": "real-secret-value"])
        _ = secret(s, "apiKey")
        s.showPanel(CallID("c"), PanelSnapshot(markdown: "key is real-secret-value", truncated: false))
        XCTAssertFalse(events.map { $0.text() }.joined().contains("real-secret-value"))
    }

    func testStorageIsPerRun() {
        let s = services()
        let st = s.storage(PluginID(unchecked: "a.b"))
        var got: [String] = []
        st.set("k", 1) { if case .success = $0 { got.append("set") } }
        st.get("k") { if case .success(let v) = $0 { got.append("get \(v == 1)") } }
        st.keys { if case .success(let k) = $0 { got.append("keys \(k)") } }
        st.delete("k") { if case .success = $0 { got.append("delete") } }
        st.get("k") { if case .success(let v) = $0 { got.append("gone \(v == nil)") } }
        st.storedSizes { got.append("sizes \($0.count)") }
        XCTAssertEqual(got, ["set", "get true", "keys [\"k\"]", "delete", "gone true", "sizes 0"])
    }

    func testPanelEventsAreRecorded() {
        let s = services()
        s.showPanel(CallID("c"), PanelSnapshot(markdown: "# hi", truncated: false))
        s.showProgress(CallID("c"), message: "m", fraction: 0.2)
        s.addButton(CallID("c"), title: "t", action: "a", data: nil)
        s.notify(CallID("c"), title: "n", body: nil)
        XCTAssertEqual(events.count, 4)
    }
}
