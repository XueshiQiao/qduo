import XCTest
import PluginModel
import Conditions

/// What is recommended to somebody who added nothing: everything QDuo can do
/// takes part, and only when the text clearly calls for it (`ActionCatalog`).
final class ActionCatalogTests: XCTestCase {

    private static let manifests: [String: PluginManifest] = {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        var found: [String: PluginManifest] = [:]
        for name in ["dev.xueshi.calc", "dev.xueshi.extract", "dev.xueshi.decode", "dev.xueshi.convert", "dev.xueshi.currency"] {
            guard let data = try? Data(contentsOf: root.appendingPathComponent("plugins/builtin/\(name)/qduo-plugin.json")),
                  let version = SemanticVersion("99.0.0"),
                  let manifest = ManifestReader(qduoVersion: version, ownURLSchemes: []).read(data).manifest else { continue }
            found[name] = manifest
        }
        return found
    }()
    private let chinese = ["zh-Hans"]

    private func missing(_ own: [PopBarActionConfig] = [], switchedOff: Set<String> = [], hasModel: Bool = true) -> [PopBarActionConfig] {
        ActionCatalog.missing(from: own, manifests: Self.manifests, switchedOff: switchedOff, languages: chinese, hasModel: hasModel)
    }

    /// What kind of thing an action does, to name it in a test.
    private func name(_ action: PopBarActionConfig) -> String {
        action.pluginAction ?? action.op ?? URLTemplate.writtenScheme(of: action.url ?? "") ?? (action.kind == .ai ? "ai" : action.kind.rawValue)
    }

    private func recommended(_ text: String, own: [PopBarActionConfig] = [], hasModel: Bool = true, languages: [String] = ["zh-Hans"],
                             isEditable: Bool? = nil) -> [String] {
        let clock = { ProcessInfo.processInfo.systemUptime }
        let evaluator = ConditionEvaluator(now: clock, regex: TimedRegexMatcher(now: clock, onFirstTimeout: { _ in }))
        let facts = AppSelectionFacts(text: text, appBundleID: nil, linkHint: false, isEditable: isEditable)
        let offered = WhenFilter.filter(ActionCatalog.recommendable(missing(own, hasModel: hasModel), manifests: Self.manifests, languages: languages),
                                        manifests: Self.manifests, facts: facts, evaluator: evaluator, runner: { _ in nil }, deadline: clock() + 2)
        let found = SuggestRing.candidates(in: own, offered: offered, manifests: Self.manifests, languages: languages, facts: facts,
                                           evaluator: evaluator, deadline: clock() + 2)
        return SuggestRanker.suggestion(from: found, in: .init(textClass: TextClass.name(of: facts))).actions.map(name)
    }

    func testTheManifestsAreRead() {
        XCTAssertEqual(Self.manifests.count, 5)
    }

    /// Forgotten once: eight actions nobody had asked for were on the ring.
    func testNoPluginThatComesWithQDuoPutsItselfOnTheRing() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("plugins/builtin")
        let shipped = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { !$0.hasPrefix(".") }
        XCTAssertEqual(Set(shipped).subtracting([DefaultActions.calculatorPlugin]), PluginRing.comesWithQDuo)
    }

    func testTheConversions() {
        for (text, wanted) in [
            ("#FF8800", "color"), ("rgba(255, 136, 0, 0.5)", "color"), ("12\n30.5\n7", "sum"), ("$12.00\n$8.50\n", "sum"),
            ("姓名\t年龄\n小明\t12", "tableMarkdown"), ("0 9 * * 1", "cron"), ("*/5 * * * *", "cron"), ("0 9-18/3 * * MON-FRI", "cron"),
            ("5 ft 10", "units"), ("150 lbs", "units"), ("98.6 °F", "units"), ("3pm PST", "timezone"), ("2027-07-01 10:30 ET", "timezone"),
            ("$2,399", "currency"), ("1200 欧元", "currency"),
        ] { XCTAssertEqual(recommended(text).first, wanted, text) }
        XCTAssertTrue(recommended("15 10 1 * 1").contains("cron"), "it reads as a calculation too, so both are there")
        let conversions: Set<String> = ["color", "sum", "tableMarkdown", "tableCSV", "cron", "units", "timezone", "currency"]
        for text in ["#123", "#1234567", "第 42 号", "42", "1 2 3 4 5", "3 * 4 * 5", "5 m", "3 in", "10:30", "3pm", "2399", "¥2,399.00", "第一行\n第二行", "2027-01-08", "if a {\n\tb\n\tc\n}"] {
            XCTAssertTrue(conversions.isDisjoint(with: recommended(text)), "\(text): \(recommended(text))")
        }
    }

    func testWhatATextCallsForWithNothingAdded() {
        XCTAssertEqual(recommended("5L2g5aW977yMUUR1bw=="), ["base64"])
        XCTAssertEqual(recommended("  今天下午开会 "), ["trim"])
        XCTAssertEqual(recommended("\n\n第一段\n第二段\n\n"), ["trim"])
        XCTAssertEqual(recommended(#"{"a": 1, "b": [2, 3]}"#), ["jsonPretty"])
        XCTAssertEqual(recommended("%E4%BD%A0%E5%A5%BD"), ["urlDecode"])
        XCTAssertEqual(recommended(#"\u4f60\u597d"#), ["unicode"])
        XCTAssertEqual(recommended("Tom &amp; Jerry &#39;s").first, "html")
        XCTAssertEqual(recommended("1767240000"), ["timestamp"])
        XCTAssertEqual(recommended("(12+3)*4"), ["calculate"])
        XCTAssertEqual(recommended("│  /Users/me/a/config.toml   │").first, "path")
        XCTAssertEqual(recommended("甲方\n乙方\n甲方"), ["uniqueLines"])
        XCTAssertEqual(recommended("someone@example.com"), ["mailto"])
        XCTAssertTrue(recommended("https://example.com/a?utm_source=x").contains("cleanURL"))
        XCTAssertTrue(recommended("這個問題還沒有解決，我們明天繼續討論。").contains("toSimplified"))
        XCTAssertEqual(recommended("The quick brown fox jumps\nover the lazy dog and runs\naway from the house.", hasModel: false), ["systemTranslate", "joinLines"])
    }

    func testWhatSuitsAnyTextIsNotRecommended() {
        for text in ["好的，我看一下", "今天下午三点开会，别迟到", "设置", "张晓明", "我们今年一共招了 35 个人，比去年多 8 个。", "2026-12-31",
                     "第一行\n第二行\n第三行", "今天下午开会\n", "¥2,399.00"] {
            XCTAssertEqual(recommended(text), [], text)
        }
    }

    /// The system detector's idea of a word; a dictionary is there for it.
    func testOnesOwnChoiceSettlesWhatAPersonDecides() {
        XCTAssertEqual(recommended("serendipity"), ["dict"])
        var word = DefaultActions.ai("单词", "book", "p")
        word.suggest = ActionSuggest(text: "一个英文单词", rule: .object(["lang": "en", "regex": "^[A-Za-z]+$"]), source: .ai).json
        var group = PopBarActionConfig(title: "文字", iconSymbol: "x", kind: .group)
        group.children = [word]
        XCTAssertEqual(recommended("serendipity", own: [group]), ["ai"])
    }

    func testNothingTwice() {
        var own = DefaultActions.transform("整理 JSON", "x", .jsonPretty)
        own.id = "mine"
        XCTAssertFalse(missing([own]).contains { $0.op == "jsonPretty" }, "the same thing under another name")
        XCTAssertFalse(missing([DefaultActions.ai("Base64 解码", "x", "p")]).contains { $0.pluginAction == "base64" }, "the same name")
        XCTAssertFalse(missing([DefaultActions.openURL("浏览器打开", "x", "{text}")]).contains { $0.url == "{text}" })
        let ids = missing().map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertEqual(ids, missing().map(\.id), "the same ids every time")
    }

    func testWhatCannotRunIsLeftOut() {
        XCTAssertFalse(missing(hasModel: false).contains { $0.kind == .ai })
        XCTAssertFalse(missing(switchedOff: ["dev.xueshi.decode"]).contains { $0.plugin == "dev.xueshi.decode" })
    }

    func testAReaderOfTraditionalIsNotOfferedToConvertIt() {
        XCTAssertFalse(recommended("這個問題還沒有解決，我們明天繼續討論。", languages: ["zh-Hant-TW"]).contains("toSimplified"))
    }

    /// Without the process that runs a plugin's conditions, the rule stands alone.
    func testBase64IsToldFromWordsByTheRuleToo() {
        for text in ["serendipity", "AppDelegate", "README", "QDuo-Debug", "hello world", "12345678901234"] {
            XCTAssertFalse(recommended(text).contains("base64"), text)
        }
    }

    func testPluginsThatComeWithQDuoAreNotPutOnTheRing() {
        let declared = Self.manifests["dev.xueshi.decode"]!.actions
        XCTAssertTrue(PluginRing.toAdd(plugin: "dev.xueshi.decode", actions: declared, ring: [], placed: []).add.isEmpty)
        XCTAssertEqual(PluginRing.toAdd(plugin: "com.example.other", actions: declared, ring: [], placed: []).add.count, declared.count)
    }

    // MARK: Going on from a result

    func testSeveralAddressesOrPathsAreChosenFrom() {
        XCTAssertEqual(NextSteps.choices(in: "https://a.com/1\nhttps://b.com/2\n"), ["https://a.com/1", "https://b.com/2"])
        XCTAssertEqual(NextSteps.choices(in: "/a/b.txt\n~/c.txt"), ["/a/b.txt", "~/c.txt"])
        XCTAssertEqual(NextSteps.choices(in: "https://a.com/1"), [])
        XCTAssertEqual(NextSteps.choices(in: "看这里\nhttps://a.com/1"), [])
    }

    func testTheFirstRingCountsUnderAResult() {
        let open = DefaultActions.openURL("打开网址", "link", "{text}")
        let clock = { ProcessInfo.processInfo.systemUptime }
        let evaluator = ConditionEvaluator(now: clock, regex: TimedRegexMatcher(now: clock, onFirstTimeout: { _ in }))
        let facts = AppSelectionFacts(text: "https://example.com/a", appBundleID: nil, linkHint: false)
        func found(_ isForResult: Bool) -> [String] {
            SuggestRing.candidates(in: [open, PopBarActionConfig(title: "c", iconSymbol: "x", kind: .copy)], manifests: [:], languages: chinese,
                                   isForResult: isForResult, facts: facts, evaluator: evaluator, deadline: clock() + 1).map(\.action.title)
        }
        XCTAssertEqual(found(false), [])
        XCTAssertEqual(found(true), ["打开网址"])
    }

    func testTheWholeListUnderAResult() {
        var tools = PopBarActionConfig(id: "tools", title: "工具", iconSymbol: "x", kind: .group)
        tools.children = [DefaultActions.transform("大写", "x", .uppercase), PopBarActionConfig(title: "暂停", iconSymbol: "x", kind: .pause)]
        var translate = DefaultActions.ai("翻译", "x", "p")
        translate.id = "translate"
        translate.children = [DefaultActions.ai("LM", "x", "p")]
        let usable = NextSteps.usable([SuggestRing.button(Suggestion()), tools, translate, PopBarActionConfig(title: "设置", iconSymbol: "x", kind: .settings)])
        XCTAssertEqual(usable.map(\.title), ["工具", "翻译"])
        XCTAssertEqual(usable[0].children.map(\.title), ["大写"])
        XCTAssertEqual(NextOffer(input: "x", all: usable, openGroupID: "translate").openActions.map(\.title), ["翻译", "LM"], "a group that runs is in it itself")
        XCTAssertEqual(NextOffer(input: "x", all: usable, openGroupID: "tools").openActions.map(\.title), ["大写"])
    }

    func testLaterOnesGoBehind() {
        let shown = [DefaultActions.ai("a", "x", "a"), DefaultActions.ai("b", "x", "b")]
        XCTAssertEqual(NextSteps.adding([shown[1], DefaultActions.ai("c", "x", "c"), DefaultActions.ai("d", "x", "d")], to: shown).map(\.title), ["a", "b", "c"])
    }
}
