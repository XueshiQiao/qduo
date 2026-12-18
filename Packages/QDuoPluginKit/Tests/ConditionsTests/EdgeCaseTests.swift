import XCTest
import PluginModel
@testable import Conditions

/// Boundaries found while implementing step 3, block 2 (conditions).
final class ConditionParserEdgeCaseTests: XCTestCase {

    let plugin = ConditionParser(allowJS: true)

    private func issues(_ v: JSONValue) -> [ValidationIssue] { plugin.parse(v, path: "when").1 }
    private func parse(_ v: JSONValue) -> Condition? { plugin.parse(v, path: "when").0 }

    func testListsWithWrongElements() {
        XCTAssertEqual(issues(["app": ["a.b", 3]]), [ValidationIssue(.error, "when.app[1]", .wrongType, ["string", "number"])])
        XCTAssertEqual(issues(["app": 3]), [ValidationIssue(.error, "when.app", .wrongType, ["string or array", "number"])])
        XCTAssertEqual(issues(["app": ""]), [ValidationIssue(.error, "when.app", .emptyValue)])
        XCTAssertEqual(issues(["has": ["url", "colour"]]), [ValidationIssue(.error, "when.has[1]", .invalidCondition, ["unknown kind: colour"])])
        XCTAssertEqual(issues(["lang": ["en", "english"]]), [ValidationIssue(.error, "when.lang[1]", .invalidLanguageCode, ["english"])])
    }

    func testEmptyArrayAsAWholeCondition() {
        XCTAssertEqual(issues([]), [ValidationIssue(.error, "when", .emptyValue)])
        XCTAssertEqual(issues([["lang": "en"], 3]), [ValidationIssue(.error, "when[1]", .wrongType, ["object or array", "number"])])
    }

    func testScriptObjectForm() {
        XCTAssertEqual(issues(["script": ["only": true]]), [ValidationIssue(.error, "when.script.of", .missingField)])
        XCTAssertEqual(issues(["script": ["of": "han", "only": "yes"]]), [ValidationIssue(.error, "when.script.only", .wrongType, ["boolean", "string"])])
        let (c, found) = plugin.parse(["script": ["of": "han", "extra": 1]], path: "when")
        XCTAssertEqual(c, .script([.han], only: false))
        XCTAssertEqual(found, [ValidationIssue(.warning, "when.script.extra", .unknownField, ["extra"])])
    }

    func testRegexObjectForm() {
        XCTAssertEqual(issues(["regex": ["flags": "i"]]), [ValidationIssue(.error, "when.regex.pattern", .missingField)])
        XCTAssertEqual(issues(["regex": ["pattern": 3]]), [ValidationIssue(.error, "when.regex.pattern", .wrongType, ["string", "number"])])
        XCTAssertEqual(issues(["regex": ["pattern": "a", "flags": 1]]), [ValidationIssue(.error, "when.regex.flags", .wrongType, ["string", "number"])])
        XCTAssertEqual(issues(["regex": ["pattern": "("]]), [ValidationIssue(.error, "when.regex.pattern", .invalidRegex, ["("])])
        XCTAssertEqual(issues(["regex": ""]), [ValidationIssue(.error, "when.regex", .emptyValue)])
        XCTAssertEqual(issues(["regex": 3]), [ValidationIssue(.error, "when.regex", .wrongType, ["string or object", "number"])])
        XCTAssertEqual(parse(["regex": ["pattern": "a", "flags": ""]]), .regex(pattern: "a", caseInsensitive: false))
        let (c, found) = plugin.parse(["regex": ["pattern": "a", "multiline": true]], path: "when")
        XCTAssertEqual(c, .regex(pattern: "a", caseInsensitive: false))
        XCTAssertEqual(found, [ValidationIssue(.warning, "when.regex.multiline", .unknownField, ["multiline"])])
    }

    func testBoundsShapes() {
        XCTAssertEqual(issues(["length": 5]), [ValidationIssue(.error, "when.length", .wrongType, ["object", "number"])])
        XCTAssertEqual(issues(["lines": ["min": 1.5]]), [ValidationIssue(.error, "when.lines.min", .wrongType, ["integer", "number"])])
        XCTAssertEqual(issues(["lines": ["max": "3"]]), [ValidationIssue(.error, "when.lines.max", .wrongType, ["integer", "string"])])
        XCTAssertEqual(parse(["length": ["min": 0, "max": 0]]), .length(min: 0, max: 0))
        let (c, found) = plugin.parse(["length": ["max": 3, "maximum": 4]], path: "when")
        XCTAssertEqual(c, .length(min: nil, max: 3))
        XCTAssertEqual(found, [ValidationIssue(.warning, "when.length.maximum", .unknownField, ["maximum"])])
    }

    func testJSNameOfTheWrongType() {
        XCTAssertEqual(issues(["js": 3]), [ValidationIssue(.error, "when.js", .wrongType, ["string", "number"])])
    }

    /// One bad child makes the whole tree unusable, but every child is still checked.
    func testOneBadChildFailsTheTree() {
        let (c, found) = plugin.parse(["any": [["lang": "en"], ["link": 1], ["length": [:]]]], path: "when")
        XCTAssertNil(c)
        XCTAssertEqual(found.count, 2)
        XCTAssertNil(parse(["lang": "en", "link": 1]))
    }

    func testWarningsAloneKeepTheCondition() {
        XCTAssertNotNil(parse(["not": ["script": ["of": ["latin"], "x": 1]]]))
    }
}

final class ConditionEvaluatorEdgeCaseTests: XCTestCase {

    let facts = FakeFacts()
    let js = FakeJS()
    let evaluator = ConditionEvaluator(now: { 0 }, regex: FakeRegex())

    func testJSWithoutScriptFactsSendsNoScripts() {
        facts.scriptSet = nil
        js.results["a"] = .yes
        XCTAssertEqual(evaluator.evaluate(.js("a"), facts: facts, js: js, deadline: 1), .yes)
        XCTAssertEqual(js.lastSelection?.scripts, [])
    }

    func testSelectionScriptsAreSorted() {
        let sel = ConditionSelection.from(facts, language: nil, scripts: [.latin, .cyrillic, .han])
        XCTAssertEqual(sel.scripts, [.cyrillic, .han, .latin])
    }

    func testLangStopsAtTheFirstYes() {
        facts.languages = ["en": true, "ja": false]
        XCTAssertEqual(evaluator.evaluate(.lang(["en", "ja", "ko"]), facts: facts, js: nil, deadline: 1), .yes)
        XCTAssertEqual(facts.factCalls, 1)
    }

    func testUnknownThenYesInsideALeafIsYes() {
        facts.languages = ["xx": nil, "en": true]
        XCTAssertEqual(evaluator.evaluate(.lang(["xx", "en"]), facts: facts, js: nil, deadline: 1), .yes)
    }

    func testAllKeepsTheFirstUnknownReason() {
        js.results = ["a": .unknown(.threw), "b": .unknown(.notBoolean)]
        XCTAssertEqual(evaluator.evaluate(.all([.js("a"), .js("b")]), facts: facts, js: js, deadline: 1), .unknown(.threw))
        XCTAssertEqual(evaluator.evaluate(.any([.js("b"), .js("a")]), facts: facts, js: js, deadline: 1), .unknown(.notBoolean))
    }

    /// Two separate evaluations each make their own request: answers are not
    /// carried from one selection to the next.
    func testEachEvaluationAsksAgain() {
        js.results = ["a": .yes]
        _ = evaluator.evaluate(.js("a"), facts: facts, js: js, deadline: 1)
        _ = evaluator.evaluate(.js("a"), facts: facts, js: js, deadline: 1)
        XCTAssertEqual(js.requests.count, 2)
    }

    func testAppMatchingIgnoresCase() {
        facts.appBundleID = "com.apple.Safari"
        XCTAssertEqual(evaluator.evaluate(.app(["COM.APPLE.SAFARI"]), facts: facts, js: nil, deadline: 1), .yes)
    }

    func testScriptRules() {
        XCTAssertFalse(EvaluationRun.scripts([], match: [.latin], only: true))   // "123" is not "only latin"
        XCTAssertFalse(EvaluationRun.scripts([], match: [.latin], only: false))
        XCTAssertTrue(EvaluationRun.scripts([.katakana], match: [.kana], only: false))
        XCTAssertFalse(EvaluationRun.scripts([.katakana], match: [.hiragana], only: false))
        XCTAssertTrue(EvaluationRun.scripts([.kana], match: [.kana], only: true))
        XCTAssertFalse(EvaluationRun.scripts([.kana, .hiragana], match: [.hiragana], only: true))
    }

    func testBoundsAreInclusive() {
        XCTAssertTrue(EvaluationRun.within(5, 5, 5))
        XCTAssertFalse(EvaluationRun.within(4, 5, nil))
        XCTAssertFalse(EvaluationRun.within(6, nil, 5))
        XCTAssertTrue(EvaluationRun.within(6, nil, nil))
    }
}

final class ConditionSelectionEdgeCaseTests: XCTestCase {

    func testCutKeepsWholeCharacters() {
        XCTAssertEqual(ConditionSelection.cut("ab👍🏽c", toUTF8Bytes: 9), "ab")
        XCTAssertEqual(ConditionSelection.cut("ab👍🏽c", toUTF8Bytes: 10), "ab👍🏽")
        XCTAssertEqual(ConditionSelection.cut("abc", toUTF8Bytes: 3), "abc")
        XCTAssertEqual(ConditionSelection.cut("abc", toUTF8Bytes: 0), "")
    }
}

final class TimedRegexEdgeCaseTests: XCTestCase {

    func testInvalidPatternIsCachedAndNotTimed() {
        var asked = 0
        let m = TimedRegexMatcher(now: { asked += 1; return 0 }, onFirstTimeout: { _ in XCTFail("no timeout expected") })
        XCTAssertEqual(m.firstMatch(pattern: "(", caseInsensitive: false, in: "x", deadline: 1), .invalidPattern)
        XCTAssertEqual(m.firstMatch(pattern: "(", caseInsensitive: false, in: "x", deadline: 1), .invalidPattern)
        XCTAssertEqual(asked, 0)
    }

    func testCaseSensitivityIsPartOfTheCacheKey() {
        let m = TimedRegexMatcher(now: { 0 }, onFirstTimeout: { _ in })
        XCTAssertEqual(m.firstMatch(pattern: "abc", caseInsensitive: true, in: "ABC", deadline: 1), .matched)
        XCTAssertEqual(m.firstMatch(pattern: "abc", caseInsensitive: false, in: "ABC", deadline: 1), .notMatched)
    }

    func testEmptyTextAndNonASCII() {
        let m = TimedRegexMatcher(now: { 0 }, onFirstTimeout: { _ in })
        XCTAssertEqual(m.firstMatch(pattern: "^$", caseInsensitive: false, in: "", deadline: 1), .matched)
        XCTAssertEqual(m.firstMatch(pattern: "翻译$", caseInsensitive: false, in: "👍🏽 翻译", deadline: 1), .matched)
    }
}

final class JSConditionHealthEdgeCaseTests: XCTestCase {

    let p = PluginID(unchecked: "com.example.a")

    /// A kill exactly one window old no longer counts.
    func testWindowBoundary() {
        var h = JSConditionHealth()
        h.recordKill(plugin: p, at: 0)
        h.recordKill(plugin: p, at: 1)
        h.recordKill(plugin: p, at: PluginLimits.conditionKillWindow)
        XCTAssertFalse(h.isDisabled(p, at: PluginLimits.conditionKillWindow))
        h.recordKill(plugin: p, at: PluginLimits.conditionKillWindow + 0.5)
        XCTAssertTrue(h.isDisabled(p, at: PluginLimits.conditionKillWindow + 0.5))
    }

    func testResetClearsTheCount() {
        var h = JSConditionHealth()
        h.recordKill(plugin: p, at: 0)
        h.recordKill(plugin: p, at: 1)
        h.reset(p)
        h.recordKill(plugin: p, at: 2)
        XCTAssertFalse(h.isDisabled(p, at: 2))
    }
}
