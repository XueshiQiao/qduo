#if DEBUG
import AppKit
import SwiftUI
import Conditions

/// `--suggest-selftest <report folder>` (Debug builds only; run it with
/// scripts/suggest-selftest.py, which keeps the config file safe).
///
/// Has the user's real default model write the conditions of made-up actions,
/// then asks each rule about texts the model never saw, and draws the editor's
/// sections and the Actions page off screen. No popup, no window on screen.
///
/// A model may answer a little differently every time: what is checked is that
/// the answers are usable and most of the unseen texts come out right.
@MainActor
enum SuggestSelfTest {

    private struct Trial {
        let action: PopBarActionConfig
        /// Unseen texts. A sentence without a rule counts as neither.
        let fitting: [String]
        let unfitting: [String]
    }

    private static var trials: [Trial] {
        typealias D = DefaultActions
        var color = PopBarActionConfig(title: "预览颜色 #RRGGBB", iconSymbol: "paintpalette", kind: .script)
        color.script = "true"
        return [
            Trial(action: D.ai("单词讲解", "book", "用户会给你一个英文单词。给出音标、词性、中文意思和两个例句。"),
                  fitting: ["serendipity", "meticulous", "Ubiquitous"],
                  unfitting: ["今天下午开会", "https://example.com/a", "The quarterly report has been postponed until next Monday because of the holiday.", "12.5"]),
            Trial(action: D.ai("日译中", "character.bubble", "把用户的日文翻译成自然的简体中文，只输出译文。"),
                  fitting: ["ご注文の商品は本日発送いたしました。", "お疲れ様です"],
                  unfitting: ["今天下午三点开会", "See you tomorrow", "git status"]),
            Trial(action: D.ai("讲解 SQL", "cylinder", "Explain the SQL query step by step and point out slow parts."),
                  fitting: ["SELECT id, name FROM users WHERE age > 18", "update orders set paid = 1 where id = 7"],
                  unfitting: ["请选择一个选项", "Please select a file from the list.", "print(\"hi\")"]),
            Trial(action: D.ai("分析报错", "ladybug", "用户会贴一段程序的报错或堆栈。说明原因，再给出怎么修。"),
                  fitting: ["TypeError: Cannot read properties of undefined (reading 'map')\n    at List (List.jsx:18:23)"],
                  unfitting: ["今天天气不错", "Could you send me the slides?"]),
            Trial(action: D.ai("写提交说明", "arrow.triangle.branch", "Write a one-line git commit message for this diff."),
                  fitting: ["diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1 +1 @@\n-old\n+new"],
                  unfitting: ["今天下午开会", "The difference between the two is small."]),
            Trial(action: D.openURL("查快递", "shippingbox", "https://www.kuaidi100.com/?nu={text}"),
                  fitting: ["SF1234567890123", "75312345678901"], unfitting: ["你好", "See you tomorrow", "3.14"]),
            Trial(action: color, fitting: ["#FF8800", "#1a2b3c"], unfitting: ["hello", "# 标题", "1234"]),
            Trial(action: D.openURL("豆瓣电影", "film", "https://search.example.com/movie?q={text}"), fitting: [], unfitting: ["(12+3)*4", "今天下午三点开会，别迟到"]),
            Trial(action: D.ai("改得更礼貌", "hand.wave", "把用户的话改得更礼貌，保持原来的语言和意思，只输出改好的文字。"), fitting: [], unfitting: ["(12+3)*4"]),
        ]
    }

    static func run(state: AppState, report: String) {
        Task { @MainActor in
            let passed = await steps(state: state, report: report)
            print(passed ? "ALL PASSED" : "FAILED")
            exit(passed ? 0 : 1)
        }
    }

    private static func steps(state: AppState, report: String) async -> Bool {
        favourInHistory("t5")
        drawPages(state: state, report: report)
        guard let config = state.llm.defaultConfig() else { print("FAIL no default model with a key"); return false }
        print("note model \(config.provider) / \(config.model)")
        let real = SuggestService.writer(llm: state.llm, config: config)
        var right = 0, asked = 0, unusable = 0
        await withTaskGroup(of: (Trial, Result<SuggestWriter.Outcome, Error>, TimeInterval).self) { group in
            for trial in trials {
                let talk = report + "/talk-\(trial.action.title.filter { $0.isLetter }).txt"
                try? FileManager.default.removeItem(atPath: talk)
                group.addTask {
                    // Every question and reply, to see why a rule was refused.
                    let writer = SuggestWriter(ask: { system, user in
                        let reply = try await real.ask(system, user)
                        let before = (try? String(contentsOfFile: talk, encoding: .utf8)) ?? ""
                        try? (before + "ASKED\n\(user)\n\nANSWERED\n\(reply)\n\n").write(toFile: talk, atomically: true, encoding: .utf8)
                        return reply
                    }, sentenceLanguage: real.sentenceLanguage)
                    let started = ProcessInfo.processInfo.systemUptime
                    let result: Result<SuggestWriter.Outcome, Error>
                    do { result = .success(try await writer.write(for: trial.action)) } catch { result = .failure(error) }
                    return (trial, result, ProcessInfo.processInfo.systemUptime - started)
                }
            }
            for await (trial, result, seconds) in group {
                let name = "\(trial.action.title) (\(String(format: "%.1f", seconds)) s)"
                switch result {
                case .failure(let error):
                    unusable += 1
                    print("FAIL \(name): \(SuggestService.words(for: error))")
                case .success(.general):
                    print("note \(name): general")
                case .success(.written(let suggest)):
                    print("note \(name): \(suggest.text)\n     rule \(suggest.rule?.prettyText.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ") ?? "none")")
                    guard suggest.rule != nil else { continue }
                    for (texts, wanted) in [(trial.fitting, SuggestVerdict.fits), (trial.unfitting, .doesNotFit)] {
                        for text in texts {
                            asked += 1
                            let verdict = judge(suggest, text)
                            if verdict == wanted { right += 1 } else { print("     wrong: \(text.prefix(60)) → \(verdict)") }
                        }
                    }
                }
            }
        }
        print("note unseen texts right \(right)/\(asked), unusable answers \(unusable)/\(trials.count)")
        try? await Task.sleep(nanoseconds: 1_500_000_000)   // the pictures
        return unusable == 0 && asked > 0 && Double(right) / Double(asked) >= 0.85
    }

    private static func judge(_ suggest: ActionSuggest, _ text: String) -> SuggestVerdict {
        let clock = { ProcessInfo.processInfo.systemUptime }
        return SuggestJudge.verdict(.fits(suggest), facts: AppSelectionFacts(text: text, appBundleID: nil, linkHint: false, isEditable: true),
                                    evaluator: ConditionEvaluator(now: clock, regex: TimedRegexMatcher(now: clock, onFirstTimeout: { _ in })),
                                    deadline: clock() + 0.5)
    }

    /// Twenty runs of an action inside a group, so the page has a hint to draw.
    /// Only into a history of the self-test's own.
    private static func favourInHistory(_ id: String) {
        guard ProcessInfo.processInfo.environment["QDUO_HISTORY_DB"] != nil else { return }
        for minute in 0..<20 {
            HistoryStore.shared.insert(HistoryRecord(
                createdAt: Date().addingTimeInterval(-60 * Double(minute)), trigger: "selection", appBundleID: nil, appName: nil,
                actionID: id, actionKind: "transform", actionTitle: "x", actionSymbol: "x", actionJSON: "{}", category: "text",
                input: "x", outcomeType: "text", output: "x", extras: [:], deliverMode: nil, delivered: nil, status: "ok"))
        }
    }

    // MARK: - Pictures

    private static func drawPages(state: AppState, report: String) {
        var word = DefaultActions.ai("单词讲解", "book", "Explain the word")
        word.suggest = ActionSuggest(text: "选中的是一两个英文单词", rule: .object(["lang": "en", "length": .object(["max": 30]), "lines": .object(["max": 1])]),
                                     fitting: ["serendipity"], unfitting: ["今天开会"], source: .ai, madeFrom: word.suggestFingerprint).json
        word.when = .object(["not": .object(["app": "com.apple.Terminal"])])
        var complex = word
        complex.suggest = ActionSuggest(text: "选中的是网址或英文长句", rule: .object(["any": .array([.object(["is": "url"]), .object(["lang": "en", "length": .object(["min": 40])])])]),
                                        source: .user, madeFrom: "old").json
        complex.when = nil
        let json = DefaultActions.transform("格式化 JSON", "curlybraces", .jsonPretty)
        let plain = DefaultActions.ai("我的动作", "star", "Do something")
        for (name, action, text) in [("own", word, "serendipity"), ("stale", complex, "hello"), ("builtin", json, #"{"a": 1}"#), ("general", plain, "")] {
            render(AnyView(Form {
                SuggestSection(action: .constant(action), llm: state.llm, showsRule: true, tryText: text)
                WhenSection(action: .constant(action))
            }.formStyle(.grouped).frame(width: 470, height: 820)), to: report + "/editor-\(name).png")
        }
        render(AnyView(ActionEditorView(action: word, llm: state.llm, onSave: { _ in }, onCancel: {})), to: report + "/editor-whole.png")
        render(AnyView(ActionsPage(actions: state.actions, llm: state.llm).frame(width: 700, height: 900)), to: report + "/actions-page.png")
    }

    private static func render(_ view: AnyView, to path: String) {
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            host.layoutSubtreeIfNeeded()
            guard let picture = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: picture)
            try? picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            window.orderOut(nil)
        }
    }
}
#endif
