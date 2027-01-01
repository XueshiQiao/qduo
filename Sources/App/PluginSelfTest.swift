#if DEBUG
import AppKit
import SwiftUI
import PluginModel
import PluginProtocol
import PluginSupervisor

/// `--plugin-selftest <examples folder> <report folder>` (Debug builds only;
/// run it with scripts/plugin-selftest.sh, which keeps the config file safe).
///
/// Drives the plugin system inside the real app, with the real hosts, the
/// install record in the keychain and the user's AI model, the way the
/// settings page and the popup do — without the popup, without any window on
/// screen, answering the confirmation windows itself:
///
///     install web-summary (a folder), deepl (a packed .qduoplugin file),
///         claude-handoff (development mode)
///     put one action of each on the ring (the settings page's own function)
///     ask the popup's filter (WhenGate, the real condition host) which actions
///         show for a web address, for plain text, for plain text in Safari
///     run DeepL without a key, the web summary for real, Claude Code for real,
///         DeepL as a translation engine
///     switch web-summary off and on
///     draw Settings › Plugins off screen into the report folder
///     remove everything again (and the ring actions with it)
///
/// Prints PASS / FAIL lines and exits 0 only when every check passed.
@MainActor
enum PluginSelfTest {
    private static var failures = 0
    private static var lines: [String] = []

    static func run(state: AppState, examples: String, report: String) {
        Task { @MainActor in
            await steps(state: state, examples: examples, report: report)
            let summary = failures == 0 ? "ALL PASSED" : "\(failures) FAILED"
            say(summary)
            try? lines.joined(separator: "\n").write(toFile: report + "/selftest.txt", atomically: true, encoding: .utf8)
            PluginRuntime.shared.stopAll()
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            exit(failures == 0 ? 0 : 1)
        }
    }

    // MARK: Checks

    private static func say(_ line: String) {
        let clean = line.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        print(clean)
        lines.append(clean)
    }

    private static func check(_ ok: Bool, _ what: String, _ detail: @autoclosure () -> String = "") {
        if !ok { failures += 1 }
        let more = detail()
        say((ok ? "PASS  " : "FAIL  ") + what + (more.isEmpty ? "" : "  — " + more))
    }

    private static func reply(_ start: (@escaping (AppReplyText) -> Void) -> Void) async -> AppReplyText {
        await withCheckedContinuation { continuation in start { continuation.resume(returning: $0) } }
    }

    private static func infos() async -> [PluginInfo] {
        await withCheckedContinuation { continuation in PluginRuntime.shared.list { continuation.resume(returning: $0) } }
    }

    /// Runs `<this app> cli …` as a separate process, the way an AI agent does
    /// (it inherits the isolated mode, so it talks to this copy only).
    private static func cli(_ arguments: [String]) async -> (code: Int32, output: String) {
        await Task.detached { () -> (Int32, String) in
            let process = Process()
            process.executableURL = Bundle.main.executableURL
            process.arguments = ["cli"] + arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            guard (try? process.run()) != nil else { return (-1, "could not start") }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, String(decoding: data, as: UTF8.self))
        }.value
    }

    private static func wait(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }

    /// Waits until the runtime's model shows what `ok` wants (a reload is
    /// asynchronous), for up to `seconds`.
    private static func until(_ seconds: Double = 10, _ ok: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if ok() { return true }; await wait(0.2) }
        return ok()
    }

    private static func info(_ id: String) -> PluginInfo? {
        PluginRuntime.shared.model.plugins.first { $0.id.rawValue == id }
    }

    private static func shown(_ actions: [PopBarActionConfig], text: String, app: String) async -> [String] {
        await withCheckedContinuation { continuation in
            WhenGate.shared.resolve(actions, text: text, appBundleID: app, linkHint: false) { list in
                continuation.resume(returning: list.compactMap { $0.kind == .plugin ? $0.pluginAction : nil })
            }
        }
    }

    // MARK: The run

    private static func steps(state: AppState, examples: String, report: String) async {
        var windows: [String] = []
        PluginConfirmWindow.selfTestAnswer = { approval in
            windows.append(PluginConfirmText(approval).title)
            return PluginApprovalAnswer(approved: true, removeData: true, removeActions: true, cancelRunning: true)
        }
        let runtime = PluginRuntime.shared
        runtime.start(llm: state.llm, actions: state.actions)
        // The same listener the app starts, so `cli plugin …` reaches this copy.
        let ipc = AgentIPCServer(appState: state)
        ipc.start()
        defer { _ = ipc }
        await wait(3)
        // QDuo's own plugins are there from the start; nothing else may be.
        let atStart = await infos()
        let builtIn = atStart.filter(\.builtIn)
        check(builtIn.contains { $0.id.rawValue == DefaultActions.calculatorPlugin && $0.state == .ready },
              "the built-in calculator is installed by itself and ready", atStart.map { "\($0.id.rawValue): \($0.state.text)" }.joined(separator: "; "))
        let onRingAtStart = await until { state.actions.actions.contains { $0.plugin == DefaultActions.calculatorPlugin } }
        check(onRingAtStart, "and its Calculate action is on the ring")
        let sum = await run(DefaultActions.calculatorPlugin, "calculate", text: "(1+2)*3^2 - 10%")
        check(sum.lastPanel == "26.9", "Calculate works: (1+2)*3^2 - 10% = 26.9", sum.describe + " " + sum.lastPanel)
        let mathShown = await shown(state.actions.actions, text: "1,234.5 × 2 =", app: "com.apple.TextEdit")
        let phoneShown = await shown(state.actions.actions, text: "138-1234-5678", app: "com.apple.TextEdit")
        check(mathShown.contains("calculate") && !phoneShown.contains("calculate"),
              "Calculate shows for an expression, not for a phone number")
        let leftovers = atStart.filter { !$0.builtIn }
        guard leftovers.isEmpty else {
            // Never touch the user's own plugins: the test installs and removes.
            check(false, "no plugin may be installed before the test (it removes what it installs); uninstall first",
                  leftovers.map(\.id.rawValue).joined(separator: ", "))
            PluginConfirmWindow.selfTestAnswer = nil
            return
        }

        // 1. Adding
        var r = await reply { runtime.install(path: examples + "/web-summary", reply: $0) }
        check(r.isDone, "install web-summary from a folder", "\(r)")
        let copy = PluginPaths.pluginsDirectory.appendingPathComponent("com.example.web-summary").path
        check(FileManager.default.fileExists(atPath: copy + "/main.js"), "QDuo keeps its own copy of web-summary")

        let packed = report + "/deepl.qduoplugin"
        let packOK = await Task.detached { () -> Bool in
            let process = Process()
            process.executableURL = Bundle.main.executableURL
            process.arguments = ["cli", "plugin", "pack", examples + "/deepl", "--output", packed]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return false }
            process.waitUntilExit()
            return process.terminationStatus == 0
        }.value
        check(packOK, "cli plugin pack deepl")
        r = await reply { runtime.install(path: packed, reply: $0) }
        check(r.isDone, "install deepl from a .qduoplugin file", "\(r)")

        // The way an agent does it: the command line, the running app, the window.
        let dev = await cli(["plugin", "dev", examples + "/claude-handoff"])
        check(dev.code == 0, "an agent's `cli plugin dev` reaches QDuo and is confirmed", "exit \(dev.code): " + dev.output.prefix(160))
        check(windows.count == 3, "a confirmation window for each of the three", windows.joined(separator: " | "))

        let allReady = await until { ["com.example.web-summary", "com.example.deepl", "com.example.claude-handoff"]
            .allSatisfy { info($0)?.state == .ready } }
        check(allReady, "all three are loaded and ready",
              runtime.model.plugins.map { "\($0.id.rawValue): \($0.state.text)" }.joined(separator: "; "))

        // 2. The ring: switched on, the actions are there by themselves.
        let store = state.actions
        let placedAll = await until {
            ["summarize", "translate", "ask"].allSatisfy { action in store.actions.contains { $0.kind == .plugin && $0.pluginAction == action } }
        }
        check(placedAll, "installed plugins' actions are on the ring by themselves",
              store.actions.filter { $0.kind == .plugin }.compactMap(\.pluginAction).joined(separator: ", "))
        check(!store.actions.contains { $0.pluginAction == "copySummary" }, "a button-only action is not put on the ring")
        for (action, symbol) in [("summarize", "doc.text.magnifyingglass"), ("translate", "character.bubble"), ("ask", "terminal")] {
            let item = store.actions.first { $0.pluginAction == action }
            check(item?.iconSymbol == symbol, "\(action) has the plugin's icon on the ring", item?.iconSymbol ?? "missing")
        }
        // A ring action pointing at a button-only action (added by hand, or
        // before the plugin said so) never shows.
        var buttonOnly = PopBarActionConfig(title: "Copy summary", iconSymbol: "doc.on.doc", kind: .plugin)
        buttonOnly.plugin = "com.example.web-summary"
        buttonOnly.pluginAction = "copySummary"
        store.add(buttonOnly)
        await wait(1)   // the conditions host has loaded web-summary's conditions.js by now
        let forAddress = await shown(store.actions, text: "https://example.com/some/page", app: "com.apple.TextEdit")
        check(Set(forAddress) == ["summarize", "translate", "ask"], "a web address in TextEdit shows all three",
              forAddress.joined(separator: ", "))
        check(!forAddress.contains("copySummary"), "a button-only action never shows on the ring")
        let forText = await shown(store.actions, text: "hello world", app: "com.apple.TextEdit")
        check(Set(forText) == ["translate", "ask"], "plain text in TextEdit hides the web summary", forText.joined(separator: ", "))
        let withLink = await shown(store.actions, text: "see https://example.com for more", app: "com.apple.TextEdit")
        check(withLink.contains("summarize"), "text with a link in it shows the web summary", withLink.joined(separator: ", "))
        let inBrowser = await shown(store.actions, text: "hello world", app: "com.apple.Safari")
        check(inBrowser.contains("summarize"), "plain text in Safari shows the web summary", inBrowser.joined(separator: ", "))
        // Twice more: the first call may have warmed the conditions host up.
        var timings: [Int] = []
        for _ in 0..<5 {
            let start = Date()
            _ = await shown(store.actions, text: "hello world", app: "com.apple.TextEdit")
            timings.append(Int(Date().timeIntervalSince(start) * 1000))
        }
        check(timings.allSatisfy { $0 <= 60 }, "the popup waits at most about 30 ms for conditions", timings.map(String.init).joined(separator: ", ") + " ms")

        let badges = store.actions.filter { $0.kind == .plugin }.map { "\($0.pluginAction ?? ""): \(String(describing: runtime.model.badge(for: $0)))" }
        let askBadge = store.actions.first { $0.pluginAction == "ask" }.flatMap(runtime.model.badge(for:))
        let summaryBadge = store.actions.first { $0.pluginAction == "summarize" }.flatMap(runtime.model.badge(for:))
        check(askBadge == .development && summaryBadge == nil, "ring marks: hammer for development, none for installed",
              badges.joined(separator: "; "))

        // Plugin texts follow QDuo's interface language, not the system's.
        if PluginLanguage.code.hasPrefix("zh") {
            let names = runtime.model.plugins.map(\.name)
            check(names.contains("网页总结") && names.contains("DeepL 翻译") && names.contains("交给 Claude Code"),
                  "with QDuo in Chinese, plugin names are the Chinese ones", names.joined(separator: ", "))
            let prefs = info("com.example.deepl")?.manifest?.preferences.map { $0.title.resolved(preferredLanguages: PluginLanguage.preferred) } ?? []
            check(prefs.contains("语气"), "and so are their settings' labels", prefs.joined(separator: ", "))
        } else {
            say("note  QDuo's interface is not Chinese (\(PluginLanguage.code)): the Chinese-name checks are skipped")
        }
        let chinese = await run("com.example.deepl", "translate", text: "Hallo Welt", locale: "zh-Hans")
        check(chinese.failure?.contains("请在插件设置里") == true, "a call made in Chinese answers in Chinese", chinese.describe)

        // 3. Running
        let deepl = await run("com.example.deepl", "translate", text: "Hallo Welt")
        check(deepl.failure?.contains("API key") == true, "DeepL without a key says to add the key", deepl.describe)

        let summary = await run("com.example.web-summary", "summarize", text: "https://example.com", timeout: 120)
        check(summary.finished, "web summary of example.com finishes", summary.describe)
        check(summary.panels > 1 && !summary.lastPanel.isEmpty, "the summary streams into the panel", "\(summary.panels) updates")
        check(summary.buttons.contains("Copy summary"), "the summary adds its Copy summary button", summary.buttons.joined(separator: ", "))

        // A bare domain, as QDuo hands it over (complete address in links).
        let bare = await run("com.example.web-summary", "summarize", text: "example.com",
                             links: PluginContextFacts.webAddresses(in: "example.com", linked: []), timeout: 120)
        check(bare.finished && !bare.lastPanel.isEmpty, "a bare domain (example.com) is summarized", bare.describe)

        let claude = await run("com.example.claude-handoff", "ask", text: "QDuo plugin self-test",
                               input: "Reply with exactly one word: pong. No other text.", timeout: 180)
        check(claude.finished && claude.lastPanel.lowercased().contains("pong"), "Claude Code answers through the panel",
              claude.describe + " / panel: " + String(claude.lastPanel.prefix(80)))
        check(claude.inputsAsked == 1, "Claude Code asked for an instruction first")

        let translated = await PluginTranslator.translate("Good morning", engine: "plugin:com.example.deepl/deepl", to: "zh", second: nil)
        if case .failure(.plugin(let message)) = translated {
            check(message.contains("API key"), "DeepL as a translation engine reaches the plugin", message)
        } else {
            check(false, "DeepL as a translation engine reaches the plugin", "\(translated)")
        }

        // 4. Switching off
        PluginSettings.write(PluginID.parse("com.example.web-summary").value!) { $0["enabled"] = .bool(false) }
        runtime.reload()
        let off = await until { info("com.example.web-summary")?.state == .switchedOff }
        check(off, "switching web-summary off")
        let positionBefore = store.actions.firstIndex { $0.pluginAction == "summarize" }
        let hidden = await shown(store.actions, text: "https://example.com", app: "com.apple.TextEdit")
        check(!hidden.contains("summarize") && hidden.contains("translate"), "a switched-off plugin's actions leave the ring",
              hidden.joined(separator: ", "))
        check(positionBefore != nil && store.actions.firstIndex { $0.pluginAction == "summarize" } == positionBefore,
              "and keep their place in the action list")
        let refused = await run("com.example.web-summary", "summarize", text: "https://example.com")
        check(refused.failure != nil, "a switched-off plugin does not run", refused.describe)
        PluginSettings.write(PluginID.parse("com.example.web-summary").value!) { $0.removeValue(forKey: "enabled") }
        runtime.reload()
        check(await until { info("com.example.web-summary")?.state == .ready }, "switching it on again")
        let back = await shown(store.actions, text: "https://example.com", app: "com.apple.TextEdit")
        check(back.contains("summarize"), "switched on again, its action is back on the ring", back.joined(separator: ", "))
        check(store.actions.filter { $0.pluginAction == "summarize" }.count == 1, "and not added a second time")

        // An action the user deletes from the ring is not put back.
        for item in store.actions where item.pluginAction == "translate" { store.delete(id: item.id) }
        runtime.reload()
        await wait(2)
        check(!store.actions.contains { $0.pluginAction == "translate" }, "an action deleted from the ring is not put back")

        // 5. The settings page, as it looks with these three
        render(AnyView(PluginsPage(actions: store).frame(width: 680).fixedSize(horizontal: false, vertical: true)),
               to: report + "/settings-plugins.png")
        await wait(1)
        check(FileManager.default.fileExists(atPath: report + "/settings-plugins.png"), "Settings › Plugins drawn to settings-plugins.png")

        // 5b. What an agent sees
        let list = await cli(["plugin", "list", "--json"])
        check(list.code == 0 && ["com.example.web-summary", "com.example.deepl", "com.example.claude-handoff"].allSatisfy(list.output.contains),
              "`cli plugin list --json` shows the three", "exit \(list.code)")
        let logs = await cli(["plugin", "logs", "com.example.claude-handoff"])
        check(logs.code == 0, "`cli plugin logs` reads the plugin's log", "exit \(logs.code): " + logs.output.prefix(120))

        // 6. Removing
        r = await reply { runtime.stopDevelopment(id: "com.example.claude-handoff", reply: $0) }
        check(r.isDone, "stop developing claude-handoff", "\(r)")
        check(FileManager.default.fileExists(atPath: examples + "/claude-handoff/main.py"), "its folder is left alone")
        r = await reply { runtime.uninstall(id: "com.example.web-summary", reply: $0) }
        check(r.isDone, "uninstall com.example.web-summary", "\(r)")
        let removed = await cli(["plugin", "uninstall", "com.example.deepl"])
        check(removed.code == 0, "an agent's `cli plugin uninstall` reaches QDuo and is confirmed",
              "exit \(removed.code): " + removed.output.prefix(160))
        check(!FileManager.default.fileExists(atPath: copy), "QDuo's copy of web-summary is gone")
        let left = store.actions.filter { $0.kind == .plugin && ["summarize", "translate"].contains($0.pluginAction ?? "") }
        check(left.isEmpty, "uninstalling removed their ring actions (as chosen in the window)")
        for item in store.actions where item.kind == .plugin && ["ask", "copySummary"].contains(item.pluginAction ?? "") {
            store.delete(id: item.id)
        }
        check(await until { runtime.model.plugins.allSatisfy(\.builtIn) }, "nothing but the built-in plugins is left installed")
        PluginConfirmWindow.selfTestAnswer = nil
    }

    // MARK: Running a call

    struct Run {
        var finished = false
        var failure: String?
        var panels = 0
        var lastPanel = ""
        var buttons: [String] = []
        var inputsAsked = 0
        var describe: String { failure.map { "failed: \($0)" } ?? (finished ? "finished" : "did not end") }
    }

    private final class CaptureUI: PluginCallUI {
        var run = Run()
        let input: String?
        var call: PluginRuntime.Call?
        init(input: String?) { self.input = input }
        func pluginPanel(_ snapshot: PanelSnapshot) {
            run.panels += 1
            run.lastPanel = snapshot.markdown
            // As the real panel does once it has drawn: the next update may come.
            DispatchQueue.main.async { [call] in if let call { PluginRuntime.shared.panelDidRender(call, duration: 0.002) } }
        }
        func pluginProgress(message: String?, fraction: Double?) {}
        func pluginButton(title: String, action: String, data: PluginModel.JSONValue?) { run.buttons.append(title) }
        func pluginNotify(title: String, body: String?) {}
        func pluginChoose(title: String?, items: [ChooseItem], multiple: Bool,
                          reply: @escaping (Result<[PluginModel.JSONValue], RPCError>) -> Void) {
            reply(.success(items.first.map { [$0.value] } ?? []))
        }
        func pluginInput(title: String?, placeholder: String?, multiline: Bool, menus: [InputMenu],
                         reply: @escaping (Result<InputAnswer, RPCError>) -> Void) {
            run.inputsAsked += 1
            reply(input.map { .success(InputAnswer(text: $0, picked: menus.map(\.selected))) } ?? .failure(RPCError(.userCancelled, "no input")))
        }
        func pluginPerform(_ effect: Effect, reply: @escaping (Result<Void, RPCError>) -> Void) { reply(.success(())) }
    }

    private static func run(_ plugin: String, _ action: String, text: String, input: String? = nil,
                            locale: String = "en", links: [String] = [], timeout: Double = 30) async -> Run {
        guard case .success(let id) = PluginID.parse(plugin) else { return Run(failure: "bad id") }
        let ui = CaptureUI(input: input)
        var context = PluginContext(text: text, trigger: .selection, locale: locale)
        if !links.isEmpty { context.links = .init(inText: links, associated: nil) }
        let outcome: CallOutcome? = await withCheckedContinuation { continuation in
            var resumed = false
            let call = PluginRuntime.shared.runAction(id, action: action, context: context,
                                                      data: nil, ui: ui) { outcome in
                guard !resumed else { return }
                resumed = true
                continuation.resume(returning: outcome)
            }
            ui.call = call
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                guard !resumed else { return }
                resumed = true
                PluginRuntime.shared.cancel(call)
                continuation.resume(returning: nil)
            }
        }
        var result = ui.run
        switch outcome {
        case .finished(let value, let shown)?:
            result.finished = true
            if case .text(let t) = value { result.lastPanel = t }
            if case .markdown(let t) = value { result.lastPanel = t }
            if let shown, result.lastPanel.isEmpty { result.lastPanel = shown.markdown }
        case .failed(let failure)?:
            result.failure = PluginText.failure(failure)
        case nil:
            result.failure = "no answer within \(Int(timeout)) s"
        }
        return result
    }

    // MARK: Drawing off screen

    private static func render(_ view: AnyView, to path: String) {
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            host.layoutSubtreeIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            window.close()
        }
    }
}

private extension AppReplyText {
    var isDone: Bool { if case .done = self { return true }; return false }
}

private extension Result {
    var value: Success? { if case .success(let v) = self { return v }; return nil }
}
#endif
