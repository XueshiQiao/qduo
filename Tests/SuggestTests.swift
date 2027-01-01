import XCTest
import PluginModel
import Conditions

/// `suggest`: how it is stored, what applies without it, what it says about a
/// selection, and how a model writes it (issue #41, section 7).
final class SuggestTests: XCTestCase {

    private func action(_ json: String) throws -> PopBarActionConfig {
        try JSONDecoder().decode(PopBarActionConfig.self, from: Data(json.utf8))
    }

    private func verdict(_ setting: SuggestSetting, _ text: String, editable: Bool? = nil, app: String? = nil) -> SuggestVerdict {
        let clock = { ProcessInfo.processInfo.systemUptime }
        return SuggestJudge.verdict(setting, facts: AppSelectionFacts(text: text, appBundleID: app, linkHint: false, isEditable: editable),
                                    evaluator: ConditionEvaluator(now: clock, regex: TimedRegexMatcher(now: clock, onFirstTimeout: { _ in })),
                                    deadline: clock() + 1)
    }

    // MARK: Stored form

    func testRoundTripKeepsWhatThisBuildDoesNotKnow() throws {
        let json = """
        { "id": "a", "title": "Words", "kind": "ai", "prompt": "Explain", "suggest": {
            "text": "一两个英文单词", "rule": { "lang": "en", "length": { "max": 30 } },
            "examples": { "yes": ["serendipity"], "no": ["今天开会"] }, "source": "ai", "madeFrom": "abc", "future": [1, 2] } }
        """
        let read = try action(json)
        let back = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(read))
        XCTAssertEqual(back[path: "suggest"], try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))[path: "suggest"])
        guard case .fits(let suggest) = SuggestSetting(read.suggest) else { return XCTFail() }
        XCTAssertEqual(suggest.text, "一两个英文单词")
        XCTAssertEqual(suggest.fitting, ["serendipity"])
        XCTAssertEqual(suggest.unfitting, ["今天开会"])
        XCTAssertEqual(SuggestSetting.fits(suggest).json, read.suggest)
    }

    func testTheThreeSettings() {
        XCTAssertEqual(SuggestSetting(nil), .general)
        XCTAssertEqual(SuggestSetting(.object([:])), .general)
        XCTAssertEqual(SuggestSetting(.bool(true)), .general)
        XCTAssertEqual(SuggestSetting(.bool(false)), .never)
        XCTAssertNil(SuggestSetting.general.json)
        XCTAssertEqual(SuggestSetting.never.json, .bool(false))
        XCTAssertNil(SuggestSetting.fits(ActionSuggest()).json)
    }

    func testAnActionWithoutItWritesNoKey() throws {
        let back = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(DefaultActions.searchAction()))
        XCTAssertNil(back[path: "suggest"])
    }

    func testStaleAfterTheActionChanges() throws {
        var a = DefaultActions.ai("Words", "book", "Explain this word")
        XCTAssertFalse(a.suggestIsStale)
        a.suggest = ActionSuggest(text: "a word", source: .ai, madeFrom: a.suggestFingerprint).json
        XCTAssertFalse(a.suggestIsStale)
        a.title = "New name"
        a.iconSymbol = "star"
        XCTAssertFalse(a.suggestIsStale, "a name says nothing new when there is a prompt")
        a.prompt = "Translate into French"
        XCTAssertTrue(a.suggestIsStale)
        var script = PopBarActionConfig(title: "Ticket", iconSymbol: "terminal", kind: .script)
        let before = script.suggestFingerprint
        script.title = "Count"
        XCTAssertNotEqual(before, script.suggestFingerprint, "a script's name is all that says what it is for")
    }

    // MARK: Built in

    func testWhatAppliesWithoutASetting() {
        func setting(_ a: PopBarActionConfig) -> SuggestSetting { BuiltinSuggest.setting(for: a, languages: ["zh-Hans"]) }
        XCTAssertEqual(setting(DefaultActions.settingsAction()), .never)
        XCTAssertEqual(setting(DefaultActions.pauseAction()), .never)
        XCTAssertEqual(setting(DefaultActions.searchAction()), .general)
        XCTAssertEqual(setting(DefaultActions.ai("Mine", "star", "Something of my own")), .general)
        XCTAssertEqual(verdict(setting(DefaultActions.transform("J", "x", .jsonPretty)), #"{"a": 1}"#), .fits)
        XCTAssertEqual(verdict(setting(DefaultActions.transform("J", "x", .jsonPretty)), "hello"), .doesNotFit)
        XCTAssertEqual(setting(DefaultActions.ai("P", "x", DefaultActions.polishPrompt)), .general, "whether to polish is up to the person")
        XCTAssertEqual(verdict(setting(DefaultActions.ai("G", "x", ActionTemplates.Prompts.grammar)), "I has went to the store yesterday"), .needsModel)
        var toJapanese = DefaultActions.systemTranslateAction()
        toJapanese.targetLanguage = "ja"
        XCTAssertEqual(verdict(setting(toJapanese), "The meeting has been moved to Friday afternoon."), .fits)
        XCTAssertEqual(verdict(setting(toJapanese), "ご注文の商品は本日発送いたしました。"), .doesNotFit)
    }

    /// What is foreign depends on who reads it.
    func testTheUsersLanguagesDecideWhatIsForeign() {
        let english = "The meeting has been moved to Friday afternoon.", chinese = "会议已经改到星期五下午举行了。"
        let translate = DefaultActions.systemTranslateAction()
        func fits(_ action: PopBarActionConfig, _ languages: [String], _ text: String) -> Bool {
            verdict(BuiltinSuggest.setting(for: action, languages: languages), text) == .fits
        }
        XCTAssertTrue(fits(translate, ["zh-Hans-CN", "en-US"], english))
        XCTAssertFalse(fits(translate, ["zh-Hans-CN", "en-US"], chinese))
        XCTAssertTrue(fits(translate, ["en-US"], chinese))
        XCTAssertFalse(fits(translate, ["en-US"], english))
        XCTAssertTrue(fits(translate, ["ja-JP"], english))
        XCTAssertTrue(fits(translate, ["ja-JP"], chinese))
        for languages in [["zh-Hans-CN"], ["zh-Hant-TW"], ["en-US"], ["ja-JP", "en"], ["fr-FR"]] {
            let seed = DefaultActions.ai("T", "x", DefaultActions.translatePrompt(languages: languages))
            XCTAssertEqual(fits(seed, ["de"], english), !languages[0].hasPrefix("en"), "the prompt says into what: \(languages)")
            XCTAssertEqual(fits(seed, ["de"], chinese), !languages[0].hasPrefix("zh"), "\(languages)")
        }
        let dictionary = DefaultActions.openURL("D", "x", "dict://{text}")
        XCTAssertTrue(fits(dictionary, ["zh-Hans"], "serendipity"))
        XCTAssertFalse(fits(dictionary, ["en"], "serendipity"))
        XCTAssertTrue(fits(dictionary, ["en"], "éphémère"))
        let analyze = DefaultActions.ai("A", "x", ActionTemplates.Prompts.analyze(languages: ["ja"]))
        XCTAssertTrue(ActionTemplates.Prompts.analyze(languages: ["ja"]).contains("Explain in Japanese if the text is not Japanese"))
        XCTAssertTrue(fits(analyze, ["ja"], english))
    }

    /// The prompt a Chinese Mac had from the first version on, to the letter.
    func testTheChinesePromptIsUnchanged() {
        let prompt = DefaultActions.translatePrompt(languages: ["zh-Hans-CN", "ja"])
        XCTAssertTrue(prompt.contains("if it is Chinese, translate it into natural English; otherwise translate it into natural Simplified Chinese. Keep"))
        XCTAssertEqual(DefaultActions.target(ofTranslatePrompt: prompt), "zh-Hans")
        XCTAssertNil(DefaultActions.target(ofTranslatePrompt: prompt + " Keep it short."))
        XCTAssertNil(DefaultActions.target(ofTranslatePrompt: DefaultActions.polishPrompt))
        XCTAssertTrue(DefaultActions.translatePrompt(languages: ["en-US", "fr-FR"]).contains("if it is English, translate it into natural French; otherwise translate it into natural English."))
    }

    func testChineseIsConvertedIntoTheWayTheUserWritesIt() {
        let traditional = "這個問題還沒有解決", simplified = "这个问题还没有解决"
        func fits(_ op: TextTransform, _ languages: [String], _ text: String) -> Bool {
            verdict(BuiltinSuggest.setting(for: DefaultActions.transform("x", "x", op), languages: languages), text) == .fits
        }
        XCTAssertTrue(fits(.toSimplified, ["zh-Hans-CN"], traditional))
        XCTAssertFalse(fits(.toSimplified, ["zh-Hans-CN"], simplified))
        XCTAssertFalse(fits(.toSimplified, ["zh-Hant-TW"], traditional))
        XCTAssertTrue(fits(.toTraditional, ["zh-Hant-TW"], simplified))
        XCTAssertFalse(fits(.toTraditional, ["zh-Hant-TW"], traditional))
        XCTAssertFalse(fits(.toTraditional, ["en"], simplified))
        XCTAssertTrue(fits(.pinyin, ["en"], simplified))
        XCTAssertFalse(fits(.pinyin, ["zh-Hans"], simplified))
        let listed = BuiltinSuggest.Rule.simplified[path: "regex"]?.stringValue?.filter { !"[]".contains($0) } ?? ""
        for character in listed { XCTAssertNotEqual(LanguageDetection.toTraditional(String(character)), String(character)) }
    }

    /// Forgetting to say what an action is for would keep it out for ever, and
    /// nobody would notice.
    func testEveryShippedActionSaysWhatItIsForOrThatItSuitsAnything() {
        for languages in [["zh-Hans"], ["zh-Hant-TW"], ["en"], ["ja"]] {
            let own = (ActionTemplates.sections(languages: languages).flatMap(\.actions) + DefaultActions.seed()).flatMap { [$0] + $0.children }.filter { $0.kind != .plugin }
            let catalog = ActionCatalog.missing(from: [], manifests: [:], switchedOff: [], languages: languages, hasModel: true)
            for action in own + catalog where BuiltinSuggest.setting(for: action, languages: languages) == .general {
                XCTAssertTrue(BuiltinSuggest.hasNoneOnPurpose(action), "\(action.title): neither a condition nor on the list")
            }
        }
    }

    func testEveryActionOfABuiltinPluginIsMarked() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("plugins/builtin")
        for folder in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) where folder.hasDirectoryPath {
            let manifest = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: folder.appendingPathComponent("qduo-plugin.json")))
            for action in manifest[path: "actions"]?.arrayValue ?? [] {
                XCTAssertNotNil(action.objectValue?["suggest"], "\(folder.lastPathComponent) \(action.objectValue?["id"]?.stringValue ?? "")")
            }
        }
    }

    func testParcelsFlightsAndErrors() {
        func fits(_ action: PopBarActionConfig, _ text: String) -> Bool { verdict(BuiltinSuggest.setting(for: action, languages: ["zh-Hans"]), text) == .fits }
        let parcel = DefaultActions.openURL("P", "x", "https://www.kuaidi100.com/chaxun?nu={text}")
        for number in ["SF1234567890123", "YT1234567890123", "JDVB12345678901", "RR123456789CN", " 1Z999AA10123456784 "] { XCTAssertTrue(fits(parcel, number), number) }
        for other in ["1767240000000", "4312345678901", "JDBCTEMPLATE", "SF Express", "AB123"] { XCTAssertFalse(fits(parcel, other), other) }
        let flight = DefaultActions.openURL("F", "x", "https://www.flightaware.com/live/flight/{text}")
        for number in ["CA981", "MU 5101", "9C8888"] { XCTAssertTrue(fits(flight, number), number) }
        for other in ["AM 1130", "TV 2027", "CA", "ca981", "CA98123", "CA981 延误了"] { XCTAssertFalse(fits(flight, other), other) }
        let error = DefaultActions.ai("E", "x", ActionTemplates.Prompts.explainError(languages: ["ja"]))
        XCTAssertTrue(error.prompt.hasSuffix("Respond in Japanese."))
        for message in ["zsh: command not found: brew", "TypeError: Cannot read properties of undefined", "error: cannot find 'x' in scope", "ls: /x: No such file or directory"] {
            XCTAssertTrue(fits(error, message), message)
        }
        for other in ["I made an error in the report.", "出错的时候先重启", "let error = nil"] { XCTAssertFalse(fits(error, other), other) }
        XCTAssertFalse(ActionCatalog.isPersonal(error))
        XCTAssertEqual(verdict(BuiltinSuggest.setting(for: PopBarActionConfig(title: "C", iconSymbol: "x", kind: .addEvent)), "周五下午三点开会"), .needsModel)
    }

    func testOwnSettingWins() {
        var json = DefaultActions.transform("J", "x", .jsonPretty)
        json.suggest = .bool(false)
        XCTAssertEqual(BuiltinSuggest.setting(for: json), .never)
        json.suggest = ActionSuggest(text: "film title").json
        XCTAssertEqual(verdict(BuiltinSuggest.setting(for: json), #"{"a": 1}"#), .needsModel)
    }

    /// "General", found by a model, is stored as one that says nothing. It must
    /// not hide what the action has by itself after it becomes another kind.
    func testAnEmptySettingHidesNothing() {
        var json = DefaultActions.transform("J", "x", .jsonPretty)
        json.suggest = ActionSuggest(source: .ai, madeFrom: "abc").json
        XCTAssertEqual(verdict(BuiltinSuggest.setting(for: json), #"{"a": 1}"#), .fits)
    }

    /// Every rule written in `BuiltinSuggest` is a condition the engine takes.
    func testEveryBuiltinRuleParses() throws {
        var all = ActionTemplates.sections().flatMap(\.actions).flatMap { [$0] + $0.children } + DefaultActions.seed()
        all += ["dict://{text}", "mailto:{text}", "tel:{text}", "maps://?q={text}", "{text}", "https://movie.douban.com/?q={text}",
                "https://www.youdao.com/w/{text}", "https://maps.google.com/?q={text}"].map { DefaultActions.openURL("x", "x", $0) }
        all += [.quickLook, .revealInFinder, .webPreview].map { PopBarActionConfig(title: "x", iconSymbol: "x", kind: $0) }
        var rules = 0
        for action in all {
            guard case .fits(let suggest) = BuiltinSuggest.setting(for: action), let rule = suggest.rule else { continue }
            rules += 1
            XCTAssertEqual(SuggestJudge.problems(rule), [], action.title)
        }
        XCTAssertGreaterThan(rules, 15)
    }

    func testAPluginsOwnSetting() throws {
        let (actions, manifests) = try SuggestBankTests.catalog()
        let calculate = try XCTUnwrap(actions["calculate"])
        XCTAssertEqual(BuiltinSuggest.setting(for: calculate), .general, "the plugin is not installed")
        guard case .fits(let suggest) = BuiltinSuggest.setting(for: calculate, manifests: manifests, languages: ["zh-Hans"]) else { return XCTFail() }
        XCTAssertEqual(suggest.text, "选中文字为算式")
        XCTAssertEqual(suggest.source, "plugin")
        XCTAssertEqual(verdict(.fits(suggest), "(12+3)*4"), .fits)
    }

    func testTraditionalChinese() {
        let rule = BuiltinSuggest.Rule.traditional
        let suggest = SuggestSetting.fits(ActionSuggest(rule: rule))
        for text in ["本店逢星期一休息，敬請留意。", "軟體", "這樣"] { XCTAssertEqual(verdict(suggest, text), .fits, text) }
        for text in ["量子纠缠", "当前位置", "时间还早", "会議の資料を開く", "hello"] { XCTAssertNotEqual(verdict(suggest, text), .fits, text) }
        // Every character listed is one Simplified writes differently.
        let listed = rule[path: "any"]?.arrayValue?.last?[path: "regex"]?.stringValue?.filter { !"[]".contains($0) } ?? ""
        XCTAssertGreaterThan(listed.count, 80)
        for character in listed { XCTAssertNotEqual(LanguageDetection.toSimplified(String(character)), String(character)) }
    }

    func testWhatOnlyMeaningTellsIsLeftToJev() {
        for address in ["maps://?q={text}", "https://movie.douban.com/?q={text}", "https://www.imdb.com/find/?q={text}"] {
            XCTAssertEqual(verdict(BuiltinSuggest.setting(for: DefaultActions.openURL("M", "x", address)), "霸王别姬"), .needsModel, address)
        }
    }

    func testAddressesWithPunctuationAndFileNames() {
        func isWhole(_ kind: TextKind, _ text: String) -> Bool? {
            AppSelectionFacts(text: text, appBundleID: nil, linkHint: false).matches(kind, whole: true, deadline: 1)
        }
        for text in ["https://example.com/a,", "（https://example.com）", "example.com", "localhost:3000/x", "“example.org/b”。"] {
            XCTAssertEqual(isWhole(.url, text), true, text)
        }
        for text in ["README.md", "main.py", "a b", "see example.com", "192.0.2.7", "localhost"] { XCTAssertEqual(isWhole(.url, text), false, text) }
        XCTAssertEqual(isWhole(.email, "someone@example.com,"), true)
        XCTAssertEqual(isWhole(.email, "write to someone@example.com"), false)
        XCTAssertEqual(isWhole(.url, "someone@example.com"), false)
    }

    func testWordsAndNames() {
        let word = BuiltinSuggest.setting(for: DefaultActions.openURL("D", "x", "dict://{text}"), languages: ["zh-Hans"])
        for text in ["serendipity", "Ubiquitous", "take for granted", "éphémère", "ubiquitous,", "木漏れ日", "눈치"] { XCTAssertEqual(verdict(word, text), .fits, text) }
        for text in ["iPhone", "GitHub", "useState", "OK", "Elizabeth Thompson", "a3f9c2e", "量子纠缠", "report.pdf", "C++", "x", "This is a whole sentence about nothing."] {
            XCTAssertNotEqual(verdict(word, text), .fits, text)
        }
    }

    func testSentencesToTranslate() {
        let translate = BuiltinSuggest.setting(for: DefaultActions.ai("T", "x", DefaultActions.translatePrompt(languages: ["zh-Hans"])))
        for text in ["Could you send me the slides?", "See you tomorrow", "환불은 사흘 정도 걸립니다.", "お疲れ様です", "Le musée est fermé le mardi."] {
            XCTAssertEqual(verdict(translate, text), .fits, text)
        }
        for text in ["Dr. Michael Okafor", "iPhone 17 Pro", #"{"name": "demo", "items": ["#, "{'id': 7, 'tags': ['a']}", "a3f9c2e", "git commit -m done now",
                     "明天下午三点开会", "这个 bug 我下午看一下 log 再说"] {
            XCTAssertNotEqual(verdict(translate, text), .fits, text)
        }
    }

    func testABrokenRuleIsNotRecommended() {
        XCTAssertEqual(verdict(.fits(ActionSuggest(text: "x", rule: .object(["nonsense": 1]))), "x"), .cannotTell)
        XCTAssertFalse(SuggestJudge.problems(.object(["nonsense": 1])).isEmpty)
    }

    func testStepsSayWhy() {
        let clock = { ProcessInfo.processInfo.systemUptime }
        let rule: JSONValue = .array([.object(["length": .object(["max": 5]), "is": "url"]), .object(["not": .object(["lang": "zh"])])])
        let steps = SuggestJudge.steps(rule, facts: AppSelectionFacts(text: "今天天气很好啊", appBundleID: nil, linkHint: false),
                                       evaluator: ConditionEvaluator(now: clock, regex: TimedRegexMatcher(now: clock, onFirstTimeout: { _ in })), deadline: clock() + 1)
        XCTAssertEqual(steps.map(\.answer), [.no, .no, .no])
        XCTAssertEqual(SuggestJudge.leaves(of: rule).count, 3)
    }

    // MARK: Sorts of text, and the hints

    func testSortsOfText() {
        func name(_ text: String) -> String { TextClass.name(of: AppSelectionFacts(text: text, appBundleID: nil, linkHint: false)) }
        XCTAssertEqual(name("(12+3)*4"), "math")
        XCTAssertEqual(name("https://example.com/a"), "url")
        XCTAssertEqual(name(#"{"a": "b"}"#), "json")
        XCTAssertEqual(name("42"), "number")
        XCTAssertEqual(name("git status"), "code")
        XCTAssertEqual(name("serendipity"), "en-word")
        XCTAssertEqual(name("The meeting has been moved to Friday."), "en-text")
        XCTAssertEqual(name("量子纠缠"), "zh-Hans-word")
        XCTAssertEqual(name("我们今年一共招了三十五个人，比去年多八个。"), "zh-Hans-text")
        XCTAssertEqual(name(String(repeating: "我们今年一共招了三十五个人。", count: 40)), "zh-Hans-long")
    }

    private func ring(_ top: Int, grouped: Int) -> [PopBarActionConfig] {
        var group = PopBarActionConfig(id: "group", title: "Group", iconSymbol: "x", kind: .group)
        group.children = (0..<grouped).map { PopBarActionConfig(id: "in\($0)", title: "In \($0)", iconSymbol: "x", kind: .ai) }
        return (0..<top).map { PopBarActionConfig(id: "top\($0)", title: "Top \($0)", iconSymbol: "x", kind: .ai) } + [group]
    }

    func testAHintMovesAFavouriteOut() throws {
        let small = ring(3, grouped: 3)
        let hints = TidyHint.find(in: small, counts: ["in1": 40, "in2": 14], dismissed: [])
        XCTAssertEqual(hints.map(\.id), ["in1"])
        XCTAssertNil(hints[0].swapID)
        let moved = try XCTUnwrap(hints[0].applied(to: small))
        XCTAssertEqual(moved.map(\.id), ["top0", "top1", "top2", "in1", "group"])
        XCTAssertEqual(Set(ActionTree.allIDs(moved)), Set(ActionTree.allIDs(small)))
        XCTAssertEqual(TidyHint.find(in: small, counts: ["in1": 40], dismissed: ["in1"]), [])
        XCTAssertNil(hints[0].applied(to: moved), "already done")
    }

    func testOnAFullRingTwoChangePlaces() throws {
        let full = ring(8, grouped: 3)
        var counts = Dictionary(uniqueKeysWithValues: (0..<8).map { ("top\($0)", 50) })
        counts["in1"] = 85
        XCTAssertEqual(TidyHint.find(in: full, counts: counts, dismissed: []), [], "nothing up there is used much less")
        counts["top4"] = 2
        let hint = try XCTUnwrap(TidyHint.find(in: full, counts: counts, dismissed: []).first)
        XCTAssertEqual([hint.swapID, hint.swapTitle], ["top4", "Top 4"])
        let swapped = try XCTUnwrap(hint.applied(to: full))
        XCTAssertEqual(swapped.map(\.id), ["top0", "top1", "top2", "top3", "in1", "top5", "top6", "top7", "group"])
        XCTAssertEqual(swapped.last?.children.map(\.id), ["in0", "top4", "in2"])
    }

    func testTheValidatorChecksSuggest() {
        func issues(_ suggest: String) -> [ConfigIssue] {
            let doc = #"{ "version": 1, "actions": [ { "id": "a", "title": "T", "kind": "ai", "prompt": "p", "suggest": \#(suggest) } ] }"#
            return ConfigValidator.validate(data: Data(doc.utf8)).issues.filter { $0.path.contains("suggest") }
        }
        XCTAssertEqual(issues("false"), [])
        XCTAssertEqual(issues(#"{ "text": "word", "rule": { "lang": "en" }, "examples": { "yes": ["serendipity"], "no": ["今天下午开会"] } }"#), [])
        XCTAssertEqual(issues(#"{ "text": "x", "rule": { "lang": "english" } }"#).map(\.severity), [.error])
        XCTAssertEqual(issues(#"{ "text": "x", "rule": { "js": "f" } }"#).map(\.severity), [.error])
        XCTAssertEqual(issues(#"{ "text": "x", "rule": { "lang": "en" }, "examples": { "yes": ["今天下午开会"], "no": [] } }"#).map(\.severity), [.warning])
        XCTAssertEqual(issues(#"{ "text": "a film title" }"#).map(\.severity), [.note])
        XCTAssertFalse(issues(#""soon""#).isEmpty)
    }

    // MARK: The overview

    func testTheOverviewSortsByWhoWroteIt() async {
        var group = PopBarActionConfig(id: "group", title: "工具", iconSymbol: "x", kind: .group)
        func own(_ id: String, _ suggest: JSONValue?) -> PopBarActionConfig {
            var action = PopBarActionConfig(id: id, title: id, iconSymbol: "x", kind: .ai, prompt: "p")
            action.suggest = suggest
            return action
        }
        group.children = [
            own("ai", ActionSuggest(text: "英文", rule: .object(["lang": "en"]), source: .ai, madeFrom: "old").json),
            own("user", ActionSuggest(text: "日文", rule: .object(["lang": "ja"]), source: .user).json),
            own("words", ActionSuggest(text: "电影名", source: .ai).json),
            own("general", ActionSuggest(source: .ai, madeFrom: "x").json), own("missing", nil), own("never", .bool(false)),
        ]
        let rows = SuggestOverview.rows([DefaultActions.transform("json", "x", .jsonPretty), group], manifests: [:], languages: ["zh-Hans"],
                                        isMissing: { $0.id == "missing" })
        XCTAssertEqual(rows.map(\.section), [.builtin, .ai, .user, .jev, .general, .missing, .never])
        XCTAssertEqual(rows.map(\.groupTitle), [""] + Array(repeating: "工具", count: 6))
        XCTAssertTrue(rows[1].isStale)
        let english = await SuggestOverview.recommended(for: "The meeting has been moved to Friday.", in: rows)
        let none = await SuggestOverview.recommended(for: "今天下午开会", in: rows)
        XCTAssertEqual(english, ["ai"])
        XCTAssertEqual(none, [])
    }

    func testALongPatternIsOnlyMentionedInAList() {
        let rule: JSONValue = .array([.object(["regex": "^[A-Za-z][A-Za-z'-]*( [a-z]+)?$"]), .object(["regex": "^a"])])
        XCTAssertTrue(WhenWording.describe(rule).contains("[A-Za-z']") || WhenWording.describe(rule) != WhenWording.describe(rule, isBrief: true))
        XCTAssertTrue(WhenWording.describe(rule, isBrief: true).contains("when.regex.brief"))
    }

    // MARK: Written by a model

    /// A model that gives these replies, one after another.
    private final class Model {
        var replies: [String]
        var asked: [(system: String, user: String)] = []
        init(_ replies: String...) { self.replies = replies }
        func ask(_ system: String, _ user: String) async throws -> String {
            asked.append((system, user))
            return replies.removeFirst()
        }
    }

    private let word = DefaultActions.ai("单词讲解", "book", "Explain the English word")
    private let good = """
    Here it is:
    ```json
    {"general": false, "text": "选中的是一个英文单词", "rule": {"regex": "^[A-Za-z]+$", "length": {"max": 30}},
     "yes": ["serendipity", "meticulous"], "no": ["今天开会", "two words"]}
    ```
    """

    func testAGoodReplyIsKept() async throws {
        let model = Model(good, #"{"no": []}"#)
        let outcome = try await SuggestWriter(ask: model.ask, sentenceLanguage: "简体中文").write(for: word)
        guard case .written(let suggest) = outcome else { return XCTFail() }
        XCTAssertEqual(suggest.text, "选中的是一个英文单词")
        XCTAssertEqual(suggest.source, "ai")
        XCTAssertEqual(suggest.madeFrom, word.suggestFingerprint)
        XCTAssertEqual(verdict(.fits(suggest), "ubiquitous"), .fits)
        // A second opinion on "serendipity" and "Settings", without the rule.
        XCTAssertEqual(model.asked.count, 2)
        XCTAssertTrue(model.asked[1].user.contains(". Settings"))
        XCTAssertFalse(model.asked[1].user.contains("regex"))
        XCTAssertTrue(model.asked[0].system.contains("简体中文"))
        XCTAssertTrue(model.asked[0].user.contains("Explain the English word"))
    }

    func testAWrongRuleIsSentBackOnce() async throws {
        let wrong = #"{"text": "英文单词", "rule": {"regex": "^[0-9]+$"}, "yes": ["serendipity"], "no": ["今天"]}"#
        let model = Model(wrong, good, #"{"no": []}"#)
        let outcome = try await SuggestWriter(ask: model.ask, sentenceLanguage: "简体中文").write(for: word)
        guard case .written(let suggest) = outcome else { return XCTFail() }
        XCTAssertNotNil(suggest.rule)
        XCTAssertEqual(model.asked.count, 3)
        XCTAssertTrue(model.asked[1].user.contains("says no to this \"yes\" example: serendipity"))
    }

    /// Models write regular expressions the way other languages take them.
    func testSmallSlipsAreTidied() {
        func tidy(_ rule: JSONValue) -> JSONValue { SuggestWriter.tidied(rule) }
        XCTAssertEqual(tidy(.object(["regex": "^a", "flags": "m"])), .object(["regex": "(?m)^a"]))
        XCTAssertEqual(tidy(.object(["any": .array([.object(["regex": .object(["pattern": "^a", "flags": "gim"])])])])),
                       .object(["any": .array([.object(["regex": .object(["pattern": "(?m)^a", "flags": "i"])])])]))
        XCTAssertEqual(tidy(.object(["regex": "^a", "lang": "en"])), .object(["regex": "^a", "lang": "en"]))
    }

    /// A good rule is not thrown away over one example the model got wrong.
    func testOneWrongExampleIsDropped() async throws {
        let reply = #"{"text": "日文", "rule": {"lang": "ja"}, "yes": ["今日は会議があります"], "no": ["今天开会", "資料はもう送りましたか"]}"#
        let model = Model(reply)
        model.replies = Array(repeating: reply, count: SuggestWriter.rounds)
        let outcome = try await SuggestWriter(ask: model.ask, sentenceLanguage: "简体中文").write(for: word)
        guard case .written(let suggest) = outcome else { return XCTFail() }
        XCTAssertEqual(suggest.rule, .object(["lang": "ja"]))
        XCTAssertEqual(suggest.unfitting, ["今天开会"])
        XCTAssertEqual(model.asked.count, SuggestWriter.rounds)
    }

    func testARuleThatTakesEverythingIsRefused() async throws {
        let broad = #"{"text": "电影名", "rule": {"length": {"max": 60}}, "yes": ["霸王别姬"], "no": ["一段很长很长的文字，长到谁也不会觉得这是一部电影的名字，所以这条规则应该说不是才对，再多写几个字凑够长度就行了吧，还差一点点，现在应该够了。"]}"#
        let none = #"{"text": "电影名", "rule": null, "yes": ["霸王别姬"], "no": ["今天开会"]}"#
        let model = Model(broad, none)
        let outcome = try await SuggestWriter(ask: model.ask, sentenceLanguage: "简体中文").write(for: word)
        guard case .written(let suggest) = outcome else { return XCTFail() }
        XCTAssertNil(suggest.rule)
        XCTAssertTrue(model.asked[1].user.contains("everyday text"))
        // What the user is writing is told by where it is.
        let own = ActionSuggest(text: "x", rule: .object(["editable": true]), fitting: ["a"], unfitting: [])
        var checked = own
        checked.unfitting = ["b"]
        let check = await SuggestWriter.check(checked)
        XCTAssertFalse(check.problems.contains { $0.contains("everyday") })
    }

    /// "Text with empty lines in it" was left to Jev because no pattern came out
    /// right. A failure is said, and the action keeps the condition it has.
    func testARuleTheModelCannotWriteIsNotLeftToJev() async throws {
        let wrong = #"{"text": "英文单词", "rule": {"app": "com.apple.Safari"}, "yes": ["a"], "no": ["b"]}"#
        let model = Model(wrong)
        model.replies = Array(repeating: wrong, count: SuggestWriter.rounds)
        do {
            _ = try await SuggestWriter(ask: model.ask, sentenceLanguage: "简体中文").write(for: word)
            XCTFail("a sentence without a rule is a question for Jev")
        } catch { XCTAssertEqual(error as? SuggestWriter.Failure, .unusableReply) }
        XCTAssertEqual(model.asked.count, SuggestWriter.rounds)
        XCTAssertTrue(model.asked[1].user.contains("\"app\" may not be used"))
    }

    func testGeneralAndUnreadable() async throws {
        let general = try await SuggestWriter(ask: Model(#"{"general": true}"#).ask, sentenceLanguage: "English").write(for: word)
        XCTAssertEqual(general, .general)
        do {
            let silent = Model("No.")
            silent.replies = Array(repeating: "No.", count: SuggestWriter.rounds)
            _ = try await SuggestWriter(ask: silent.ask, sentenceLanguage: "English").write(for: word)
            XCTFail()
        } catch { XCTAssertEqual(error as? SuggestWriter.Failure, .unusableReply) }
    }

    /// Shown what its rule takes, the model gives the rule up: a film title is
    /// told by meaning.
    func testARuleTooWideIsGivenUp() async throws {
        let wide = #"{"text": "电影名", "rule": {"lang": "zh", "length": {"max": 20}}, "yes": ["霸王别姬"], "no": ["See you"]}"#
        let none = #"{"text": "电影名", "rule": null, "yes": ["霸王别姬"], "no": ["个人中心"]}"#
        let model = Model(wide, #"{"no": [1, 2, 3, 4, 5, 6, 7, 8, 9]}"#, none)
        let outcome = try await SuggestWriter(ask: model.ask, sentenceLanguage: "简体中文").write(for: word)
        guard case .written(let suggest) = outcome else { return XCTFail() }
        XCTAssertNil(suggest.rule)
        XCTAssertTrue(model.asked[2].user.contains("- 好的，我看一下"))
    }

    /// It lists the words it was shown, and the texts it was not shown catch it.
    func testARuleThatStaysTooWideIsDropped() async throws {
        let wide = #"{"text": "电影名", "rule": {"lang": "zh", "length": {"max": 20}}, "yes": ["霸王别姬"], "no": ["See you"]}"#
        let no = #"{"no": [2, 3, 4]}"#
        let model = Model(wide)
        model.replies = (0..<SuggestWriter.rounds).flatMap { _ in [wide, no] }
        let outcome = try await SuggestWriter(ask: model.ask, sentenceLanguage: "简体中文").write(for: word)
        guard case .written(let suggest) = outcome else { return XCTFail() }
        XCTAssertNil(suggest.rule)
        XCTAssertEqual(suggest.text, "电影名")
        XCTAssertTrue(model.replies.isEmpty)
    }

    func testARuleThatTakesNothingElseIsNotAskedAboutAgain() async throws {
        let narrow = ##"{"text": "颜色", "rule": {"regex": "^#[0-9A-Fa-f]{6}$"}, "yes": ["#FF8800"], "no": ["hello"]}"##
        let model = Model(narrow)
        let outcome = try await SuggestWriter(ask: model.ask, sentenceLanguage: "简体中文").write(for: word)
        guard case .written(let suggest) = outcome else { return XCTFail() }
        XCTAssertNotNil(suggest.rule)
        XCTAssertEqual(model.asked.count, 1)
    }

    func testTheUsersSentenceStaysAsWritten() async throws {
        let model = Model(good, #"{"no": []}"#)
        let outcome = try await SuggestWriter(ask: model.ask, sentenceLanguage: "简体中文").write(for: word, sentence: " 选中英文单词的时候 ")
        guard case .written(let suggest) = outcome else { return XCTFail() }
        XCTAssertEqual(suggest.text, "选中英文单词的时候")
        XCTAssertEqual(suggest.source, "user")
        XCTAssertTrue(model.asked[0].user.contains("选中英文单词的时候"))
    }

    func testNoSecretIsSent() {
        var script = PopBarActionConfig(title: "Post it", iconSymbol: "terminal", kind: .script)
        script.script = "curl -H 'Authorization: SECRET' https://example.com"
        XCTAssertFalse(SuggestWriter.question(script, sentence: nil).contains("SECRET"))
        let search = DefaultActions.openURL("S", "x", "https://example.com/find?token=SECRET&q={text}#SECRET")
        XCTAssertTrue(SuggestWriter.question(search, sentence: nil).contains("https://example.com/find?token=…&q={text}"))
        XCTAssertFalse(SuggestWriter.question(search, sentence: nil).contains("SECRET"))
        XCTAssertNil(SuggestWriter.addressWithoutValues("https://me:SECRET@example.com/"))
        XCTAssertEqual(SuggestWriter.addressWithoutValues("dict://{text}"), "dict://{text}")
    }

    // MARK: The rule editor's list

    private func draft(_ json: String) throws -> RuleDraft? {
        RuleDraft(try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)))
    }

    /// Opening the editor and saving changes nothing about what a rule says.
    func testRulesSurviveTheEditor() throws {
        for json in [#"{"lang": "en"}"#, #"{"lang": ["en", "ja"], "length": {"max": 30}}"#, #"{"any": [{"is": "url"}, {"app": "com.apple.Safari"}]}"#,
                     #"[{"regex": "^a"}, {"regex": {"pattern": "b$", "flags": "i"}}]"#, #"{"not": {"lang": "zh"}}"#,
                     #"{"script": {"of": ["han", "kana"], "only": true}, "lines": {"min": 2, "max": 9}}"#, #"{"link": true, "editable": false}"#,
                     #"{"any": [{"not": {"is": "json"}}, {"has": ["email", "phone"]}]}"#] {
            let value = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
            let draft = try XCTUnwrap(RuleDraft(value), json)
            XCTAssertEqual(draft.rule, value, json)
            let again = try XCTUnwrap(RuleDraft(draft.rule))
            XCTAssertEqual(again.matchesAny, draft.matchesAny)
            XCTAssertTrue(zip(again.rows, draft.rows).allSatisfy { $0.says($1) })
        }
    }

    func testSameMeaningInAShorterForm() throws {
        XCTAssertEqual(try draft(#"{"all": [{"lang": "en"}, {"lines": {"max": 1}}]}"#)?.rule, .object(["lang": "en", "lines": .object(["max": 1])]))
        XCTAssertEqual(try draft(#"{"not": {"editable": true}}"#)?.rule, .object(["editable": false]))
    }

    func testWhatDoesNotFitAListIsLeftToText() throws {
        for json in [#"{"js": "isIssue"}"#, #"{"not": {"lang": "en", "lines": {"max": 1}}}"#, #"{"any": [{"lang": "en", "is": "url"}]}"#,
                     #"{"any": [{"any": [{"lang": "en"}]}, {"is": "url"}], "lang": "en"}"#, #"{"future": 1}"#, #"{"regex": "("}"#, "3"] {
            XCTAssertNil(try draft(json), json)
        }
        XCTAssertEqual(RuleDraft(nil)?.rows.count, 0)
        XCTAssertNil(RuleDraft(nil)?.rule)
    }

    func testUnfinishedRowsAreLeftOut() {
        var empty = RuleDraft.Row.new(.app)
        XCTAssertFalse(empty.isComplete)
        XCTAssertNil(RuleDraft(rows: [empty]).rule)
        empty.values = ["com.apple.Safari"]
        XCTAssertEqual(RuleDraft(matchesAny: true, rows: [empty, .new(.regex)]).rule, .object(["app": "com.apple.Safari"]))
        for test in RuleDraft.Test.allCases where test != .app && test != .regex { XCTAssertTrue(RuleDraft.Row.new(test).isComplete, test.rawValue) }
    }
}
