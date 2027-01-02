import XCTest
@testable import PluginModel

final class ManifestReaderTests: XCTestCase {

    lazy var reader = ManifestReader(qduoVersion: SemanticVersion("26.12.40")!, ownURLSchemes: ["qduo", "qduo-debug"])

    /// A complete, valid JS manifest; tests change one thing at a time.
    func base() -> [String: JSONValue] {
        [
            "id": "com.example.deepl",
            "name": ["en": "DeepL", "zh-Hans": "DeepL 翻译"],
            "version": "1.2.0",
            "description": "Translate with DeepL",
            "author": "Example",
            "runtime": "js",
            "main": "main.js",
            "conditions": "conditions.js",
            "apiVersion": 1,
            "minQDuoVersion": "26.12.40",
            "permissions": [
                "network": ["api.deepl.com"],
                "ai": false,
                "clipboard": "write",
                "openURL": ["https"],
                "context": ["app"],
            ],
            "preferences": [
                ["id": "apiKey", "type": "secret", "title": "API Key", "required": true],
                ["id": "formality", "type": "choice", "title": "Formality",
                 "values": [["value": "default", "title": "Default"], ["value": "more", "title": "Formal"]],
                 "default": "default"],
            ],
            "actions": [
                ["id": "translate", "title": "DeepL", "icon": "icon.png",
                 "when": ["length": ["min": 1]], "timeoutSeconds": 60],
            ],
            "services": ["translators": [["id": "deepl", "title": "DeepL", "languages": ["zh", "en", "zh-TW"]]]],
        ]
    }

    func read(_ doc: [String: JSONValue]) -> ManifestReader.Outcome { reader.read(.object(doc)) }

    func issues(_ doc: [String: JSONValue]) -> [ValidationIssue] { read(doc).issues }

    func codes(_ doc: [String: JSONValue]) -> [IssueCode] { issues(doc).map(\.code) }

    // MARK: When to recommend

    func testSuggest() throws {
        func outcome(_ suggest: JSONValue) -> ManifestReader.Outcome {
            var doc = base()
            doc["actions"] = [["id": "go", "title": "Go", "suggest": suggest]]
            return read(doc)
        }
        func errors(_ suggest: JSONValue) -> [ValidationIssue] { outcome(suggest).issues }
        let full: JSONValue = ["text": ["en": "An expression", "zh-Hans": "算式"], "rule": ["is": "math"]]
        XCTAssertEqual(errors(full), [])
        XCTAssertEqual(outcome(full).manifest?.actions[0].suggest, full)
        XCTAssertEqual(outcome(false).manifest?.actions[0].suggest, false)
        XCTAssertEqual(errors(nil), [])
        XCTAssertNil(outcome(nil).manifest?.actions[0].suggest)
        XCTAssertEqual(errors("always"), [ValidationIssue(.error, "actions[0].suggest", .wrongType, ["object or false", "string"])])
        XCTAssertEqual(errors(["text": "only words"]), [ValidationIssue(.error, "actions[0].suggest.rule", .missingField)])
        XCTAssertEqual(errors(["rule": ["is": "math"], "why": 1]), [ValidationIssue(.warning, "actions[0].suggest.why", .unknownField, ["why"])])
    }

    /// Kept as written: what it means is checked where `when` is.
    func testTakes() {
        func taken(_ value: JSONValue) -> ManifestReader.Outcome {
            var doc = base()
            doc["actions"] = [["id": "go", "title": "Go", "takes": value]]
            return read(doc)
        }
        XCTAssertEqual(taken("url").issues, [])
        XCTAssertEqual(taken("url").manifest?.actions[0].takes, "url")
        XCTAssertNil(taken(nil).manifest?.actions[0].takes)
    }

    // MARK: The valid manifest

    func testValidManifestReadsEveryField() throws {
        let outcome = read(base())
        XCTAssertEqual(outcome.issues, [])
        let m = try XCTUnwrap(outcome.manifest)
        XCTAssertEqual(m.id, PluginID(unchecked: "com.example.deepl"))
        XCTAssertEqual(m.name.resolved(preferredLanguages: ["zh-Hans"]), "DeepL 翻译")
        XCTAssertEqual(m.version, SemanticVersion("1.2.0"))
        XCTAssertEqual(m.author, "Example")
        XCTAssertEqual(m.runtime, .js(main: "main.js"))
        XCTAssertEqual(m.conditionsFile, "conditions.js")
        XCTAssertEqual(m.apiVersion, 1)
        XCTAssertEqual(m.minQDuoVersion, SemanticVersion("26.12.40"))
        XCTAssertEqual(m.permissions.network.patterns, [.exact(host: "api.deepl.com", port: nil)])
        XCTAssertEqual(m.permissions.clipboard, .write)
        XCTAssertEqual(m.permissions.openURLSchemes, ["https"])
        XCTAssertEqual(m.permissions.context, [.app])
        XCTAssertEqual(m.preferences.map(\.id), ["apiKey", "formality"])
        XCTAssertEqual(m.preferences[0].kind, .secret)
        XCTAssertTrue(m.preferences[0].required)
        XCTAssertEqual(m.preferences[1].choices.map(\.value), ["default", "more"])
        XCTAssertEqual(m.preferences[1].defaultValue, "default")
        XCTAssertEqual(m.actions.count, 1)
        XCTAssertEqual(m.actions[0].icon, .file("icon.png"))
        XCTAssertEqual(m.actions[0].when, ["length": ["min": 1]])
        XCTAssertEqual(m.actions[0].timeoutSeconds, 60)
        XCTAssertFalse(m.actions[0].longRunning)
        XCTAssertEqual(m.translators.map(\.id), ["deepl"])
        XCTAssertEqual(m.translators[0].languages, ["zh", "en", "zh-TW"])
        XCTAssertEqual(m.unknownKeys, [])
        XCTAssertEqual(Set(m.referencedFiles), ["main.js", "conditions.js", "icon.png"])
    }

    func testMinimalManifest() throws {
        let doc: [String: JSONValue] = ["id": "a.b", "name": "X", "version": "0.1.0", "runtime": "js",
                                        "main": "main.js", "apiVersion": 1,
                                        "actions": [["id": "go", "title": "Go"]]]
        let m = try XCTUnwrap(read(doc).manifest)
        XCTAssertEqual(m.permissions, .none)
        XCTAssertEqual(m.preferences, [])
        XCTAssertEqual(m.translators, [])
        XCTAssertNil(m.conditionsFile)
        XCTAssertNil(m.actions[0].icon)
        XCTAssertEqual(m.actions[0].effectiveTimeoutSeconds, 60)
        XCTAssertEqual(m.referencedFiles, ["main.js"])
    }

    func testProcessManifest() throws {
        var doc = base()
        doc["runtime"] = "process"
        doc["main"] = nil
        doc["command"] = ["./main.py", "--serve"]
        doc["requires"] = ["python3", "claude"]
        doc["actions"] = [["id": "ask", "title": "Ask", "longRunning": true, "icon": "symbol:terminal"],
                          ["id": "copy", "title": "Copy", "buttonOnly": true]]
        let m = try XCTUnwrap(read(doc).manifest)
        XCTAssertFalse(m.actions[0].buttonOnly)
        XCTAssertTrue(m.actions[1].buttonOnly)
        XCTAssertEqual(m.runtime, .process(command: ["./main.py", "--serve"], requires: ["python3", "claude"]))
        XCTAssertTrue(m.runtime.isProcess)
        XCTAssertTrue(m.actions[0].longRunning)
        XCTAssertEqual(m.actions[0].icon, .symbol("terminal"))
        XCTAssertEqual(m.actions[0].effectiveTimeoutSeconds, 30 * 60)
        XCTAssertEqual(Set(m.referencedFiles), ["main.py", "conditions.js"])   // normalized; command keeps "./main.py"
    }

    // MARK: Collect every problem

    func testReportsAllProblemsAtOnce() {
        var doc = base()
        doc["id"] = "Bad ID"
        doc["version"] = "1.2"
        doc["apiVersion"] = 9
        doc["main"] = "../main.js"
        let found = codes(doc)
        XCTAssertTrue(found.contains(.invalidPluginID))
        XCTAssertTrue(found.contains(.invalidVersion))
        XCTAssertTrue(found.contains(.unsupportedAPIVersion))
        XCTAssertTrue(found.contains(.pathOutsidePlugin))
        XCTAssertNil(read(doc).manifest)
    }

    func testDocumentMustBeAnObject() {
        XCTAssertEqual(reader.read(.array([])).issues, [ValidationIssue(.error, "", .wrongType, ["object", "array"])])
    }

    func testBytesThatAreNotJSON() {
        XCTAssertEqual(reader.read(Data("{".utf8)).issues.map(\.code), [.invalidJSON])
        XCTAssertEqual(reader.read(Data([0xFF, 0xFE, 0x7B, 0x00])).issues.map(\.code), [.notUTF8])
    }

    func testBytesThatAreJSON() throws {
        let data = JSONValue.object(base()).serialized()
        XCTAssertNotNil(reader.read(data).manifest)
    }

    // MARK: Required fields and types

    func testMissingRequiredFields() {
        for field in ["id", "name", "version", "runtime", "apiVersion"] {
            var doc = base()
            doc[field] = nil
            XCTAssertTrue(issues(doc).contains(ValidationIssue(.error, field, .missingField)), field)
        }
    }

    func testWrongTypes() {
        var doc = base()
        doc["apiVersion"] = "1"
        XCTAssertEqual(issues(doc), [ValidationIssue(.error, "apiVersion", .wrongType, ["integer", "string"])])
        doc = base()
        doc["apiVersion"] = 1.5
        XCTAssertEqual(issues(doc), [ValidationIssue(.error, "apiVersion", .wrongType, ["integer", "number"])])
        doc = base()
        doc["actions"] = "translate"
        XCTAssertEqual(issues(doc), [ValidationIssue(.error, "actions", .wrongType, ["array", "string"])])
    }

    func testUnknownTopLevelKeyIsAWarning() throws {
        var doc = base()
        doc["permisions"] = [:]
        let outcome = read(doc)
        XCTAssertEqual(outcome.issues, [ValidationIssue(.warning, "permisions", .unknownField, ["permisions"])])
        XCTAssertEqual(outcome.manifest?.unknownKeys, ["permisions"])
    }

    func testSchemaKeyIsKnown() {
        var doc = base()
        doc["$schema"] = "https://qduo.app/schema/plugin-1.json"
        XCTAssertEqual(issues(doc), [])
    }

    func testUnknownKeyInsideAnActionIsAWarning() {
        var doc = base()
        doc["actions"] = [["id": "go", "title": "Go", "tiemout": 5]]
        XCTAssertEqual(issues(doc), [ValidationIssue(.warning, "actions[0].tiemout", .unknownField, ["tiemout"])])
    }

    // MARK: Identity and versions

    func testInvalidID() {
        var doc = base()
        doc["id"] = "a..b"
        XCTAssertEqual(issues(doc), [ValidationIssue(.error, "id", .invalidPluginID, ["a..b", "emptySegment"])])
    }

    func testReservedIDIsReadable() {
        // Reserved prefixes are refused at install time, not by the reader.
        var doc = base()
        doc["id"] = "app.qduo.thing"
        XCTAssertEqual(issues(doc), [])
    }

    func testAPIVersion() {
        var doc = base()
        doc["apiVersion"] = 2
        XCTAssertEqual(issues(doc), [ValidationIssue(.error, "apiVersion", .unsupportedAPIVersion, ["2", "1"])])
        doc["apiVersion"] = 0
        XCTAssertEqual(issues(doc).map(\.code), [.unsupportedAPIVersion])
    }

    func testMinQDuoVersion() {
        var doc = base()
        doc["minQDuoVersion"] = "26.12.41"
        XCTAssertEqual(issues(doc), [ValidationIssue(.error, "minQDuoVersion", .requiresNewerQDuo, ["26.12.41", "26.12.40"])])
        doc["minQDuoVersion"] = "26.12"
        XCTAssertEqual(issues(doc).map(\.code), [.invalidVersion])
        doc["minQDuoVersion"] = "25.1.0"
        XCTAssertEqual(issues(doc), [])
    }

    // MARK: Runtime

    func testInvalidRuntime() {
        var doc = base()
        doc["runtime"] = "python"
        XCTAssertEqual(issues(doc), [ValidationIssue(.error, "runtime", .invalidRuntime, ["python"])])
    }

    func testJSNeedsMainAndNotCommand() {
        var doc = base()
        doc["main"] = nil
        XCTAssertTrue(issues(doc).contains(ValidationIssue(.error, "main", .missingField)))
        doc = base()
        doc["command"] = ["./x"]
        XCTAssertTrue(issues(doc).contains(ValidationIssue(.error, "command", .runtimeFieldMismatch, ["js"])))
        doc = base()
        doc["requires"] = ["python3"]
        XCTAssertTrue(issues(doc).contains(ValidationIssue(.error, "requires", .runtimeFieldMismatch, ["js"])))
    }

    func testProcessNeedsCommandAndNotMain() {
        var doc = base()
        doc["runtime"] = "process"
        XCTAssertTrue(issues(doc).contains(ValidationIssue(.error, "main", .runtimeFieldMismatch, ["process"])))
        XCTAssertTrue(issues(doc).contains(ValidationIssue(.error, "command", .missingField)))
        doc["main"] = nil
        doc["command"] = []
        XCTAssertTrue(issues(doc).contains(ValidationIssue(.error, "command", .emptyValue)))
        doc["command"] = [1]
        XCTAssertTrue(issues(doc).contains(ValidationIssue(.error, "command[0]", .wrongType, ["string", "number"])))
    }

    func testPathsMustStayInsideThePlugin() {
        for bad in ["../main.js", "/usr/bin/python3", "~/x.js", "a/../../b.js", "a\\b.js", "", "_signature"] {
            var doc = base()
            doc["main"] = .string(bad)
            XCTAssertTrue(codes(doc).contains(where: { $0 == .pathOutsidePlugin || $0 == .reservedFileName || $0 == .emptyValue }), bad)
        }
        var doc = base()
        doc["conditions"] = "../c.js"
        XCTAssertTrue(issues(doc).contains(ValidationIssue(.error, "conditions", .pathOutsidePlugin, ["../c.js"])))
        doc = base()
        doc["actions"] = [["id": "a", "title": "A", "icon": "../icon.png"]]
        XCTAssertTrue(issues(doc).contains(ValidationIssue(.error, "actions[0].icon", .pathOutsidePlugin, ["../icon.png"])))
    }

    func testRelativePathsInsideAreFine() throws {
        var doc = base()
        doc["main"] = "dist/main.js"
        doc["conditions"] = "./dist/./conditions.js"
        XCTAssertEqual(issues(doc), [])
        XCTAssertTrue(try XCTUnwrap(read(doc).manifest).referencedFiles.contains("dist/conditions.js"))
    }

    func testNormalizedPaths() {
        XCTAssertEqual(ManifestPath.normalized("./main.js"), "main.js")
        XCTAssertEqual(ManifestPath.normalized("a/./b/./c.js"), "a/b/c.js")
        XCTAssertEqual(ManifestPath.normalized("a//b.js"), "a/b.js")
        XCTAssertEqual(ManifestPath.normalized("main.js"), "main.js")
    }

    func testNothingProvided() {
        var doc = base()
        doc["actions"] = nil
        doc["services"] = nil
        XCTAssertEqual(issues(doc), [ValidationIssue(.error, "", .nothingProvided)])
        doc["actions"] = []
        doc["services"] = ["translators": []]
        XCTAssertEqual(issues(doc), [ValidationIssue(.error, "", .nothingProvided)])
    }

    func testTranslatorsAloneAreEnough() {
        var doc = base()
        doc["actions"] = nil
        XCTAssertEqual(issues(doc), [])
    }

    // MARK: Actions

    func testDuplicateActionIDs() {
        var doc = base()
        doc["actions"] = [["id": "a", "title": "A"], ["id": "a", "title": "B"]]
        XCTAssertEqual(issues(doc), [ValidationIssue(.error, "actions[1].id", .duplicateIdentifier, ["a"])])
    }

    func testInvalidActionID() {
        var doc = base()
        doc["actions"] = [["id": "1st", "title": "A"]]
        XCTAssertEqual(issues(doc), [ValidationIssue(.error, "actions[0].id", .invalidIdentifier, ["1st"])])
    }

    func testTimeoutRanges() {
        var doc = base()
        doc["actions"] = [["id": "a", "title": "A", "timeoutSeconds": 0]]
        XCTAssertEqual(issues(doc), [ValidationIssue(.error, "actions[0].timeoutSeconds", .timeoutOutOfRange, ["0", "1", "300"])])
        doc["actions"] = [["id": "a", "title": "A", "timeoutSeconds": 301]]
        XCTAssertEqual(issues(doc).map(\.code), [.timeoutOutOfRange])
        doc["actions"] = [["id": "a", "title": "A", "timeoutSeconds": 7200, "longRunning": true]]
        XCTAssertEqual(issues(doc), [])
        doc["actions"] = [["id": "a", "title": "A", "timeoutSeconds": 7201, "longRunning": true]]
        XCTAssertEqual(issues(doc), [ValidationIssue(.error, "actions[0].timeoutSeconds", .timeoutOutOfRange, ["7201", "1", "7200"])])
    }

    func testEffectiveTimeout() throws {
        var doc = base()
        doc["actions"] = [["id": "a", "title": "A", "timeoutSeconds": 90],
                          ["id": "b", "title": "B", "longRunning": true, "timeoutSeconds": 3600]]
        let m = try XCTUnwrap(read(doc).manifest)
        XCTAssertEqual(m.actions[0].effectiveTimeoutSeconds, 90)
        XCTAssertEqual(m.actions[1].effectiveTimeoutSeconds, 3600)
    }

    func testIconForms() {
        var doc = base()
        doc["actions"] = [["id": "a", "title": "A", "icon": "symbol:"]]
        XCTAssertEqual(issues(doc), [ValidationIssue(.error, "actions[0].icon", .emptyValue)])
        doc["actions"] = [["id": "a", "title": "A", "icon": "icon.svg"]]
        XCTAssertEqual(issues(doc), [ValidationIssue(.error, "actions[0].icon", .iconInvalid, ["icon.svg", "png-only"])])
    }

    func testWhenIsKeptRawForTheConditionsModule() throws {
        var doc = base()
        doc["actions"] = [["id": "a", "title": "A", "when": ["anything": "goes here"]]]
        // The manifest reader does not interpret `when`; Conditions.Condition.parse does.
        XCTAssertEqual(try XCTUnwrap(read(doc).manifest).actions[0].when, ["anything": "goes here"])
    }

    // MARK: Translators

    func testTranslatorLanguages() {
        var doc = base()
        doc["services"] = ["translators": [["id": "t", "title": "T", "languages": []]]]
        XCTAssertEqual(issues(doc), [ValidationIssue(.error, "services.translators[0].languages", .emptyValue)])
        doc["services"] = ["translators": [["id": "t", "title": "T", "languages": ["zh", "Chinese", "en_US"]]]]
        XCTAssertEqual(issues(doc), [
            ValidationIssue(.error, "services.translators[0].languages[1]", .invalidLanguageCode, ["Chinese"]),
            ValidationIssue(.error, "services.translators[0].languages[2]", .invalidLanguageCode, ["en_US"]),
        ])
    }

    func testDuplicateTranslatorIDs() {
        var doc = base()
        doc["services"] = ["translators": [["id": "t", "title": "T", "languages": ["en"]],
                                           ["id": "t", "title": "U", "languages": ["en"]]]]
        XCTAssertEqual(issues(doc), [ValidationIssue(.error, "services.translators[1].id", .duplicateIdentifier, ["t"])])
    }

    func testUnknownServiceIsAWarning() {
        var doc = base()
        doc["services"] = ["translators": [["id": "t", "title": "T", "languages": ["en"]]], "readers": []]
        XCTAssertEqual(issues(doc), [ValidationIssue(.warning, "services.readers", .unknownField, ["readers"])])
    }

    // MARK: Preferences

    func testPreferenceProblems() {
        var doc = base()
        doc["preferences"] = [
            ["id": "a", "type": "colour", "title": "A"],
            ["id": "b", "type": "choice", "title": "B"],
            ["id": "c", "type": "choice", "title": "C", "values": [["value": "x", "title": "X"]], "default": "y"],
            ["id": "d", "type": "secret", "title": "D", "default": "hunter2"],
            ["id": "e", "type": "number", "title": "E", "default": "five"],
            ["id": "e", "type": "boolean", "title": "E2"],
        ]
        XCTAssertEqual(issues(doc), [
            ValidationIssue(.error, "preferences[0].type", .invalidPreferenceType, ["colour"]),
            ValidationIssue(.error, "preferences[1].values", .choiceWithoutValues),
            ValidationIssue(.error, "preferences[2].default", .defaultNotInChoices, ["y"]),
            ValidationIssue(.error, "preferences[3].default", .secretWithDefault),
            ValidationIssue(.error, "preferences[4].default", .defaultWrongType, ["number", "string"]),
            ValidationIssue(.error, "preferences[5].id", .duplicateIdentifier, ["e"]),
        ])
    }

    // MARK: Permissions inside the manifest

    func testPermissionProblemsAreReportedWithPaths() {
        var doc = base()
        doc["permissions"] = [
            "network": ["https://api.x.com"],
            "ai": "yes",
            "clipboard": "read",
            "openURL": ["file", "qduo", "obsidian://"],
            "context": ["app", "keystrokes"],
        ]
        XCTAssertEqual(issues(doc), [
            ValidationIssue(.error, "permissions.network[0]", .invalidHostPattern, ["https://api.x.com", "api.x.com"]),
            ValidationIssue(.error, "permissions.ai", .wrongType, ["boolean", "string"]),
            ValidationIssue(.error, "permissions.clipboard", .invalidClipboardAccess, ["read"]),
            ValidationIssue(.error, "permissions.openURL[0]", .forbiddenURLScheme, ["file"]),
            ValidationIssue(.error, "permissions.openURL[1]", .forbiddenURLScheme, ["qduo"]),
            ValidationIssue(.error, "permissions.openURL[2]", .invalidURLScheme, ["obsidian://"]),
            ValidationIssue(.error, "permissions.context[1]", .invalidContextField, ["keystrokes"]),
        ])
    }

    func testUnknownPermissionIsAWarning() {
        var doc = base()
        doc["permissions"] = ["keystroke": true]
        XCTAssertEqual(issues(doc), [ValidationIssue(.warning, "permissions.keystroke", .unknownField, ["keystroke"])])
    }

    func testURLSchemesAreLowercased() throws {
        var doc = base()
        doc["permissions"] = ["openURL": ["HTTPS", "Obsidian"]]
        XCTAssertEqual(try XCTUnwrap(read(doc).manifest).permissions.openURLSchemes, ["https", "obsidian"])
    }

    // MARK: Paths

    func testManifestPathRules() {
        XCTAssertTrue(ManifestPath.isSafeRelative("main.js"))
        XCTAssertTrue(ManifestPath.isSafeRelative("./main.js"))
        XCTAssertTrue(ManifestPath.isSafeRelative("dist/a/b.js"))
        XCTAssertTrue(ManifestPath.isSafeRelative("dist/_private.js"))   // only the first component is reserved
        for bad in ["", "/a", "../a", "a/../../b", "a/..", "~/a", "a\\b", "_signature", "./_x", "..", "."] {
            XCTAssertFalse(ManifestPath.isSafeRelative(bad), bad)
        }
    }
}
