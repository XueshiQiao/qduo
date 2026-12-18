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
