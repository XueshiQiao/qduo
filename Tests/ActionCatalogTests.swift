import XCTest
import JavaScriptCore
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

    /// The same conversions in a sentence, and what each of them is given.
    private static let sentences: [(text: String, action: String, part: String)] = [
        ("color: #FF8800;", "color", "#FF8800"), ("主色用#1a2b3c这个", "color", "#1a2b3c"), ("背景是 #FFFFFF", "color", "#FFFFFF"), ("字是 #333333 的", "color", "#333333"),
        ("background: #202020", "color", "#202020"), ("fill=\"rgba(255, 136, 0, 0.5)\"", "color", "rgba(255, 136, 0, 0.5)"), ("border: 1px solid #ff8800cc", "color", "#ff8800cc"),
        ("这箱重 150 lbs 左右", "units", "150 lbs"), ("跑了 3.5 miles，累", "units", "3.5 miles"), ("He is 5 ft 10 and thin", "units", "5 ft 10"), ("身高 5'10\" 的人", "units", "5'10\""),
        ("about 6 feet tall", "units", "6 feet"), ("昨天 98.6°F，不烧", "units", "98.6°F"), ("大约 1,200 sq ft 的房子", "units", "1,200 sq ft"), ("桌子长 5 英尺", "units", "5 英尺"),
        ("会议 3pm PST 开始", "timezone", "3pm PST"), ("Let's meet at 10:30 UTC tomorrow", "timezone", "10:30 UTC"), ("2027-07-01 10:30 EDT 截止", "timezone", "2027-07-01 10:30 EDT"),
        ("周四 9:00 am ET 见", "timezone", "9:00 am ET"), ("call at 3pm (PST), ok?", "timezone", "3pm (PST)"), ("定在 14:00 UTC+2。", "timezone", "14:00 UTC+2"),
        ("官网卖 $2,399 起", "currency", "$2,399"), ("只要 $9.99/month", "currency", "$9.99"), ("raised $1.5 billion last year", "currency", "$1.5 billion"), ("大概 300 欧元左右", "currency", "300 欧元"),
        ("票价HK$480，含税", "currency", "HK$480"), ("投了 3000万美元。", "currency", "3000万美元"), ("price: USD 2,399.00 (tax incl.)", "currency", "USD 2,399.00"), ("就 $50 千万别买", "currency", "$50"),
        ("about 20 dollars each", "currency", "20 dollars"), ("$20k+ per month", "currency", "$20k"),
        ("created_at=1767225600", "timestamp", "1767225600"), ("\"createdAt\": 1767225600000,", "timestamp", "1767225600000"), ("时间戳：1767225600", "timestamp", "1767225600"),
        ("exp: 1767225600", "timestamp", "1767225600"), ("created at 1767225600 by me", "timestamp", "1767225600"), ("[1767225600] service started", "timestamp", "1767225600"),
        ("Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.abc-_1", "jwt", "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.abc-_1"),
    ]

    private func taken(_ name: String, _ text: String) -> String? {
        for manifest in Self.manifests.values {
            guard let declared = manifest.actions.first(where: { $0.id == name })?.takes else { continue }
            return TakenPart.parse(declared, path: "takes").0.flatMap { PartFinder.part($0, in: text)?.text }
        }
        return nil
    }

    func testTheConversionsInASentence() {
        for (text, action, part) in Self.sentences {
            XCTAssertTrue(recommended(text).contains(action), "\(text): \(recommended(text))")
            XCTAssertEqual(taken(action, text), part, text)
        }
        // A token is longer than what may be around it.
        let token = "eyJhbGciOiJIUzI1NiJ9." + "eyJ" + String(repeating: "a1B2", count: 150) + ".c2ln"
        XCTAssertEqual(recommended("Authorization: Bearer \(token)"), ["jwt"], "nothing to translate")
    }

    /// What only looks like one. Each of these was thought of as a way a rule could go wrong.
    func testNoConversionInASentence() {
        let conversions: Set<String> = ["color", "units", "timezone", "currency", "timestamp", "jwt"]
        for text in [
            "见 #123456 这个工单", "#decade 话题", "https://example.com/page#a1b2c3 里", "提交 #a1b2c3d 有问题", "从 #FF8800 改成 #FF8801",
            "输入验证码 42 码", "42 码的鞋", "重 150-200 lbs", "5 x 7 inches", "1/2 inch 螺丝", "Savage 2 ft. Drake", "小米 14 MI", "第 3 英里处和第 5 英里处", "3 in the box",
            "9:00 CT 检查", "10:00 PT 课", "10:30-11:00 开会", "2026-12-17 10:00:00 +0800 INFO ok", "3-4pm PST", "il est 10:30 est", "3pm 见",
            "awk '{print $1}'", "echo $1 now", "报价 $20-30", "$20 和 $30", "20-30 美元", "CAD 2026 安装包", "INR 2.5 偏高", "2026 美元指数走势", "公式 $10^5$ 里", "3 欧元区国家", "about $20 trillion",
            "2024 Euro final", "QQ 1234567890", "电话 1234567890 找我", "updated the order 1234567890", "订单号 1767225600000", "https://example.com/?ts=1767225600&a=1", "时间 1767225600 到 1767229200",
            "eyJ 开头的是 JWT",
        ] { XCTAssertTrue(conversions.isDisjoint(with: recommended(text)), "\(text): \(recommended(text))") }
    }

    /// What a rule finds is what the plugin can read: the two are written in
    /// different places.
    func testThePluginsReadWhatIsFound() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let readers = [
            "color": ("convert", "readColor(text) !== null"), "units": ("convert", "convertUnits(text, 'en').includes('=')"),
            "timezone": ("convert", "convertTime(text, 'en').includes('UTC')"), "currency": ("currency", "read(text) && read(text).amount > 0 ? true : false"),
            "timestamp": ("decode", "dates(text, 'en').includes('2026')"), "jwt": ("decode", "text.split('.').length === 3"),
        ]
        for (text, action, part) in Self.sentences {
            let (plugin, question) = try XCTUnwrap(readers[action]), context = try XCTUnwrap(JSContext())
            context.evaluateScript("var module = {}")
            context.evaluateScript(try String(contentsOf: root.appendingPathComponent("plugins/builtin/dev.xueshi.\(plugin)/main.js"), encoding: .utf8))
            context.setObject(part, forKeyedSubscript: "text" as NSString)
            XCTAssertTrue(context.evaluateScript(question)?.toBool() == true && context.exception == nil, "\(text): \(part) \(context.exception?.toString() ?? "")")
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
