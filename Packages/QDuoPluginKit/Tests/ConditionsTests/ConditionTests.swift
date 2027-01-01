import XCTest
import PluginModel
@testable import Conditions

final class ConditionParserTests: XCTestCase {

    let plugin = ConditionParser(allowJS: true)
    let ordinary = ConditionParser(allowJS: false)

    private func parse(_ v: JSONValue, _ p: ConditionParser? = nil) -> Condition? {
        let (c, issues) = (p ?? plugin).parse(v, path: "when")
        XCTAssertEqual(issues, [], "\(v)")
        return c
    }

    private func issues(_ v: JSONValue, _ p: ConditionParser? = nil) -> [ValidationIssue] {
        (p ?? plugin).parse(v, path: "when").1
    }

    func testLeaves() {
        XCTAssertEqual(parse(["lang": "ja"]), .lang(["ja"]))
        XCTAssertEqual(parse(["lang": ["en", "zh-Hans"]]), .lang(["en", "zh-Hans"]))
        XCTAssertEqual(parse(["script": "kana"]), .script([.kana], only: false))
        XCTAssertEqual(parse(["script": ["han", "kana"]]), .script([.han, .kana], only: false))
        XCTAssertEqual(parse(["script": ["of": ["latin"], "only": true]]), .script([.latin], only: true))
        XCTAssertEqual(parse(["is": "url"]), .isKind([.url]))
        XCTAssertEqual(parse(["has": ["email", "phone"]]), .hasKind([.email, .phone]))
        XCTAssertEqual(parse(["regex": "^[A-Z]+-\\d+$"]), .regex(pattern: "^[A-Z]+-\\d+$", caseInsensitive: false))
        XCTAssertEqual(parse(["regex": ["pattern": "abc", "flags": "i"]]), .regex(pattern: "abc", caseInsensitive: true))
        XCTAssertEqual(parse(["length": ["max": 300]]), .length(min: nil, max: 300))
        XCTAssertEqual(parse(["lines": ["min": 2, "max": 2]]), .lines(min: 2, max: 2))
        XCTAssertEqual(parse(["app": "com.apple.Terminal"]), .app(["com.apple.Terminal"]))
        XCTAssertEqual(parse(["link": true]), .link(true))
        XCTAssertEqual(parse(["js": "isIssue"]), .js("isIssue"))
    }

    func testCombinators() {
        XCTAssertEqual(parse(["all": [["lang": "en"], ["not": ["app": ["a.b"]]]]]),
                       .all([.lang(["en"]), .not(.app(["a.b"]))]))
        XCTAssertEqual(parse(["any": [["lang": "ja"], ["lang": "ko"]]]), .any([.lang(["ja"]), .lang(["ko"])]))
    }

    func testArrayMeansAll() {
        XCTAssertEqual(parse([["lang": "en"], ["link": false]]), .all([.lang(["en"]), .link(false)]))
    }

    func testSeveralKeysMeanAllInKeyOrder() {
        XCTAssertEqual(parse(["lang": "en", "app": "a.b", "length": ["max": 5]]),
                       .all([.app(["a.b"]), .lang(["en"]), .length(min: nil, max: 5)]))
    }

    func testJSRules() {
        XCTAssertEqual(issues(["js": "x"], ordinary), [ValidationIssue(.error, "when.js", .jsConditionNotAllowed)])
        XCTAssertEqual(issues(["not": ["js": "x"]], ordinary), [ValidationIssue(.error, "when.not.js", .jsConditionNotAllowed)])
        let known = ConditionParser(allowJS: true, knownJSFunctions: ["isIssue"])
        XCTAssertEqual(issues(["js": "nope"], known), [ValidationIssue(.error, "when.js", .jsConditionUnknownFunction, ["nope"])])
        XCTAssertEqual(issues(["js": "isIssue"], known), [])
        XCTAssertEqual(issues(["js": "1bad"]), [ValidationIssue(.error, "when.js", .invalidIdentifier, ["1bad"])])
    }

    func testErrorsAreCollectedWithPaths() {
        let v: JSONValue = ["all": [["lang": []], ["regex": "("], ["length": ["min": 5, "max": 2]],
                                    ["is": "colour"], ["frobnicate": 1], ["link": "yes"]]]
        XCTAssertEqual(issues(v), [
            ValidationIssue(.error, "when.all[0].lang", .emptyValue),
            ValidationIssue(.error, "when.all[1].regex", .invalidRegex, ["("]),
            ValidationIssue(.error, "when.all[2].length", .invalidCondition, ["min > max"]),
            ValidationIssue(.error, "when.all[3].is", .invalidCondition, ["unknown kind: colour"]),
            ValidationIssue(.error, "when.all[4].frobnicate", .invalidCondition, ["unknown test: frobnicate"]),
            ValidationIssue(.error, "when.all[5].link", .wrongType, ["boolean", "string"]),
        ])
    }

    func testMoreErrors() {
        XCTAssertEqual(issues(["all": []]), [ValidationIssue(.error, "when.all", .emptyValue)])
        XCTAssertEqual(issues(["any": "x"]), [ValidationIssue(.error, "when.any", .wrongType, ["array", "string"])])
        XCTAssertEqual(issues(["length": [:]]), [ValidationIssue(.error, "when.length", .invalidCondition, ["needs min or max"])])
        XCTAssertEqual(issues(["length": ["min": -1]]), [ValidationIssue(.error, "when.length.min", .invalidCondition, ["must be ≥ 0"])])
        XCTAssertEqual(issues(["script": ["of": ["elvish"]]]), [ValidationIssue(.error, "when.script.of[0]", .invalidCondition, ["unknown script: elvish"])])
        XCTAssertEqual(issues(["regex": ["pattern": "a", "flags": "x"]]), [ValidationIssue(.error, "when.regex.flags", .invalidCondition, ["unsupported flags: x"])])
        XCTAssertEqual(issues(["lang": "english"]), [ValidationIssue(.error, "when.lang", .invalidLanguageCode, ["english"])])
        XCTAssertEqual(issues(3), [ValidationIssue(.error, "when", .wrongType, ["object or array", "number"])])
        XCTAssertEqual(issues([:]), [ValidationIssue(.error, "when", .emptyValue)])
    }

    func testJSFunctionNames() {
        let c = parse(["any": [["js": "a"], ["not": ["js": "b"]], ["all": [["js": "a"], ["lang": "en"]]]]])
        XCTAssertEqual(c?.jsFunctionNames, ["a", "b"])
        XCTAssertEqual(Condition.lang(["en"]).jsFunctionNames, [])
    }
}

// MARK: - Evaluation

final class FakeFacts: SelectionFacts {
    var text = "QDUO-123"
    var characterCount = 8
    var lineCount = 1
    var appBundleID: String? = "com.apple.Safari"
    var hasLink = false
    var isEditable: Bool?
    var languages: [String: Bool?] = ["en": true, "ja": false]
    var primary: String? = "en"
    var scriptSet: Set<TextScript>? = [.latin]
    var kinds: [String: Bool?] = [:]
    var factCalls = 0

    func isLanguage(_ language: String, deadline: TimeInterval) -> Bool? {
        factCalls += 1
        return languages[language] ?? false
    }
    func primaryLanguage(deadline: TimeInterval) -> String? { primary }
    func scripts(deadline: TimeInterval) -> Set<TextScript>? { factCalls += 1; return scriptSet }
    func matches(_ kind: TextKind, whole: Bool, deadline: TimeInterval) -> Bool? {
        factCalls += 1
        return kinds["\(kind.rawValue)/\(whole)"] ?? false
    }
}

final class FakeRegex: RegexMatching {
    var result: RegexOutcome = .matched
    var calls = 0
    func firstMatch(pattern: String, caseInsensitive: Bool, in text: String, deadline: TimeInterval) -> RegexOutcome {
        calls += 1
        return result
    }
}

final class FakeJS: JSConditionRunner {
    var results: [String: Tri] = [:]
    /// One entry per request: the functions asked for.
    var requests: [[String]] = []
    var lastSelection: ConditionSelection?
    var calls: [String] { requests.flatMap { $0 } }
    func evaluate(functions: [String], selection: ConditionSelection, deadline: TimeInterval) -> [String: Tri] {
        requests.append(functions.sorted())
        lastSelection = selection
        var out: [String: Tri] = [:]
        for f in functions { out[f] = results[f] ?? .unknown(.functionMissing) }
        return out
    }
}

final class ConditionEvaluatorTests: XCTestCase {

    var clock: TimeInterval = 100
    let facts = FakeFacts()
    let regex = FakeRegex()
    let js = FakeJS()
    lazy var evaluator = ConditionEvaluator(now: { [unowned self] in self.clock }, regex: regex)

    private func eval(_ c: Condition, deadline: TimeInterval = 1_000) -> Tri {
        evaluator.evaluate(c, facts: facts, js: js, deadline: deadline)
    }

    func testShows() {
        XCTAssertTrue(Tri.yes.shows)
        XCTAssertFalse(Tri.no.shows)
        XCTAssertTrue(Tri.unknown(.timedOut).shows)
    }

    func testLeaves() {
        XCTAssertEqual(eval(.lang(["en"])), .yes)
        XCTAssertEqual(eval(.lang(["ja"])), .no)
        XCTAssertEqual(eval(.lang(["ja", "en"])), .yes)
        XCTAssertEqual(eval(.app(["com.apple.Safari"])), .yes)
        XCTAssertEqual(eval(.app(["com.apple.Terminal"])), .no)
        XCTAssertEqual(eval(.link(false)), .yes)
        XCTAssertEqual(eval(.link(true)), .no)
        XCTAssertEqual(eval(.length(min: 1, max: 8)), .yes)
        XCTAssertEqual(eval(.length(min: 9, max: nil)), .no)
        XCTAssertEqual(eval(.lines(min: nil, max: 1)), .yes)
        XCTAssertEqual(eval(.lines(min: 2, max: nil)), .no)
        XCTAssertEqual(eval(.regex(pattern: "x", caseInsensitive: false)), .yes)
        regex.result = .notMatched
        XCTAssertEqual(eval(.regex(pattern: "x", caseInsensitive: false)), .no)
    }

    func testAppLeafWithoutFrontmostApp() {
        facts.appBundleID = nil
        XCTAssertEqual(eval(.app(["a.b"])), .no)
    }

    func testScriptLeaf() {
        facts.scriptSet = [.latin, .han]
        XCTAssertEqual(eval(.script([.han], only: false)), .yes)
        XCTAssertEqual(eval(.script([.han], only: true)), .no)
        XCTAssertEqual(eval(.script([.han, .latin], only: true)), .yes)
        XCTAssertEqual(eval(.script([.hangul], only: false)), .no)
        // kana = hiragana or katakana
        facts.scriptSet = [.hiragana]
        XCTAssertEqual(eval(.script([.kana], only: false)), .yes)
        XCTAssertEqual(eval(.script([.kana], only: true)), .yes)
        facts.scriptSet = nil
        XCTAssertEqual(eval(.script([.han], only: false)), .unknown(.unavailable))
    }

    func testKindLeaves() {
        facts.kinds = ["url/true": true, "email/false": true]
        XCTAssertEqual(eval(.isKind([.url])), .yes)
        XCTAssertEqual(eval(.isKind([.email])), .no)
        XCTAssertEqual(eval(.hasKind([.email])), .yes)
        XCTAssertEqual(eval(.hasKind([.phone, .email])), .yes)
        facts.kinds = ["path/true": nil]
        XCTAssertEqual(eval(.isKind([.path])), .unknown(.unavailable))
    }

    func testUnavailableFacts() {
        facts.languages = ["en": nil]
        XCTAssertEqual(eval(.lang(["en"])), .unknown(.unavailable))
        regex.result = .timedOut
        XCTAssertEqual(eval(.regex(pattern: "x", caseInsensitive: false)), .unknown(.timedOut))
        regex.result = .invalidPattern
        XCTAssertEqual(eval(.regex(pattern: "x", caseInsensitive: false)), .unknown(.unavailable))
    }

    func testAllRules() {
        XCTAssertEqual(eval(.all([])), .yes)
        XCTAssertEqual(eval(.all([.link(false), .app(["com.apple.Safari"])])), .yes)
        XCTAssertEqual(eval(.all([.link(false), .link(true)])), .no)
        XCTAssertEqual(eval(.all([.js("missing"), .link(false)])), .unknown(.functionMissing))
        // no wins over unknown
        XCTAssertEqual(eval(.all([.js("missing"), .link(true)])), .no)
    }

    func testAllStopsAtFirstNo() {
        _ = eval(.all([.link(true), .lang(["en"])]))
        XCTAssertEqual(facts.factCalls, 0)
    }

    func testAnyRules() {
        XCTAssertEqual(eval(.any([])), .no)
        XCTAssertEqual(eval(.any([.link(true), .link(false)])), .yes)
        XCTAssertEqual(eval(.any([.link(true), .app(["x.y"])])), .no)
        XCTAssertEqual(eval(.any([.js("missing"), .link(true)])), .unknown(.functionMissing))
        // yes wins over unknown
        XCTAssertEqual(eval(.any([.js("missing"), .link(false)])), .yes)
    }

    func testAnyStopsAtFirstYes() {
        _ = eval(.any([.link(false), .lang(["en"])]))
        XCTAssertEqual(facts.factCalls, 0)
    }

    func testNotKeepsUnknown() {
        XCTAssertEqual(eval(.not(.link(true))), .yes)
        XCTAssertEqual(eval(.not(.link(false))), .no)
        js.results["slow"] = .unknown(.timedOut)
        XCTAssertEqual(eval(.not(.js("slow"))), .unknown(.timedOut))
    }

    func testJSLeaf() {
        js.results["isIssue"] = .yes
        XCTAssertEqual(eval(.js("isIssue")), .yes)
        XCTAssertEqual(js.lastSelection?.text, "QDUO-123")
        XCTAssertEqual(js.lastSelection?.appBundleID, "com.apple.Safari")
        XCTAssertEqual(js.lastSelection?.lang, "en")
        js.results["isIssue"] = .no
        XCTAssertEqual(eval(.js("isIssue")), .no)
    }

    func testJSLeafWithoutRunner() {
        XCTAssertEqual(evaluator.evaluate(.js("x"), facts: facts, js: nil, deadline: 1_000), .unknown(.hostUnavailable))
    }

    func testAllJSLeavesGoInOneRequest() {
        js.results = ["a": .yes, "b": .yes]
        XCTAssertEqual(eval(.all([.js("a"), .not(.js("b"))])), .no)
        XCTAssertEqual(js.requests, [["a", "b"]])
    }

    func testBuiltInLeavesBeforeJS() {
        // The js leaf is written first, but a built-in "no" decides the `all`
        // without the selection ever leaving the app.
        js.results = ["a": .yes]
        XCTAssertEqual(eval(.all([.js("a"), .link(true)])), .no)
        XCTAssertTrue(js.requests.isEmpty)
        XCTAssertEqual(eval(.any([.js("a"), .link(false)])), .yes)
        XCTAssertTrue(js.requests.isEmpty)
    }

    func testRunnerMissingAFunctionIsUnknown() {
        final class Forgetful: JSConditionRunner {
            func evaluate(functions: [String], selection: ConditionSelection, deadline: TimeInterval) -> [String: Tri] { [:] }
        }
        XCTAssertEqual(evaluator.evaluate(.js("a"), facts: facts, js: Forgetful(), deadline: 1_000), .unknown(.hostUnavailable))
    }

    func testDeadline() {
        clock = 200
        XCTAssertEqual(eval(.lang(["en"]), deadline: 150), .unknown(.timedOut))
        XCTAssertEqual(facts.factCalls, 0)
        XCTAssertEqual(regex.calls, 0)
        XCTAssertTrue(js.calls.isEmpty)
        _ = eval(.js("a"), deadline: 150)
        XCTAssertTrue(js.calls.isEmpty)
    }

    func testDeadlinePassingMidway() {
        // The first leaf runs, then time is up: the second is unknown(.timedOut).
        let slowFacts = FakeFacts()
        let ev = ConditionEvaluator(now: { [unowned self] in self.clock }, regex: regex)
        clock = 100
        regex.result = .matched
        // Advance the clock when the regex runs.
        final class AdvancingRegex: RegexMatching {
            var advance: () -> Void = {}
            func firstMatch(pattern: String, caseInsensitive: Bool, in text: String, deadline: TimeInterval) -> RegexOutcome {
                advance(); return .matched
            }
        }
        let advancing = AdvancingRegex()
        advancing.advance = { [unowned self] in self.clock = 300 }
        let ev2 = ConditionEvaluator(now: { [unowned self] in self.clock }, regex: advancing)
        XCTAssertEqual(ev2.evaluate(.all([.regex(pattern: "a", caseInsensitive: false), .lang(["en"])]),
                                    facts: slowFacts, js: nil, deadline: 200), .unknown(.timedOut))
        _ = ev
    }
}

final class ConditionSelectionTests: XCTestCase {

    func testTextIsCutButCountsAreWhole() {
        let facts = FakeFacts()
        facts.text = String(repeating: "中", count: 10_000)    // 30,000 bytes
        facts.characterCount = 10_000
        facts.lineCount = 1
        let sel = ConditionSelection.from(facts, language: "zh-Hans", scripts: [.han])
        XCTAssertLessThanOrEqual(sel.text.utf8.count, PluginLimits.maxConditionTextBytes)
        XCTAssertEqual(sel.text.utf8.count % 3, 0)            // no half character
        XCTAssertEqual(sel.length, 10_000)
        XCTAssertEqual(sel.lang, "zh-Hans")
        XCTAssertEqual(sel.scripts, [.han])
    }

    func testJSON() {
        let sel = ConditionSelection(text: "x", length: 1, lines: 1, lang: nil, scripts: [.latin, .han],
                                     appBundleID: nil, hasLink: true)
        XCTAssertEqual(sel.json, ["text": "x", "length": 1, "lines": 1, "scripts": ["han", "latin"], "hasLink": true])
        let withAll = ConditionSelection(text: "x", length: 1, lines: 1, lang: "en", scripts: [],
                                         appBundleID: "a.b", hasLink: false)
        XCTAssertEqual(withAll.json, ["text": "x", "length": 1, "lines": 1, "lang": "en", "scripts": [],
                                      "app": "a.b", "hasLink": false])
    }
}

final class TimedRegexMatcherTests: XCTestCase {

    var timeouts: [String] = []
    lazy var m = TimedRegexMatcher(now: { ProcessInfo.processInfo.systemUptime }, onFirstTimeout: { [unowned self] in self.timeouts.append($0) })

    func testMatches() {
        let far = ProcessInfo.processInfo.systemUptime + 10
        XCTAssertEqual(m.firstMatch(pattern: "^[A-Z]+-\\d+$", caseInsensitive: false, in: "QDUO-12", deadline: far), .matched)
        XCTAssertEqual(m.firstMatch(pattern: "^[a-z]+$", caseInsensitive: false, in: "ABC", deadline: far), .notMatched)
        XCTAssertEqual(m.firstMatch(pattern: "^[a-z]+$", caseInsensitive: true, in: "ABC", deadline: far), .matched)
    }

    func testBadPattern() {
        XCTAssertEqual(m.firstMatch(pattern: "(", caseInsensitive: false, in: "x", deadline: .infinity), .invalidPattern)
    }

    /// `^(a+)+$` on 27 a's and a b took over a second in the research measurements.
    /// The bound is generous (1 s) so a busy machine running tests in parallel
    /// does not make this flaky; without the stop it would run for minutes.
    func testCatastrophicBacktrackingIsStoppedAndLoggedOnce() {
        let start = ProcessInfo.processInfo.systemUptime
        let text = String(repeating: "a", count: 30) + "b"
        XCTAssertEqual(m.firstMatch(pattern: "^(a+)+$", caseInsensitive: false, in: text, deadline: start + 0.01), .timedOut)
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, 1)
        _ = m.firstMatch(pattern: "^(a+)+$", caseInsensitive: false, in: text, deadline: ProcessInfo.processInfo.systemUptime + 0.01)
        XCTAssertEqual(timeouts, ["^(a+)+$"], "reported once per pattern, never with the text")
    }

    func testPastDeadlineDoesNotRun() {
        let early = TimedRegexMatcher(now: { 100 }, onFirstTimeout: { _ in })
        XCTAssertEqual(early.firstMatch(pattern: "a", caseInsensitive: false, in: "a", deadline: 50), .timedOut)
    }
}

final class JSConditionHealthTests: XCTestCase {

    let p = PluginID(unchecked: "com.example.a")
    let q = PluginID(unchecked: "com.example.b")

    func testDisabledAfterThreeKillsInTenMinutes() {
        var h = JSConditionHealth()
        h.recordKill(plugin: p, at: 0)
        h.recordKill(plugin: p, at: 100)
        XCTAssertFalse(h.isDisabled(p, at: 100))
        h.recordKill(plugin: p, at: 599)
        XCTAssertTrue(h.isDisabled(p, at: 599))
        XCTAssertFalse(h.isDisabled(q, at: 599))
        // Stays off until reset, even much later.
        XCTAssertTrue(h.isDisabled(p, at: 100_000))
        h.reset(p)
        XCTAssertFalse(h.isDisabled(p, at: 100_001))
    }

    func testOldKillsFallOutOfTheWindow() {
        var h = JSConditionHealth()
        h.recordKill(plugin: p, at: 0)
        h.recordKill(plugin: p, at: 200)
        h.recordKill(plugin: p, at: 700)   // the first is now more than 600 s old
        XCTAssertFalse(h.isDisabled(p, at: 700))
        h.recordKill(plugin: p, at: 705)
        XCTAssertTrue(h.isDisabled(p, at: 705))
    }
}
