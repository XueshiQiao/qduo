import XCTest
import PluginModel
import Conditions

final class SuggestRankerTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func candidate(_ id: String, _ verdict: SuggestVerdict, isSpecific: Bool = true, isOffered: Bool = false) -> SuggestCandidate {
        SuggestCandidate(action: PopBarActionConfig(id: id, title: id, iconSymbol: "x", kind: .ai), verdict: verdict,
                         isSpecific: isSpecific, isOffered: isOffered)
    }

    private func uses(_ id: String, _ count: Int, of textClass: String = "en-word", app: String? = nil, daysAgo: Double = 1,
                      wasSuggested: Bool = false) -> [SuggestHabits.Use] {
        (0..<count).map { _ in SuggestHabits.Use(actionID: id, textClass: textClass, app: app, date: now.addingTimeInterval(-daysAgo * 86_400), wasSuggested: wasSuggested) }
    }

    private func pick(_ candidates: [SuggestCandidate], uses: [SuggestHabits.Use] = [], popups: Int = 0, app: String? = nil) -> Suggestion {
        let habits = SuggestHabits(uses: uses, popups: [SuggestHabits.recommending("word"): popups, "en-word": 500], popupsSince: now.addingTimeInterval(-10 * 86_400))
        return SuggestRanker.suggestion(from: candidates, in: .init(textClass: "en-word", app: app, habits: habits, now: now))
    }

    func testWhatFitsIsRecommendedWithoutAnyHistory() {
        let found = pick([candidate("sum", .doesNotFit), candidate("word", .fits), candidate("any", .general), candidate("film", .needsModel),
                          candidate("late", .cannotTell), candidate("off", .never)])
        XCTAssertEqual(found.actions.map(\.id), ["word"])
        XCTAssertEqual(found.bestID, "word")
        XCTAssertTrue(found.isClear)
        XCTAssertTrue(found.actions[0].isSuggested)
    }

    func testNothingFitsNothingIsRecommended() {
        XCTAssertEqual(pick([candidate("a", .doesNotFit), candidate("b", .general)]), Suggestion())
    }

    func testAtMostThreeInTheOrderOfTheList() {
        let all = ["a", "b", "c", "d", "e"].map { candidate($0, .fits) }
        XCTAssertEqual(pick(all).actions.map(\.id), ["a", "b", "c"])
        let used = pick(all, uses: uses("e", 6) + uses("c", 3))
        XCTAssertEqual(used.actions.map(\.id), ["a", "c", "e"])
        XCTAssertEqual(used.bestID, "e")
    }

    func testAGeneralActionNeedsAHabitOnSuchTexts() {
        let any = [candidate("any", .general)]
        XCTAssertEqual(pick(any, uses: uses("any", 1)), Suggestion())
        XCTAssertEqual(pick(any, uses: uses("any", 40, of: "ja-text")), Suggestion())
        let found = pick(any, uses: uses("any", 10))
        XCTAssertEqual(found.actions.map(\.id), ["any"])
        XCTAssertFalse(found.isClear, "a habit lights the button; it does not open it")
        XCTAssertEqual(pick(any, uses: uses("any", 3) + uses("other", 60)), Suggestion(), "a small share is no habit")
    }

    func testNewerUsesAndTheSameAppCountMore() {
        let two = [candidate("old", .general), candidate("new", .general)]
        XCTAssertEqual(pick(two, uses: uses("old", 10, daysAgo: 80) + uses("new", 8)).bestID, "new")
        XCTAssertEqual(pick(two, uses: uses("old", 10, app: "a") + uses("new", 8, app: "b"), app: "b").bestID, "new")
    }

    func testPicksFromTheRecommendationsCountLess() {
        let two = [candidate("offered", .general), candidate("sought", .general)]
        XCTAssertEqual(pick(two, uses: uses("offered", 10, wasSuggested: true) + uses("sought", 7)).bestID, "sought")
    }

    func testOnesOwnComeBeforeOnesNotAdded() {
        XCTAssertEqual(pick([candidate("theirs", .fits, isOffered: true), candidate("own", .fits)]).bestID, "own")
    }

    func testItStopsOpeningByItselfWhenNobodyClicks() {
        let word = [candidate("word", .fits)]
        XCTAssertTrue(pick(word, popups: 39).isClear)
        XCTAssertFalse(pick(word, popups: 40).isClear)
        XCTAssertTrue(pick(word, uses: uses("word", 4), popups: 40).isClear)
        XCTAssertFalse(pick(word, uses: uses("word", 4, daysAgo: 30), popups: 40).isClear, "clicks from before popups were counted")
    }

    func testAConditionHalfOfAllTextsMeetNeedsSomeHabit() {
        let chinese = [candidate("chinese", .fits, isSpecific: false)]
        XCTAssertEqual(pick(chinese), Suggestion())
        let found = pick(chinese, uses: uses("chinese", 3))
        XCTAssertEqual(found.actions.map(\.id), ["chinese"])
        XCTAssertFalse(found.isClear)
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
        XCTAssertEqual(placed[0].children.map(\.id), ["word"])
        XCTAssertEqual(placed[2].children.count, 2, "a copy: the action stays in its group")
    }

    func testTheButtonKeepsItsPlaceWithNothingInIt() {
        let placed = SuggestRing.placing(worked("今天下午开会", ring).suggestion, in: ring, isLast: true, keepsEmpty: true, manifests: [:])
        XCTAssertEqual(placed.map(\.id), ["outer", "group", SuggestRing.groupID])
        XCTAssertTrue(placed[2].children.isEmpty)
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
