import XCTest

/// The `plugin` kind and `when` in the config (docs/plugin-system.html, section 9).
final class PluginActionConfigTests: XCTestCase {

    func testPluginActionRoundTrips() throws {
        let json = """
        [{ "id": "p1", "title": "DeepL", "iconSymbol": "character.bubble", "kind": "plugin",
           "plugin": "com.example.deepl", "action": "translate", "output": "replace",
           "when": { "all": [ { "length": { "min": 1 } }, { "js": "isIssue" } ] } }]
        """
        let actions = try JSONDecoder().decode([PopBarActionConfig].self, from: Data(json.utf8))
        let a = try XCTUnwrap(actions.first)
        XCTAssertEqual(a.kind, .plugin)
        XCTAssertEqual(a.plugin, "com.example.deepl")
        XCTAssertEqual(a.pluginAction, "translate")
        XCTAssertEqual(a.outputMode, .replace)
        XCTAssertTrue(a.hasOutput)
        XCTAssertFalse(a.isUnsupported)
        XCTAssertNotNil(a.when)
        let back = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(actions))
        let o = try XCTUnwrap(back.arrayValue?.first?.objectValue)
        XCTAssertEqual(o["action"]?.stringValue, "translate")
        XCTAssertEqual(o["plugin"]?.stringValue, "com.example.deepl")
        XCTAssertEqual(o["when"], a.when)
    }

    func testWhenOnAnOrdinaryAction() throws {
        let json = #"[{ "id": "c", "title": "Copy", "iconSymbol": "doc.on.doc", "kind": "copy", "when": { "lang": "en" } }]"#
        let a = try XCTUnwrap(try JSONDecoder().decode([PopBarActionConfig].self, from: Data(json.utf8)).first)
        XCTAssertEqual(a.when, .object(["lang": .string("en")]))
        XCTAssertNil(a.plugin)
    }

    func testTheValidatorChecksPluginActionsAndWhenTrees() {
        func errors(_ action: String) -> [String] {
            let doc = #"{ "version": 1, "actions": [ \#(action) ] }"#
            return ConfigValidator.validate(data: Data(doc.utf8)).errors.map(\.path)
        }
        XCTAssertEqual(errors(#"{ "id": "a", "title": "T", "kind": "plugin", "plugin": "com.example.p", "action": "go" }"#), [])
        XCTAssertEqual(errors(#"{ "id": "a", "title": "T", "kind": "plugin" }"#), ["actions[0].plugin"])
        XCTAssertEqual(errors(#"{ "id": "a", "title": "T", "kind": "plugin", "plugin": "Bad ID", "action": "go" }"#), ["actions[0].plugin"])
        XCTAssertEqual(errors(#"{ "id": "a", "title": "T", "kind": "plugin", "plugin": "a.b" }"#), ["actions[0].action"])
        // Code conditions are for plugin actions only.
        XCTAssertEqual(errors(#"{ "id": "a", "title": "T", "kind": "copy", "when": { "js": "x" } }"#), ["actions[0].when.js"])
        XCTAssertEqual(errors(#"{ "id": "a", "title": "T", "kind": "copy", "when": { "length": { "min": 5, "max": 1 } } }"#),
                       ["actions[0].when.length"])
        XCTAssertEqual(errors(#"{ "id": "a", "title": "T", "kind": "plugin", "plugin": "a.b", "action": "go", "when": { "js": "x" } }"#), [])
    }

    func testPluginJSONConversionIsLossless() {
        let value: JSONValue = .object(["a": .array([.null, .bool(true), .number(1.5), .string("x")])])
        XCTAssertEqual(JSONValue(value.plugin), value)
    }
}

/// `cli plugin …` reaches the plugin command line with its own words intact.
final class AgentCLIPluginRoutingTests: XCTestCase {

    func testPluginIsFoundAfterGlobalOptionsOnly() {
        XCTAssertEqual(AgentCLI.pluginCommandIndex(["plugin", "list"]), 0)
        XCTAssertEqual(AgentCLI.pluginCommandIndex(["--json", "plugin", "list"]), 1)
        XCTAssertEqual(AgentCLI.pluginCommandIndex(["--config", "/c.json", "--json", "plugin"]), 3)
        XCTAssertNil(AgentCLI.pluginCommandIndex(["validate", "plugin"]))
        XCTAssertNil(AgentCLI.pluginCommandIndex(["--config"]))
        XCTAssertNil(AgentCLI.pluginCommandIndex([]))
    }

    func testThePluginCommandLineGetsEveryOtherWordAndItsExitCode() {
        var env = AgentCLIEnvironment()
        var received: [String] = []
        env.plugin = { arguments, _, out, _ in
            received = arguments
            out("hello\n")
            return 4
        }
        var output = ""
        let code = AgentCLI.execute(["--config", "/c.json", "plugin", "run", "./p", "go", "--json"], env: env,
                                    out: { output += $0 }, err: { _ in })
        XCTAssertEqual(code, 4)
        XCTAssertEqual(received, ["--config", "/c.json", "run", "./p", "go", "--json"])
        XCTAssertEqual(output, "hello\n")
    }

    func testWithoutThePluginCommandLineItSaysSo() {
        var errors = ""
        let code = AgentCLI.execute(["plugin", "list"], env: AgentCLIEnvironment(), out: { _ in }, err: { errors += $0 })
        XCTAssertEqual(code, 1)
        XCTAssertTrue(errors.contains("cli plugin"))
    }

    func testTheUsageListsIt() {
        XCTAssertTrue(AgentCLI.usage.contains("  plugin <command>"))
    }
}

import Conditions
import PluginModel

/// Which actions the popup shows (docs/plugin-system.html, section 9).
final class WhenFilterTests: XCTestCase {

    private func action(_ id: String, kind: String = "copy", when: String? = nil, extra: String = "",
                        children: String? = nil) -> String {
        var json = #"{ "id": "\#(id)", "title": "\#(id)", "iconSymbol": "star", "kind": "\#(kind)" \#(extra)"#
        if let when { json += #", "when": \#(when)"# }
        if let children { json += #", "children": [\#(children)]"# }
        return json + "}"
    }

    private func decode(_ items: [String]) throws -> [PopBarActionConfig] {
        try JSONDecoder().decode([PopBarActionConfig].self, from: Data("[\(items.joined(separator: ","))]".utf8))
    }

    private final class NoJS: JSConditionRunner {
        var asked: [[String]] = []
        let answer: Tri
        init(_ answer: Tri) { self.answer = answer }
        func evaluate(functions: [String], selection: ConditionSelection, deadline: TimeInterval) -> [String: Tri] {
            asked.append(functions)
            return Dictionary(uniqueKeysWithValues: functions.map { ($0, answer) })
        }
    }

    private func shown(_ actions: [PopBarActionConfig], text: String, manifests: WhenFilter.Manifests = [:],
                       js: JSConditionRunner? = nil, deadline: TimeInterval = .infinity) -> [String] {
        let facts = AppSelectionFacts(text: text, appBundleID: "com.apple.Safari", linkHint: false)
        let evaluator = ConditionEvaluator(now: { ProcessInfo.processInfo.systemUptime },
                                           regex: TimedRegexMatcher(now: { ProcessInfo.processInfo.systemUptime },
                                                                    onFirstTimeout: { _ in }))
        func ids(_ list: [PopBarActionConfig]) -> [String] {
            list.flatMap { [$0.id] + ids($0.children).map { "\($0)" } }
        }
        return ids(WhenFilter.filter(actions, manifests: manifests, facts: facts, evaluator: evaluator,
                                     runner: { _ in js }, deadline: deadline))
    }

    func testWithoutConditionsNothingIsEvaluated() throws {
        let list = try decode([action("a"), action("g", kind: "group", children: action("b"))])
        XCTAssertFalse(WhenFilter.needsEvaluation(list, manifests: [:]))
        XCTAssertTrue(WhenFilter.needsEvaluation(try decode([action("g", kind: "group", children: action("b", when: #"{"lang":"en"}"#))]),
                                                 manifests: [:]))
    }

    func testNoHidesYesAndUnknownShow() throws {
        let list = try decode([
            action("long", when: #"{"length":{"min":20}}"#),
            action("short", when: #"{"length":{"max":20}}"#),
            action("safari", when: #"{"app":"com.apple.Safari"}"#),
            action("url", when: #"{"is":"url"}"#),
            action("broken", when: #"{"nonsense":1}"#),
        ])
        XCTAssertEqual(shown(list, text: "hello"), ["short", "safari", "broken"])
        XCTAssertEqual(shown(list, text: "https://example.com/a/rather/long/path"), ["long", "safari", "url", "broken"])
        // Past the deadline every leaf is unknown: everything shows.
        XCTAssertEqual(shown(list, text: "hello", deadline: 0), ["long", "short", "safari", "url", "broken"])
    }

    func testGroupsLoseHiddenChildrenAndEmptyGroupsGo() throws {
        let list = try decode([
            action("g", kind: "group", children: action("x", when: #"{"length":{"min":99}}"#)),
            action("h", kind: "copy", children: action("y", when: #"{"length":{"min":99}}"#)),
            action("k", kind: "group", when: #"{"length":{"min":99}}"#, children: action("z")),
        ])
        // The empty group goes; a group that runs something itself stays.
        XCTAssertEqual(shown(list, text: "hi"), ["h"])
    }

    func testPluginActionsUseTheManifestUnlessTheyHaveTheirOwn() throws {
        let manifestJSON = #"""
        { "id": "com.example.p", "name": "P", "version": "1.0.0", "apiVersion": 1, "runtime": "js", "main": "main.js",
          "conditions": "conditions.js",
          "actions": [ { "id": "go", "title": "Go", "when": { "js": "isIssue" } } ] }
        """#
        let manifest = try XCTUnwrap(ManifestReader(qduoVersion: SemanticVersion("99.0.0")!, ownURLSchemes: [])
            .read(Data(manifestJSON.utf8)).manifest)
        let manifests = ["com.example.p": manifest]
        let plain = action("p1", kind: "plugin", extra: #", "plugin": "com.example.p", "action": "go""#)
        let own = action("p2", kind: "plugin", when: #"{"length":{"max":1}}"#, extra: #", "plugin": "com.example.p", "action": "go""#)
        let list = try decode([plain, own])
        XCTAssertTrue(WhenFilter.needsEvaluation(try decode([plain]), manifests: manifests))
        XCTAssertFalse(WhenFilter.needsEvaluation(try decode([plain]), manifests: [:]))

        let no = NoJS(.no)
        XCTAssertEqual(shown(list, text: "hello", manifests: manifests, js: no), [])
        XCTAssertEqual(no.asked, [["isIssue"]])
        XCTAssertEqual(shown(list, text: "hello", manifests: manifests, js: NoJS(.yes)), ["p1"])
        XCTAssertEqual(shown(list, text: "h", manifests: manifests, js: NoJS(.unknown(.timedOut))), ["p1", "p2"])
        // No condition host: unknown, shown.
        XCTAssertEqual(shown(list, text: "h", manifests: manifests, js: nil), ["p1", "p2"])
    }

    func testJSIsNeverRunForOrdinaryActions() throws {
        let js = NoJS(.no)
        XCTAssertEqual(shown(try decode([action("a", when: #"{"js":"x"}"#)]), text: "hi", js: js), ["a"])
        XCTAssertEqual(js.asked, [])
    }

    func testFacts() {
        let facts = AppSelectionFacts(text: "Hello there\nsecond line, see https://example.com", appBundleID: nil, linkHint: false)
        XCTAssertEqual(facts.lineCount, 2)
        XCTAssertTrue(facts.hasLink)
        XCTAssertEqual(facts.scripts(deadline: .infinity), [.latin])
        XCTAssertEqual(facts.matches(.url, whole: false, deadline: .infinity), true)
        XCTAssertEqual(facts.matches(.url, whole: true, deadline: .infinity), false)
        XCTAssertTrue(AppSelectionFacts.language("zh-Hans", is: "zh"))
        XCTAssertTrue(AppSelectionFacts.language("en-GB", is: "en"))
        XCTAssertFalse(AppSelectionFacts.language("zh-Hans", is: "zh-Hant"))
        XCTAssertFalse(AppSelectionFacts.language("english", is: "en"))
        let chinese = AppSelectionFacts(text: "这是一段中文文字，用来测试语言识别。", appBundleID: nil, linkHint: false)
        XCTAssertEqual(chinese.isLanguage("zh", deadline: .infinity), true)
        XCTAssertEqual(chinese.scripts(deadline: .infinity), [.han])
        XCTAssertEqual(AppSelectionFacts(text: "/usr/bin", appBundleID: nil, linkHint: false).matches(.path, whole: true, deadline: 1), true)
        XCTAssertEqual(AppSelectionFacts(text: "1,234.5", appBundleID: nil, linkHint: false).matches(.number, whole: true, deadline: 1), true)
        XCTAssertTrue(AppSelectionFacts(text: "x", appBundleID: nil, linkHint: true).hasLink)
    }
}

final class PluginTranslatorRulesTests: XCTestCase {
    func testEngineNames() {
        XCTAssertEqual(PluginTranslatorRules.parse(engine: "plugin:com.example.deepl/deepl")?.plugin, "com.example.deepl")
        XCTAssertEqual(PluginTranslatorRules.parse(engine: "plugin:com.example.deepl/deepl")?.translator, "deepl")
        for bad in [nil, "bilibili", "plugin:", "plugin:/x", "plugin:a.b/", "plugin:a.b", "plugin:a.b/c/d"] {
            XCTAssertNil(PluginTranslatorRules.parse(engine: bad), bad ?? "nil")
        }
        XCTAssertEqual(PluginTranslatorRules.engine(plugin: "a.b", translator: "t"), "plugin:a.b/t")
    }

    func testLanguagesMatchExactlyFirstThenByBase() {
        let list = ["en", "zh", "zh-TW", "pt-BR"]
        XCTAssertEqual(PluginTranslatorRules.match("zh-TW", in: list), "zh-TW")
        XCTAssertEqual(PluginTranslatorRules.match("zh-tw", in: list), "zh-TW")
        XCTAssertEqual(PluginTranslatorRules.match("zh-Hans", in: list), "zh")
        XCTAssertEqual(PluginTranslatorRules.match("en-GB", in: list), "en")
        XCTAssertEqual(PluginTranslatorRules.match("pt", in: list), "pt-BR")
        XCTAssertNil(PluginTranslatorRules.match("ja", in: list))
        XCTAssertNil(PluginTranslatorRules.match("en", in: []))
    }

    func testTheSchemaTakesPluginEngines() {
        func errors(_ engine: String) -> [String] {
            let doc = #"{ "version": 1, "actions": [ { "id": "a", "title": "T", "kind": "systemTranslate", "targetLanguage": "zh", "engine": "\#(engine)" } ] }"#
            let report = ConfigValidator.validate(data: Data(doc.utf8))
            return (report.errors + report.warnings).map(\.path)
        }
        XCTAssertEqual(errors("plugin:com.example.deepl/deepl"), [])
        XCTAssertEqual(errors("bilibili"), [])
        XCTAssertFalse(errors("google").isEmpty)
    }
}

final class PluginConfigChangeTests: XCTestCase {
    func testChangesToAPluginsSettingsAreMarked() throws {
        func summary(_ old: String, _ new: String) throws -> ConfigChangeSummary {
            try ConfigChangeSummary.between(JSONDecoder().decode(JSONValue.self, from: Data(old.utf8)),
                                            JSONDecoder().decode(JSONValue.self, from: Data(new.utf8)))
        }
        let changed = try summary(#"{ "plugins": { "com.example.p": { "preferences": { "formality": "default" } } } }"#,
                                  #"{ "plugins": { "com.example.p": { "preferences": { "formality": "more" } } } }"#)
        XCTAssertEqual(changed.lines.count, 1)
        XCTAssertTrue(changed.hasSensitive)
        let switchedOff = try summary(#"{ "plugins": {} }"#, #"{ "plugins": { "com.example.p": { "enabled": false } } }"#)
        XCTAssertTrue(switchedOff.hasSensitive)
        let other = try summary(#"{ "popup": { "enabled": true } }"#, #"{ "popup": { "enabled": false } }"#)
        XCTAssertFalse(other.hasSensitive)
    }
}

/// An action's `when` in words (the tests' `L` returns the key itself).
final class WhenWordingTests: XCTestCase {
    private func words(_ json: String) throws -> String? {
        WhenWording.sentence(try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)))
    }

    func testNoConditionMeansAlways() {
        XCTAssertNil(WhenWording.sentence(nil))
    }

    func testTheWebSummaryCondition() throws {
        let text = try XCTUnwrap(words(#"{ "any": [ { "js": "isWebAddress" }, { "app": ["com.apple.Safari", "com.google.Chrome"] } ] }"#))
        XCTAssertEqual(text, "when.sentence".replacingOccurrences(of: "%@", with: ""))   // L returns the key: no %@ in it
        XCTAssertEqual(WhenWording.describe(try JSONDecoder().decode(JSONValue.self, from: Data(
            #"{ "any": [ { "js": "isWebAddress" }, { "app": ["com.apple.Safari", "com.google.Chrome"] } ] }"#.utf8))),
            "when.js" + "when.anyOf" + "when.app")
    }

    func testEveryLeafHasWords() throws {
        func d(_ json: String) throws -> String { WhenWording.describe(try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))) }
        XCTAssertEqual(try d(#"{ "length": { "min": 1, "max": 20000 } }"#), "when.chars.between")
        XCTAssertEqual(try d(#"{ "length": { "min": 3 } }"#), "when.chars.min")
        XCTAssertEqual(try d(#"{ "lines": { "max": 1 } }"#), "when.lines.max")
        XCTAssertEqual(try d(#"{ "length": {} }"#), "when.unknown")
        XCTAssertEqual(try d(#"{ "is": "url" }"#), "when.is")
        XCTAssertEqual(try d(#"{ "has": ["email", "phone"] }"#), "when.has")
        XCTAssertEqual(try d(#"{ "lang": ["en", "ja"] }"#), "when.lang")
        XCTAssertEqual(try d(#"{ "script": { "of": ["han"], "only": true } }"#), "when.script.only")
        XCTAssertEqual(try d(#"{ "script": "latin" }"#), "when.script.has")
        XCTAssertEqual(try d(#"{ "regex": { "pattern": "^a$" } }"#), "when.regex")
        XCTAssertEqual(try d(#"{ "link": false }"#), "when.link.no")
        XCTAssertEqual(try d(#"{ "link": true }"#), "when.link.yes")
        XCTAssertEqual(try d(#"{ "not": { "is": "url" } }"#), "when.not")
        XCTAssertEqual(try d(#"{ "is": "url", "lines": { "max": 1 } }"#), "when.is" + "when.and" + "when.lines.max")
        XCTAssertEqual(try d(#"[ { "is": "url" }, { "link": true } ]"#), "when.is" + "when.and" + "when.link.yes")
        XCTAssertEqual(try d(#"{ "frobnicate": 1 }"#), "when.unknown")
        XCTAssertEqual(try d(#""text""#), "when.unknown")
        XCTAssertEqual(try d(#"{}"#), "when.always")
    }

    func testAppNamesNeedNoLookup() {
        XCTAssertEqual(WhenWording.appName("company.thebrowser.Browser"), "Arc")
        XCTAssertEqual(WhenWording.appName("com.apple.TextEdit"), "TextEdit")
    }
}

final class ButtonOnlyActionTests: XCTestCase {
    func testButtonOnlyActionsNeverReachTheRing() throws {
        let manifestJSON = #"""
        { "id": "com.example.p", "name": "P", "version": "1.0.0", "apiVersion": 1, "runtime": "js", "main": "main.js",
          "actions": [ { "id": "go", "title": "Go" }, { "id": "copy", "title": "Copy", "buttonOnly": true } ] }
        """#
        let manifest = try XCTUnwrap(ManifestReader(qduoVersion: SemanticVersion("99.0.0")!, ownURLSchemes: [])
            .read(Data(manifestJSON.utf8)).manifest)
        let json = """
        [ { "id": "a", "title": "Go", "iconSymbol": "x", "kind": "plugin", "plugin": "com.example.p", "action": "go" },
          { "id": "b", "title": "Copy", "iconSymbol": "x", "kind": "plugin", "plugin": "com.example.p", "action": "copy" },
          { "id": "g", "title": "G", "iconSymbol": "x", "kind": "group", "children": [
              { "id": "c", "title": "Copy", "iconSymbol": "x", "kind": "plugin", "plugin": "com.example.p", "action": "copy" } ] },
          { "id": "d", "title": "Copy", "iconSymbol": "x", "kind": "copy" } ]
        """
        let actions = try JSONDecoder().decode([PopBarActionConfig].self, from: Data(json.utf8))
        let kept = PluginRing.shown(actions, manifests: ["com.example.p": manifest], switchedOff: [])
        XCTAssertEqual(kept.map(\.id), ["a", "d"])   // the group lost its only child, so it goes too
        // Without the manifest (plugin not loaded) nothing is dropped here.
        XCTAssertEqual(PluginRing.shown(actions, manifests: [:], switchedOff: []).map(\.id), ["a", "b", "g", "d"])
        // A switched-off plugin: none of its actions show; the rest stay.
        XCTAssertEqual(PluginRing.shown(actions, manifests: ["com.example.p": manifest], switchedOff: ["com.example.p"]).map(\.id),
                       ["d"])
    }
}

/// What QDuo hands a plugin about the selection (PluginContextFacts).
final class PluginContextFactsTests: XCTestCase {
    func testAddressesAreCompleteAndWebOnly() {
        XCTAssertEqual(PluginContextFacts.webAddresses(in: "example.com", linked: []), ["https://example.com"])
        XCTAssertEqual(PluginContextFacts.webAddresses(in: "https://example.com/a?b=1", linked: []), ["https://example.com/a?b=1"])
        XCTAssertEqual(PluginContextFacts.webAddresses(in: "（example.com）", linked: []), ["https://example.com"])
        XCTAssertEqual(PluginContextFacts.webAddresses(in: "see example.org and https://example.net/x for more", linked: []),
                       ["https://example.org", "https://example.net/x"])
        XCTAssertEqual(PluginContextFacts.webAddresses(in: "http://example.com/plain", linked: []), ["http://example.com/plain"])
        XCTAssertEqual(PluginContextFacts.webAddresses(in: "hello world", linked: []), [])
        XCTAssertEqual(PluginContextFacts.webAddresses(in: "mail me@example.com or call", linked: []), [])
        XCTAssertEqual(PluginContextFacts.webAddresses(in: "ftp://example.com/file", linked: []), [])
        XCTAssertEqual(PluginContextFacts.webAddresses(in: "https://user@example.com", linked: []), [])
        // The selection's own links come last, without repeating one already found.
        XCTAssertEqual(PluginContextFacts.webAddresses(in: "Read the docs",
                                                       linked: [URL(string: "https://example.com/docs")!,
                                                                URL(string: "file:///etc/passwd")!]),
                       ["https://example.com/docs"])
        XCTAssertEqual(PluginContextFacts.webAddresses(in: "https://example.com/docs",
                                                       linked: [URL(string: "https://example.com/docs")!]),
                       ["https://example.com/docs"])
        let many = (0..<80).map { "https://example.com/\($0)" }.joined(separator: " ")
        XCTAssertEqual(PluginContextFacts.webAddresses(in: many, linked: []).count, 50)
    }

    /// A tree: text → group → web area (with the page) → window.
    private final class Node {
        let role: String; let url: URL?; let title: String?; var parent: Node?
        init(_ role: String, url: String? = nil, title: String? = nil, parent: Node? = nil) {
            self.role = role; self.url = url.flatMap(URL.init(string:)); self.title = title; self.parent = parent
        }
    }

    private func page(_ start: Node, depth: Int = 40) -> (url: String, title: String?)? {
        PluginContextFacts.browserPage(from: start, parent: { $0.parent }, role: { $0.role }, url: { $0.url },
                                       title: { $0.title }, maxDepth: depth)
    }

    func testThePageIsTheWebAreaAboveTheSelection() {
        let window = Node("AXWindow")
        let area = Node("AXWebArea", url: "https://example.com/article", title: "An article", parent: window)
        let group = Node("AXGroup", parent: area)
        let text = Node("AXStaticText", parent: group)
        XCTAssertEqual(page(text)?.url, "https://example.com/article")
        XCTAssertEqual(page(text)?.title, "An article")
        XCTAssertNil(page(text, depth: 1), "too far up")
        XCTAssertNil(page(window), "not inside a page")
        let local = Node("AXWebArea", url: "file:///Users/someone/page.html", parent: window)
        XCTAssertNil(page(Node("AXStaticText", parent: local)), "only web pages")
        let untitled = Node("AXWebArea", url: "https://example.com", title: "", parent: window)
        XCTAssertNil(page(Node("AXStaticText", parent: untitled))?.title)
        XCTAssertNil(page(Node("AXStaticText", parent: Node("AXWebArea", parent: window))), "no address")
    }
}


/// The switch decides what is on the ring (PluginRing.toAdd).
final class PluginRingTests: XCTestCase {
    private func manifest() throws -> PluginManifest {
        let json = #"""
        { "id": "com.example.p", "name": "P", "version": "1.0.0", "apiVersion": 1, "runtime": "js", "main": "main.js",
          "actions": [ { "id": "go", "title": "Go" }, { "id": "two", "title": "Two" }, { "id": "copy", "title": "Copy", "buttonOnly": true } ] }
        """#
        return try XCTUnwrap(ManifestReader(qduoVersion: SemanticVersion("99.0.0")!, ownURLSchemes: []).read(Data(json.utf8)).manifest)
    }

    private func ring(_ json: String) throws -> [PopBarActionConfig] {
        try JSONDecoder().decode([PopBarActionConfig].self, from: Data(json.utf8))
    }

    func testFirstTimeEveryRingActionIsAdded() throws {
        let (add, placed) = PluginRing.toAdd(plugin: "com.example.p", actions: try manifest().actions, ring: [], placed: [])
        XCTAssertEqual(add.map(\.id), ["go", "two"], "not the button-only one")
        XCTAssertEqual(placed, ["go", "two"])
    }

    func testAnActionAlreadyOnTheRingAnywhereStaysWhereItIs() throws {
        let list = try ring(#"[ { "id": "g", "title": "G", "iconSymbol": "x", "kind": "group", "children": [ { "id": "a", "title": "Go", "iconSymbol": "x", "kind": "plugin", "plugin": "com.example.p", "action": "go" } ] } ]"#)
        let (add, placed) = PluginRing.toAdd(plugin: "com.example.p", actions: try manifest().actions, ring: list, placed: [])
        XCTAssertEqual(add.map(\.id), ["two"])
        XCTAssertEqual(placed, ["go", "two"])
    }

    func testAnActionTheUserDeletedIsNotAddedBack() throws {
        let (add, placed) = PluginRing.toAdd(plugin: "com.example.p", actions: try manifest().actions, ring: [], placed: ["go"])
        XCTAssertEqual(add.map(\.id), ["two"])
        XCTAssertEqual(placed, ["go", "two"])
        let (again, _) = PluginRing.toAdd(plugin: "com.example.p", actions: try manifest().actions, ring: [], placed: ["go", "two"])
        XCTAssertEqual(again.map(\.id), [], "nothing on the ring, both placed before: nothing added")
    }

    func testActionsAreFoundInGroups() throws {
        let list = try ring(#"[ { "id": "g", "title": "G", "iconSymbol": "x", "kind": "group", "children": [ { "id": "a", "title": "Go", "iconSymbol": "x", "kind": "plugin", "plugin": "com.example.p", "action": "go" } ] }, { "id": "b", "title": "Go", "iconSymbol": "x", "kind": "plugin", "plugin": "com.example.other", "action": "go" } ]"#)
        XCTAssertEqual(PluginRing.actions(running: "go", of: "com.example.p", in: list).map(\.id), ["a"])
    }
}
