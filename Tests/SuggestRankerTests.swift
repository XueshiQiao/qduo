import XCTest
import PluginModel
import Conditions

final class SuggestRankerTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func candidate(_ id: String, _ verdict: SuggestVerdict, isSpecific: Bool = true, isOffered: Bool = false) -> SuggestCandidate {
        SuggestCandidate(action: PopBarActionConfig(id: id, title: id, iconSymbol: "x", kind: .ai), verdict: verdict,
                         isSpecific: isSpecific, isOffered: isOffered)
    }

    private func uses(_ id: String, _ count: Int, daysAgo: Double = 1) -> [SuggestHabits.Use] {
        (0..<count).map { _ in SuggestHabits.Use(actionID: id, date: now.addingTimeInterval(-daysAgo * 86_400)) }
    }

    private func pick(_ candidates: [SuggestCandidate], uses: [SuggestHabits.Use] = [], popups: Int = 0) -> Suggestion {
        let habits = SuggestHabits(uses: uses, popups: [SuggestHabits.recommending("word"): popups, "en-word": 500], popupsSince: now.addingTimeInterval(-10 * 86_400))
        return SuggestRanker.suggestion(from: candidates, in: .init(textClass: "en-word", habits: habits))
    }

    func testWhatFitsIsRecommendedWithoutAnyHistory() {
        let found = pick([candidate("sum", .doesNotFit), candidate("word", .fits), candidate("any", .general), candidate("film", .needsModel),
                          candidate("late", .cannotTell), candidate("off", .never)])
        XCTAssertEqual(found.actions.map(\.id), ["word"])
        XCTAssertTrue(found.isClear)
        XCTAssertTrue(found.actions[0].isSuggested)
    }

    func testNothingFitsNothingIsRecommended() {
        XCTAssertEqual(pick([candidate("a", .doesNotFit), candidate("b", .general)]), Suggestion())
    }

    func testAtMostThreeInTheOrderOfTheList() {
        let all = ["a", "b", "c", "d", "e"].map { candidate($0, .fits) }
        XCTAssertEqual(pick(all).actions.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(pick(all, uses: uses("e", 60)).actions.map(\.id), ["a", "b", "c"], "what was used before is not asked")
    }

    func testWithoutAConditionNothingIsRecommendedHoweverOftenItIsUsed() {
        XCTAssertEqual(pick([candidate("any", .general)], uses: uses("any", 400)), Suggestion())
    }

    func testTheNarrowerConditionComesFirst() {
        let found = pick([candidate("chinese", .fits, isSpecific: false), candidate("a", .fits), candidate("b", .fits), candidate("c", .fits)])
        XCTAssertEqual(found.actions.map(\.id), ["a", "b", "c"])
        let broad = pick([candidate("chinese", .fits, isSpecific: false)])
        XCTAssertEqual(broad.actions.map(\.id), ["chinese"], "it has a condition, and that holds")
        XCTAssertFalse(broad.isClear, "but it does not open by itself")
    }

    func testOnesOwnComeBeforeOnesNotAdded() {
        XCTAssertEqual(pick([candidate("a", .fits), candidate("b", .fits), candidate("c", .fits, isSpecific: false), candidate("theirs", .fits, isOffered: true)]).actions.map(\.id), ["a", "b", "c"])
    }

    func testItStopsOpeningByItselfWhenNobodyClicks() {
        let word = [candidate("word", .fits)]
        XCTAssertTrue(pick(word, popups: 39).isClear)
        XCTAssertFalse(pick(word, popups: 40).isClear)
        XCTAssertTrue(pick(word, uses: uses("word", 4), popups: 40).isClear)
        XCTAssertFalse(pick(word, uses: uses("word", 4, daysAgo: 30), popups: 40).isClear, "clicks from before popups were counted")
    }

    /// The calculator: off the first ring, and up for a sum.
    func testTheCalculatorMovesIntoTheButton() throws {
        let (actions, manifests) = try SuggestBankTests.catalog()
        let sum = try XCTUnwrap(actions["calculate"])
        XCTAssertTrue(SuggestRing.moves(sum, manifests: manifests))
        let clock = { ProcessInfo.processInfo.systemUptime }
        let evaluator = ConditionEvaluator(now: clock, regex: TimedRegexMatcher(now: clock, onFirstTimeout: { _ in }))
        let found = SuggestRing.candidates(in: [sum], manifests: manifests, languages: ["zh-Hans"],
                                           facts: facts("(12+3)*4"), evaluator: evaluator, deadline: clock() + 2)
        XCTAssertEqual(found.map(\.verdict), [.fits])
        XCTAssertTrue(found[0].isSpecific)
        XCTAssertEqual(SuggestRing.placing(Suggestion(), in: [sum], isLast: false, keepsEmpty: true, manifests: manifests).map(\.id), [SuggestRing.groupID])
    }

    // MARK: The button

    private func facts(_ text: String) -> AppSelectionFacts { AppSelectionFacts(text: text, appBundleID: nil, linkHint: false) }

    private func worked(_ text: String, _ actions: [PopBarActionConfig], offersOthers: Bool = false) -> SuggestWorked {
        let clock = { ProcessInfo.processInfo.systemUptime }
        let evaluator = ConditionEvaluator(now: clock, regex: TimedRegexMatcher(now: clock, onFirstTimeout: { _ in }))
        let candidates = SuggestRing.candidates(in: actions, offered: offersOthers ? offered(besides: actions) : [], manifests: [:], languages: ["zh-Hans"],
                                                facts: facts(text), evaluator: evaluator, deadline: clock() + 2)
        let context = SuggestRanker.Context(textClass: TextClass.name(of: facts(text)))
        return SuggestWorked(suggestion: SuggestRanker.suggestion(from: candidates, in: context), candidates: candidates, context: context)
    }

    private func offered(besides actions: [PopBarActionConfig], hasModel: Bool = true) -> [PopBarActionConfig] {
        let missing = ActionCatalog.missing(from: actions, manifests: [:], switchedOff: [], languages: ["zh-Hans"], hasModel: hasModel)
        return ActionCatalog.recommendable(missing, manifests: [:], languages: ["zh-Hans"])
    }

    private var ring: [PopBarActionConfig] {
        var word = DefaultActions.ai("单词", "book", "p")
        word.id = "word"
        word.suggest = ActionSuggest(text: "一个英文单词", rule: .object(["lang": "en", "regex": "^[A-Za-z]+$"]), source: .ai).json
        var film = DefaultActions.ai("豆瓣", "film", "p")
        film.id = "film"
        film.suggest = ActionSuggest(text: "一部电影的名字", source: .ai).json
        var group = PopBarActionConfig(id: "group", title: "文字", iconSymbol: "x", kind: .group)
        group.children = [word, film]
        // On the first ring already, so never recommended.
        var outer = word
        outer.id = "outer"
        return [outer, group]
    }

    func testAWordBringsUpTheWordAction() {
        let found = worked("serendipity", ring)
        XCTAssertEqual(found.suggestion.actions.map(\.id), ["word"])
        XCTAssertTrue(found.suggestion.isClear)
        let placed = SuggestRing.placing(found.suggestion, in: ring, isLast: false, keepsEmpty: true, manifests: [:])
        XCTAssertEqual(placed.map(\.id), [SuggestRing.groupID, "outer", "group"])
        XCTAssertEqual([placed[0].title, placed[0].iconSymbol], [ring[1].children[0].title, ring[1].children[0].iconSymbol], "the action itself is on the button")
        XCTAssertTrue(placed[0].children.isEmpty, "one alone unfolds nothing")
        XCTAssertEqual(placed[2].children.count, 2, "a copy: the action stays in its group")
    }

    func testRecommendationsCarryTheStarWhereverTheyAre() {
        let button = SuggestRing.button(pick([candidate("a", .fits), candidate("b", .fits)]))
        XCTAssertEqual(ActionIconView.badge(of: button), .suggested)
        XCTAssertEqual(SubmenuItem(button.children[0]).badge, .suggested)
        XCTAssertNil(ActionIconView.badge(of: DefaultActions.calculatorAction()))
        XCTAssertNil(ActionIconView.badge(of: SuggestRing.button(Suggestion())), "the empty one is a star already")
    }

    /// "Trim" on a web page pasted into the page: three clicks, and nothing to see.
    func testAPageThatIsOnlyReadTakesNoResult() {
        XCTAssertTrue(SelectionSource.isOnlyRead(isEditable: false, role: "AXWebArea"))
        XCTAssertTrue(SelectionSource.isOnlyRead(isEditable: false, role: "AXGroup"))
        XCTAssertFalse(SelectionSource.isOnlyRead(isEditable: true, role: "AXWebArea"), "a page that is an editor")
        XCTAssertFalse(SelectionSource.isOnlyRead(isEditable: false, role: "AXTextArea"), "a terminal denies it and takes typing")
        XCTAssertFalse(SelectionSource.isOnlyRead(isEditable: nil, role: nil))
    }

    func testTheFirstIsOnTheButtonAndTheOthersUnfoldFromIt() {
        let found = pick([candidate("a", .fits), candidate("b", .fits), candidate("c", .fits)])
        let button = SuggestRing.button(found)
        XCTAssertEqual(button.id, SuggestRing.groupID)
        XCTAssertTrue(button.hasSuggestion)
        XCTAssertEqual(button.children.map(\.id), ["b", "c"])
        XCTAssertEqual(button.toRun, found.actions[0], "a click runs, and the history gets, the action itself")
        XCTAssertEqual(button.children[0].toRun, found.actions[1])
        let text = String(decoding: try! JSONEncoder().encode(button), as: UTF8.self)
        XCTAssertFalse(text.contains("standsFor"))
    }

    func testTheButtonKeepsItsPlaceWithNothingInIt() {
        let placed = SuggestRing.placing(worked("今天下午开会", ring).suggestion, in: ring, isLast: true, keepsEmpty: true, manifests: [:])
        XCTAssertEqual(placed.map(\.id), ["outer", "group", SuggestRing.groupID])
        XCTAssertTrue(placed[2].children.isEmpty)
        XCTAssertFalse(placed[2].hasSuggestion)
        XCTAssertEqual(placed[2].kind, .group, "a click has nothing to run")
    }

    func testOnTheCapsuleAnEmptyButtonIsNotThere() {
        func ids(_ text: String) -> [String] {
            SuggestRing.placing(worked(text, ring).suggestion, in: ring, isLast: false, keepsEmpty: false, manifests: [:]).map(\.id)
        }
        XCTAssertEqual(ids("今天下午开会"), ["outer", "group"])
        XCTAssertEqual(ids("serendipity"), [SuggestRing.groupID, "outer", "group"])
    }

    func testJevsAnswersAreAdded() {
        let asked = worked("霸王别姬", ring)
        XCTAssertEqual(asked.suggestion, Suggestion())
        XCTAssertEqual(asked.questions, ["film": "一部电影的名字"])
        XCTAssertEqual(asked.answered(["film": 0.93]).suggestion.actions.map(\.id), ["film"])
        XCTAssertEqual(asked.answered(["film": 0.6]).suggestion, Suggestion())
        XCTAssertEqual(asked.answered([:]).suggestion, Suggestion())
    }

    func testJevIsAskedAlsoWhenCodeFoundSomething() {
        let asked = worked("serendipity", ring)
        XCTAssertEqual(asked.questions, ["film": "一部电影的名字"])
        let answered = asked.answered(["film": 0.95]).suggestion
        XCTAssertEqual(answered.actions.map(\.id), asked.suggestion.actions.map(\.id) + ["film"])
        XCTAssertEqual(SuggestRing.button(answered).title, SuggestRing.button(asked.suggestion).title, "what is on the button stays there")
        XCTAssertEqual(asked.answered(["film": 0.3]).suggestion, asked.suggestion)
    }

    /// What is in sight keeps its place, whatever its rank is now.
    func testWhatComesLateMovesNothing() {
        func worked(_ all: [SuggestCandidate]) -> SuggestWorked {
            let context = SuggestRanker.Context(textClass: "en-word")
            return SuggestWorked(suggestion: SuggestRanker.suggestion(from: all, in: context), candidates: all, context: context)
        }
        let late = candidate("late", .needsModel)
        let two = worked([late, candidate("a", .fits), candidate("b", .fits)])
        XCTAssertEqual(two.answered(["late": 1]).suggestion.actions.map(\.id), ["a", "b", "late"], "first in the list, and still behind")
        let full = worked([late, candidate("a", .fits), candidate("broad", .fits, isSpecific: false), candidate("b", .fits)])
        XCTAssertEqual(full.suggestion.actions.map(\.id), ["a", "broad", "b"])
        XCTAssertEqual(full.answered(["late": 1]).suggestion.actions.map(\.id), ["a", "late", "b"], "it takes the place of the one that goes")
        let last = worked([candidate("a", .fits), candidate("b", .fits), candidate("c", .fits), late])
        XCTAssertEqual(last.answered(["late": 1]).suggestion, last.suggestion, "three that come first stay")
    }

    func testAnActionNotAddedIsOfferedUntilItIs() {
        let json = #"{"a": 1, "b": [2, 3]}"#
        XCTAssertEqual(worked(json, ring, offersOthers: true).suggestion.actions.map(\.op), ["jsonPretty"])
        XCTAssertEqual(worked(json, ring).suggestion, Suggestion())
        XCTAssertFalse(offered(besides: [DefaultActions.transform("x", "x", .jsonPretty)]).contains { $0.op == "jsonPretty" })
        XCTAssertEqual(worked("今天下午开会", ring, offersOthers: true).suggestion, Suggestion())
    }

    func testACopyIsNeverWrittenToTheConfig() throws {
        var action = PopBarActionConfig(id: "a", title: "a", iconSymbol: "x", kind: .copy)
        action.isSuggested = true
        let text = String(data: try JSONEncoder().encode(action), encoding: .utf8)!
        XCTAssertFalse(text.contains("isSuggested"))
    }

    // MARK: What may be sent

    func testAMarkOrASingleCharacterIsNotAskedAbout() {
        for text in ["。", "的", " … ", "a", "——"] { XCTAssertTrue(SuggestPrivacy.saysNothing(text), text) }
        for text in ["霸王", "ok", "（此处省略）"] { XCTAssertFalse(SuggestPrivacy.saysNothing(text), text) }
    }

    func testSecretsAreKeptBack() {
        for text in ["-----BEGIN RSA PRIVATE KEY-----", "sk-abcdefghijklmnop1234", "ghp_0123456789abcdefghijABCDEF", "password: hunter2",
                     "密码是 abc12345", "验证码：482913", "110101199003070011", "6222 0200 1234 5678 901", "https://me:secret@example.com/",
                     "f3a9c27be8d14056a7b9c0d1e2f3a4b5", "Authorization: Bearer abcdefghijklmnopqrst"] {
            XCTAssertTrue(SuggestPrivacy.looksSecret(text), text)
        }
        for text in ["霸王别姬", "serendipity", "See you tomorrow at the station.", "https://example.com/a/b?c=1", "我们今年一共招了 35 个人",
                     "TypeError: Cannot read properties of undefined", "2026-12-31 10:30", "internationalization", "/usr/local/share/something/else",
                     "忘记密码怎么办"] {
            XCTAssertFalse(SuggestPrivacy.looksSecret(text), text)
        }
    }

    func testWhatJevIsSentAndWhatIsReadBack() throws {
        let data = try JevClient.body("霸王别姬", conditions: ["id-b": "一个英文单词", "id-a": "一部电影的名字"])
        let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let questions = try XCTUnwrap(sent["questions"] as? [String: [String: String]])
        XCTAssertEqual(questions["q0"]?["instructions"], "一部电影的名字")
        XCTAssertFalse(String(data: data, encoding: .utf8)!.contains("id-a"))
        let reply = Data(#"{"answers": {"q0": {"type": "noul", "noul": 0.97}, "q1": {"type": "noul", "noul": 0.02}}}"#.utf8)
        XCTAssertEqual(try JevClient.read(reply, ids: ["id-b", "id-a"]), ["id-a": 0.97, "id-b": 0.02])
        XCTAssertThrowsError(try JevClient.read(Data("{}".utf8), ids: ["a"]))
    }
}
