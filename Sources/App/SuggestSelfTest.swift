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
        /// Words of the user's own, which the model only turns into a rule.
        var sentence: String?
    }

    private static var trials: [Trial] {
        typealias D = DefaultActions
        var color = PopBarActionConfig(title: "预览颜色 #RRGGBB", iconSymbol: "paintpalette", kind: .script)
        color.script = "true"
        // A matter of form if there ever was one; it came back without a rule,
        // and so was left to Jev (user 2027-01-01).
        var blank = PopBarActionConfig(title: "去空行", iconSymbol: "text.line.first.and.arrowtriangle.forward", kind: .script)
        blank.script = "awk 'NF'"
        var blankToo = blank
        blankToo.title = "去掉多余空行"
        let withBlanks = ["第一段\n\n第二段\n\n第三段", "a = 1\n\n\nb = 2\n\nc = 3"], withoutBlanks = ["今天下午开会", "第一行\n第二行", "https://example.com/a", "serendipity"]
        return [
            Trial(action: blank, fitting: withBlanks, unfitting: withoutBlanks),
            Trial(action: blankToo, fitting: withBlanks, unfitting: withoutBlanks, sentence: "选中文字包含多处空行"),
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
            Trial(action: D.openURL("豆瓣电影", "film", "https://search.example.com/movie?q={text}"), fitting: [], unfitting: ["(12+3)*4", "今天下午三点开会，别迟到", "收货地址", "李雷", "我的订单"]),
            Trial(action: D.ai("改得更礼貌", "hand.wave", "把用户的话改得更礼貌，保持原来的语言和意思，只输出改好的文字。"), fitting: [], unfitting: ["(12+3)*4"]),
        ]
    }

    static func run(state: AppState, report: String) {
        Task { @MainActor in
            let isButton = ProcessInfo.processInfo.environment["QDUO_SUGGEST_PART"] == "button"
            let passed = isButton ? await button(state: state, report: report) : await steps(state: state, report: report)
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
                    do { result = .success(try await writer.write(for: trial.action, sentence: trial.sentence)) } catch { result = .failure(error) }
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

    // MARK: - The button on the ring and the bar

    /// A recommendation that comes while the bar is open: it grows out of the left
    /// end, and not one pixel of the other buttons moves.
    private static func late(state: AppState, report: String) async -> Bool {
        let session = PopBarSession(llm: state.llm)
        let panel = session.panel
        let actions = state.actions.actions.filter { !$0.isSuggestGroup }
        let screen = NSScreen.main?.visibleFrame ?? .zero
        func picture() -> NSBitmapImageRep? {
            guard let view = NSApp.windows.first(where: { $0.isVisible && $0.frame == panel.frameOnScreen })?.contentView,
                  let drawn = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
            view.layoutSubtreeIfNeeded()
            view.cacheDisplay(in: view.bounds, to: drawn)
            return drawn
        }
        panel.hideForSelfTest()
        panel.model.style = .capsule
        session.show(text: "霸王别姬", url: nil, source: nil, anchor: CGPoint(x: screen.midX, y: screen.midY), actions: actions)
        panel.model.style = .capsule
        panel.refreshActions(actions)
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        guard let old = panel.frameOnScreen, let before = picture() else { print("FAIL the bar did not open"); return false }
        panel.replaceSuggestions(SuggestRing.button(Suggestion(actions: [DefaultActions.openURL("豆瓣评分", "film", "https://www.douban.com/search?q={text}")])))
        // At once, not a pass later: a frame in between would be seen as a jump.
        let new = panel.frameOnScreen ?? .zero
        let after = picture()
        var moved = 0, compared = 0
        if let after {
            let shift = after.pixelsWide - before.pixelsWide
            // Without the left end, whose rounded corner is the new button's now.
            for x in stride(from: 60, to: before.pixelsWide, by: 3) { for y in stride(from: 0, to: min(before.pixelsHigh, after.pixelsHigh), by: 3) {
                guard let a = before.colorAt(x: x, y: y) else { continue }
                compared += 1
                // A button is not a whole number of pixels wide: half of one is rounding.
                let isThere = (-1...1).contains { near in
                    guard let b = after.colorAt(x: x + shift + near, y: y) else { return false }
                    return abs(a.redComponent - b.redComponent) + abs(a.alphaComponent - b.alphaComponent) <= 0.15
                }
                if !isThere { moved += 1 }
            } }
            for (name, drawn) in [("before", before), ("after", after)] {
                try? drawn.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: report + "/late-\(name).png"))
            }
        }
        session.teardown()
        if await !lateOnRing(state: state, report: report) { return false }
        let isRight = new.maxX == old.maxX && new.minX < old.minX && new.minY == old.minY && compared > 500 && moved * 100 < compared
        print("\(isRight ? "PASS" : "FAIL") a late recommendation moves no button: \(Int(old.minX))…\(Int(old.maxX)) → \(Int(new.minX))…\(Int(new.maxX)), \(moved) of \(compared) points differ")
        return isRight
    }

    /// An answer while the ring is up, drawn as it comes: to a ring with nothing
    /// recommended, and to one with something.
    private static func lateOnRing(state: AppState, report: String) async -> Bool {
        var passed = true
        let screen = NSScreen.main?.visibleFrame ?? .zero
        for (name, text, wanted) in [("empty", "霸王别姬", 1), ("more", "The Godfather Part II is on tonight, and the sequel is better.", 3)] {
            guard let (actions, worked) = await resolved(state.actions.actions, text) else { return false }
            let session = PopBarSession(llm: state.llm)
            let panel = session.panel
            panel.hideForSelfTest()
            session.show(text: text, url: nil, source: nil, // Not where the one before it was: pictures are found by their place.
                         anchor: CGPoint(x: screen.midX + (NSEvent.mouseLocation.x > screen.midX ? -1 : 1) * (name == "empty" ? 350 : 650), y: screen.midY), actions: actions)
            var wasTouched = false
            func shoot(_ step: String) {
                // Somebody may be using the Mac, and a ring under the pointer answers to it.
                if panel.frameOnScreen?.contains(NSEvent.mouseLocation) == true { wasTouched = true }
                guard let view = NSApp.windows.first(where: { $0.isVisible && $0.frame == panel.frameOnScreen })?.contentView,
                      let drawn = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                view.cacheDisplay(in: view.bounds, to: drawn)
                try? drawn.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: report + "/ring-\(name)-\(step).png"))
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
            shoot("before")
            let before = worked.suggestion.actions.map(\.id)
            session.add(worked.questions.mapValues { (name == "empty" ? $0.contains("电影") : $0 == BuiltinSuggest.questions["appointment"]) ? 0.99 : 0 }, to: worked)
            for step in ["060", "180", "400", "900"] {
                try? await Task.sleep(nanoseconds: step == "900" ? 500_000_000 : step == "400" ? 220_000_000 : step == "180" ? 120_000_000 : 60_000_000)
                shoot(step)
            }
            let button = panel.model.actions.first(where: \.isSuggestGroup)
            let after = button.map { [$0.toRun.id] + $0.children.map(\.id) } ?? []
            let isRight = Array(after.prefix(before.count)) == before && after.count >= min(wanted, before.count + 1) && after.count > before.count
            print("\(isRight ? "PASS" : "FAIL") an answer to a ring with \(before.count) recommended: \(after.count) now\(wasTouched ? ", with the pointer over it" : "")")
            if !isRight { passed = false }
            session.teardown()
        }
        return passed
    }

    /// Made-up selections, and the kind of action that should come up for each;
    /// nil = nothing. What comes up is printed by name.
    private static let sentenceWithAddress = "看看https://example.com/docs/getting-started/installation?lang=zh-Hans不错"
    private static let sentenceWithPath = "看看 ~/.config/qduo/config.json 这个文件"
    private static let selections: [(String, Bool)] = [
        ("serendipity", true), ("お疲れ様です。明日の会議は三時からです。", true), ("(12+3)*4", true), (#"{"a":1,"b":[2,3]}"#, true),
        ("The battery drains faster after the latest update, and nobody knows why.", true), ("https://example.com/a?utm_source=x&id=3", true),
        ("5L2g5aW977yMUUR1bw==", true), ("│  ~/.config/qduo/config.json     │", true), ("  首尾有空白的一句话  ", true), ("1767240000", true),
        ("~/.config/qduo/config.json", true), ("~/.config/qduo/", true), ("/no/such/file.txt", false), ("let total = prices.reduce(0, +)\nprint(total)", true),
        ("霸王别姬", true), ("上海虹桥火车站", true), ("好的，我看一下", false), ("设置", false), ("今天下午三点开会，别迟到", true),
        ("#FF8800", true), ("3pm PST", true), ("$2,399", true), ("0 9 * * 1", true), ("12\n30.5\n7", true), ("zsh: command not found: brew", true),
        ("SF1234567890123", true), ("CA981", true),
        (sentenceWithAddress, true), ("您的快递 773012345678901 已发出", true), ("您乘坐的 CA1234 次航班延误", true), ("订单号 773012345678901", false),
        ("联系 someone@example.com 谢谢", true), (sentenceWithPath, true), (#"2026-12-17 INFO resp={"code":0,"data":{"id":1}} cost=12ms"#, true),
        ("官网卖 $2,399 起", true), ("color: #FF8800;", true), ("created_at=1767225600", true), ("这箱重 150 lbs 左右", true), ("会议 3pm PST 开始", true),
        ("Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.abc-_1", true),
        ("见 #123456 这个工单", false), ("电话 1234567890 找我", false), ("42 码的鞋", false), ("/home/me/app.log 里有", false),
    ]

    /// With the actions in the config and a copy of the history: what each
    /// selection brings up, how long it took, Jev's answers, and pictures of
    /// every style. A key for Jev comes in on standard input.
    private static func button(state: AppState, report: String) async -> Bool {
        if let key = readLine(strippingNewline: true), !key.isEmpty { SuggestEngine.shared.useForSelfTest(key: key) }
        await SuggestEngine.shared.loadForSelfTest(llm: state.llm)
        // The plugins QDuo ships, in the self-test's own folder.
        PluginRuntime.shared.start(llm: state.llm, actions: state.actions)
        let shippedCount = PluginRing.comesWithQDuo.count + 1 // and the calculator
        for _ in 0..<200 where PluginRuntime.shared.model.plugins.filter({ $0.state == .ready }).count < shippedCount { try? await Task.sleep(nanoseconds: 50_000_000) }
        print("note plugins: \(PluginRuntime.shared.model.plugins.map { "\($0.id.rawValue) \($0.state)" }.joined(separator: ", "))")
        print("note habits from \(SuggestEngine.shared.habits.uses.count) runs")
        var passed = true
        var shown: [String: ([PopBarActionConfig], SuggestWorked)] = [:]
        for (text, wantsAny) in selections {
            let started = ProcessInfo.processInfo.systemUptime
            guard var (actions, worked) = await resolved(state.actions.actions, text) else { print("FAIL nothing came back"); return false }
            let taken = (ProcessInfo.processInfo.systemUptime - started) * 1000
            var jev = ""
            let asked = ProcessInfo.processInfo.systemUptime
            if let answers = await SuggestEngine.shared.askJev(about: text, for: worked) {
                jev = ", jev \(Int((ProcessInfo.processInfo.systemUptime - asked) * 1000)) ms " + answers.values.map { String(format: "%.2f", $0) }.joined(separator: "/")
                worked = worked.answered(answers)
                if let index = actions.firstIndex(where: \.isSuggestGroup) { actions[index] = SuggestRing.button(worked.suggestion) }
                else if !worked.suggestion.actions.isEmpty { actions.insert(SuggestRing.button(worked.suggestion), at: 0) }
            }
            shown[text] = (actions, worked)
            let names = worked.suggestion.actions.map(\.title).joined(separator: " / ")
            print("note \(text.prefix(24)) [\(worked.context.textClass)] → \(names.isEmpty ? "nothing" : names)\(worked.suggestion.isClear ? " (opens)" : ""), \(String(format: "%.1f", taken)) ms\(jev)")
            let wanted = names.isEmpty && !PopBarPreferences.style.isWheel ? 0 : 1
            if actions.filter(\.isSuggestGroup).count != wanted { print("FAIL the button"); passed = false }
            if names.isEmpty == wantsAny { print("     unexpected"); if !wantsAny { passed = false } }
        }
        if await !walk(state: state, report: report) { passed = false }
        if await !late(state: state, report: report) { passed = false }
        for style in PopBarStyle.allCases {
            for (name, text) in [("word", "serendipity"), ("one", "霸王别姬"), ("nothing", "好的，我看一下"), ("file", "~/.config/qduo/config.json"), ("code", "let total = prices.reduce(0, +)\nprint(total)"), ("part", sentenceWithAddress), ("path", sentenceWithPath)] {
                guard let (actions, worked) = shown[text] else { continue }
                let model = PopBarPanelModel()
                model.loadAppearance()
                model.style = style
                model.drawsDonutInline = true
                model.actions = SuggestRing.placing(worked.suggestion, in: actions, isLast: false, keepsEmpty: style.isWheel, manifests: [:])
                model.opensSuggestions = worked.suggestion.isClear
                render(AnyView(PopBarContentView(model: model).padding(20)), to: report + "/button-\(style.rawValue)-\(name).png")
                let button = SuggestRing.button(worked.suggestion)
                if style == .capsule, button.hasChildren {
                    render(AnyView(CapsuleSubmenuView(items: button.children, lead: button, model: CapsuleSubmenuModel()).padding(20)),
                           to: report + "/dropdown-\(name).png")
                }
            }
        }
        render(AnyView(ActionsPage(actions: state.actions, llm: state.llm).frame(width: 700, height: 1500)), to: report + "/actions-page.png")
        let json = PopBarPanelModel()
        json.style = .capsule
        json.resultForm = .json
        json.streamingText = (try? TextTransform.jsonPretty.apply(#"{"name":"QDuo","price":25,"tags":["mac","tool"]}"#).get()) ?? "failed"
        json.phase = .result(json.streamingText)
        render(AnyView(PopBarContentView(model: json).padding(20)), to: report + "/result-json.png")
        render(AnyView(SuggestPage(actions: state.actions, llm: state.llm).frame(width: 700, height: 760)),
               to: report + "/settings-section.png")
        render(AnyView(SuggestOverviewView(actions: state.actions, llm: state.llm, onClose: {}, text: "")), to: report + "/overview-list.png")
        render(AnyView(PluginsPage(actions: state.actions).frame(width: 700, height: 620)), to: report + "/plugins-page.png")
        render(AnyView(AISetupPage(framesPlugins: true).frame(width: 700, height: 620)), to: report + "/ai-setup-plugins.png")
        render(AnyView(AISetupPage().frame(width: 700, height: 1400)), to: report + "/ai-setup.png")
        render(AnyView(SuggestOverviewView(actions: state.actions, llm: state.llm, onClose: {}, text: "serendipity")), to: report + "/overview-answer.png")
        try? await Task.sleep(nanoseconds: 2_500_000_000)
        return passed
    }

    /// From result to result and back, in a session whose window never comes up.
    private static func walk(state: AppState, report: String) async -> Bool {
        var passed = true
        func check(_ name: String, _ isRight: Bool, _ seen: String) { print((isRight ? "PASS " : "FAIL ") + name + (isRight ? "" : ": " + seen)); if !isRight { passed = false } }
        let session = PopBarSession(llm: state.llm)
        let model = session.panel.model
        func settle(_ isDone: () -> Bool) async { for _ in 0..<100 where !isDone() { try? await Task.sleep(nanoseconds: 20_000_000) } }
        let address = "https://example.com/a?id=3&utm_source=news"
        session.refreshSelection(text: address, url: nil, source: nil, all: state.actions.actions)
        session.runAction(DefaultActions.transform("去掉参数", "link", .cleanURL))
        await settle { model.next != nil }
        let first = model.streamingText
        check("a result is an input too", model.next?.input == "https://example.com/a?id=3", model.next?.input ?? "nothing")
        print("note after \(first): \(model.next?.suggested.map(\.title).joined(separator: " / ") ?? "")")
        check("something suits it", model.next?.suggested.isEmpty == false, "nothing")
        check("no way back yet", !model.canGoBack, "there is")
        render(AnyView(PopBarContentView(model: model).padding(20)), to: report + "/next-row.png")
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        model.next?.showsAll = true
        model.next?.openGroupID = model.next?.all.first { $0.hasChildren && $0.id != ActionCatalog.moreID }?.id
        render(AnyView(PopBarContentView(model: model).padding(20)), to: report + "/next-all.png")
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        let bar = PopBarPanelModel()
        bar.style = .capsule
        bar.actions = state.actions.actions
        let rings = [focusRings(in: AnyView(PopBarContentView(model: model))), focusRings(in: AnyView(PopBarContentView(model: bar))),
                     focusRings(in: AnyView(CapsuleSubmenuView(items: bar.actions, model: CapsuleSubmenuModel())))]
        // The plain button shows that the count finds them.
        check("no focus ring in the popup", rings == [0, 0, 0] && focusRings(in: AnyView(Button("x") {}.buttonStyle(.plain))) > 0, "\(rings)")
        session.goOn(with: DefaultActions.transform("编码", "percent", .urlEncode))
        await settle { model.next != nil && model.streamingText != first }
        check("the next action gets the result", model.streamingText == "https:%2F%2Fexample.com%2Fa%3Fid%3D3", model.streamingText)
        check("there is a way back", model.canGoBack, "there is none")
        session.goBack()
        check("back at the first result", model.streamingText == first && !model.canGoBack && model.next?.input == first, model.streamingText)
        // An action that takes an address, on a sentence with one in it.
        var cleaning = DefaultActions.transform("去掉参数", "link", .cleanURL)
        cleaning.takes = "url"
        session.refreshSelection(text: "看看\(address)不错", url: nil, source: nil, all: state.actions.actions)
        session.runAction(cleaning)
        await settle { model.next != nil && model.streamingText == first }
        check("the action gets the address alone", model.streamingText == first, model.streamingText)
        check("replacing keeps the words around it", session.writtenForSelfTest(first) == "看看\(first)不错", session.writtenForSelfTest(first))
        session.goOn(with: DefaultActions.transform("大写", "textformat", .uppercase))
        await settle { model.next != nil && model.streamingText != first }
        check("so does a step further", session.writtenForSelfTest("X") == "看看X不错" && model.streamingText == first.uppercased(), session.writtenForSelfTest("X"))
        session.goBack()
        check("and back again", session.writtenForSelfTest("X") == "看看X不错", session.writtenForSelfTest("X"))
        // A plugin's button runs something else on the same text.
        session.runPluginButton(DefaultActions.transform("大写", "textformat", .uppercase), action: "more", data: nil)
        await settle { model.streamingText == address.uppercased() }
        check("a button gets the same address", model.streamingText == address.uppercased() && session.writtenForSelfTest("X") == "看看X不错", model.streamingText)
        session.runAction(DefaultActions.transform("大写", "textformat", .uppercase))
        await settle { model.streamingText.hasPrefix("看看HTTPS") }
        check("one that takes no part gets all of it", model.streamingText == "看看\(address.uppercased())不错" && session.writtenForSelfTest("X") == "X", model.streamingText)
        // A path is looked for in the background, and then goes the same way.
        var loud = DefaultActions.transform("大写", "textformat", .uppercase)
        loud.takes = "path"
        session.refreshSelection(text: sentenceWithPath, url: nil, source: nil, all: state.actions.actions)
        session.runAction(loud)
        await settle { model.streamingText.hasPrefix("~/.CONFIG") }
        check("the action gets the path alone", model.streamingText == "~/.CONFIG/QDUO/CONFIG.JSON" && session.writtenForSelfTest("X") == "看看 X 这个文件", model.streamingText)
        var previewed: URL?
        session.onQuickLook = { previewed = $0 }
        session.runAction(PopBarActionConfig(title: "预览", iconSymbol: "eye", kind: .quickLook))
        await settle { previewed != nil }
        check("the file in the sentence is previewed", previewed?.path == NSHomeDirectory() + "/.config/qduo/config.json", previewed?.path ?? "nothing")
        // Of two clicks the last one counts, also when the first still looks.
        session.runAction(loud)
        session.runAction(DefaultActions.transform("编码", "percent", .urlEncode))
        await settle { model.streamingText.contains("%20") }
        try? await Task.sleep(nanoseconds: 200_000_000)
        check("a later click wins", model.streamingText.contains("%20") && session.writtenForSelfTest("X") == "X", model.streamingText)
        session.refreshSelection(text: #"resp={"a":1,"b":[2]} ok"#, url: nil, source: nil, all: state.actions.actions)
        session.runAction(DefaultActions.transform("JSON", "curlybraces", .jsonPretty))
        await settle { model.streamingText.hasPrefix("{\n") }
        check("JSON out of a line of a log", model.streamingText.hasPrefix("{\n") && session.writtenForSelfTest("X") == "resp=X ok", model.streamingText)
        let sentence = "您的快递 SF1234567890123 已发出，详情见 https://example.com/a?id=3 ，" + String(repeating: "请注意查收。", count: 20)
        var times: [TimeInterval] = []
        for round in 0..<10 {
            let started = ProcessInfo.processInfo.systemUptime
            guard let (_, worked) = await resolved(state.actions.actions, sentence) else { break }
            times.append(ProcessInfo.processInfo.systemUptime - started)
            if round == 0 { print("note recommended: \(worked.suggestion.actions.map { "\($0.title) — \($0.suggestReason ?? "")" })") }
        }
        print("note working out \(sentence.count) characters took \(times.map { String(Int($0 * 1000)) }.joined(separator: " ")) ms")
        // Results that are pictures.
        var colour = PopBarActionConfig(title: "颜色", iconSymbol: "paintpalette", kind: .plugin)
        colour.plugin = "dev.xueshi.convert"
        colour.pluginAction = "color"
        for (name, action, text) in [("qr", PopBarActionConfig(title: "二维码", iconSymbol: "qrcode", kind: .qrCode), first), ("colour", colour, "#FF8800")] {
            session.refreshSelection(text: text, url: nil, source: nil, all: state.actions.actions)
            session.runAction(action)
            await settle { model.pluginImage != nil && !model.streamingText.isEmpty }
            check("a picture for \(name)", model.pluginImage != nil, model.streamingText)
            render(AnyView(PopBarContentView(model: model).padding(20)), to: report + "/result-\(name).png")
            try? await Task.sleep(nanoseconds: 1_200_000_000)
        }
        session.teardown()
        return passed
    }

    private static func resolved(_ actions: [PopBarActionConfig], _ text: String) async -> ([PopBarActionConfig], SuggestWorked)? {
        await withCheckedContinuation { continuation in
            WhenGate.shared.resolve(actions, text: text, appBundleID: nil, linkHint: false, isEditable: nil,
                                    request: SuggestEngine.shared.request(for: actions)) { shown, worked in
                continuation.resume(returning: worked.map { (shown, $0) })
            }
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
        for (name, text) in [("list", ""), ("answer", "serendipity")] {
            render(AnyView(SuggestOverviewView(actions: state.actions, llm: state.llm, onClose: {}, text: text)), to: report + "/overview-\(name).png")
        }
        render(AnyView(ActionsPage(actions: state.actions, llm: state.llm).frame(width: 700, height: 900)), to: report + "/actions-page.png")
    }

    /// How many views that draw a keyboard focus ring are in there.
    private static func focusRings(in view: AnyView) -> Int {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 900, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        func count(_ view: NSView) -> Int { (String(describing: type(of: view)).contains("FocusRing") ? 1 : 0) + view.subviews.map(count).reduce(0, +) }
        return count(host)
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
