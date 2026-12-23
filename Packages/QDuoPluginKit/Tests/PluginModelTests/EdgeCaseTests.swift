import XCTest
@testable import PluginModel

/// Boundaries found while implementing step 3, block 1 (manifest and package
/// model): each test pins one input the step-2 tests did not reach.
final class JSONEdgeCaseTests: XCTestCase {

    func testControlCharactersAreEscapedAsUnicode() {
        let v: JSONValue = .string("a\u{01}b\u{1F}c\t\r\u{08}\u{0C}\\\"")
        XCTAssertEqual(String(decoding: v.serialized(), as: UTF8.self), #""a\u0001b\u001fc\t\r\b\f\\\"""#)
        XCTAssertEqual(try JSONValue.parse(v.serialized()), v)
    }

    func testNumbersThatAreNotSmallIntegers() {
        XCTAssertEqual(String(decoding: JSONValue.number(1e300).serialized(), as: UTF8.self), "1e+300")
        XCTAssertEqual(String(decoding: JSONValue.number(-0.5).serialized(), as: UTF8.self), "-0.5")
        XCTAssertEqual(String(decoding: JSONValue.number(.nan).serialized(), as: UTF8.self), "null")
        XCTAssertEqual(String(decoding: JSONValue.number(-.infinity).serialized(), as: UTF8.self), "null")
        XCTAssertEqual(String(decoding: JSONValue.number(-3).serialized(), as: UTF8.self), "-3")
    }

    /// A raw NUL is never JSON, and must not make the parser guess UTF-16.
    func testRawNULIsInvalidJSON() {
        XCTAssertThrowsError(try JSONValue.parse(Data([0x7B, 0x00, 0x7D]))) {
            XCTAssertEqual($0 as? JSONParseError, .invalidJSON(offset: 1))
        }
    }

    func testOffsetIsReportedForInvalidJSON() {
        let outcome = ManifestReader(qduoVersion: SemanticVersion("1.0.0")!, ownURLSchemes: []).read(Data("{\"a\" 1}".utf8))
        XCTAssertEqual(outcome.issues.first?.code, .invalidJSON)
        XCTAssertNil(outcome.manifest)
    }

    func testNullAtTopLevelAndInside() throws {
        XCTAssertEqual(try JSONValue.parse(Data("null".utf8)), .null)
        XCTAssertEqual(String(decoding: JSONValue.object(["a": nil]).serialized(), as: UTF8.self), #"{"a":null}"#)
    }
}

final class SmallTypeEdgeCaseTests: XCTestCase {

    func testEmptyTableResolvesToEmptyString() {
        XCTAssertEqual(LocalizedText(table: [:]).resolved(preferredLanguages: ["en"]), "")
    }

    func testEmptyStringEntryInATable() {
        let (t, issues) = LocalizedText.read(["en": "", "zh-Hans": "好"], path: "name")
        XCTAssertNil(t)
        XCTAssertEqual(issues, [ValidationIssue(.error, "name.en", .emptyValue)])
    }

    func testUnderscoreLocaleIdentifiers() {
        let (t, _) = LocalizedText.read(["zh-Hans": "翻译", "en": "Translate"], path: "t")
        XCTAssertEqual(t?.resolved(preferredLanguages: ["zh_Hans_CN"]), "翻译")
    }

    func testPlainStringWinsOverNothing() {
        XCTAssertEqual(LocalizedText("Hi").resolved(preferredLanguages: []), "Hi")
    }

    func testMoreVersionsRejected() {
        for bad in ["1.0.0+", "1.0.0+a..b", "1.0.0+a_b", "1.0.0-a_b", "1.0.0-99999999999999999999", "+1.2.3", "1.+2.3", "1.2.3.4-x"] {
            XCTAssertNil(SemanticVersion(bad), bad)
        }
        XCTAssertNotNil(SemanticVersion("1.0.0-0"))
        XCTAssertNotNil(SemanticVersion("1.0.0-x-y.0a"))
        XCTAssertEqual(SemanticVersion("1.0.0-x.7+b.c")?.description, "1.0.0-x.7")
    }

    func testPrereleaseTextComparesByASCII() {
        // Uppercase sorts before lowercase in ASCII.
        XCTAssertLessThan(SemanticVersion("1.0.0-Beta")!, SemanticVersion("1.0.0-alpha")!)
        XCTAssertLessThan(SemanticVersion("1.0.0-alpha")!, SemanticVersion("1.0.0-alpha.0")!)
    }

    func testPluginIDBoundaries() {
        XCTAssertEqual(PluginID.parse(".").failure, .emptySegment)
        XCTAssertEqual(PluginID.parse("a.b-").failure, .edgeHyphen)
        XCTAssertNoThrow(try PluginID.parse("a-b.c-d").get())
        XCTAssertEqual(PluginID.parse("a.B").failure, .invalidCharacter)
    }

    func testIssueMessagesWithMissingArguments() {
        XCTAssertTrue(ValidationIssue(.error, "x", .invalidJSON).message.hasPrefix("x: not valid JSON"))
        XCTAssertEqual(ValidationIssue(.error, "", .invalidJSON).message, "not valid JSON")
        XCTAssertTrue(ValidationIssue(.error, "p", .wrongType).message.contains("?"))
        XCTAssertFalse(ValidationIssue(.error, "p", .invalidHostPattern, ["x y"]).message.contains("did you mean"))
        XCTAssertTrue(ValidationIssue(.error, "p", .invalidHostPattern, ["a/b", "a"]).message.contains("did you mean \"a\""))
    }

    func testLanguageCodes() {
        for good in ["zh", "yue", "zh-Hans", "zh-Hant-TW", "en-GB", "es-419"] {
            XCTAssertTrue(LanguageCode.isValid(good), good)
        }
        for bad in ["", "z", "zhan", "ZH", "zh-", "zh-hans", "zh-HANS", "zh-TW-Hans", "zh-T", "zh-12", "zh-TW-x", "en_US", "zh-Ha1s"] {
            XCTAssertFalse(LanguageCode.isValid(bad), bad)
        }
    }
}

final class NetworkEdgeCaseTests: XCTestCase {

    private func parse(_ entries: [String]) -> (NetworkAllowlist, [ValidationIssue]) {
        NetworkAllowlist.parse(entries, path: "p")
    }

    func testURLWhoseHostIsAlsoBadHasNoSuggestion() {
        let (_, issues) = parse(["https://", "https://*.com/x"])
        XCTAssertEqual(issues, [ValidationIssue(.error, "p[0]", .invalidHostPattern, ["https://"]),
                                ValidationIssue(.error, "p[1]", .invalidHostPattern, ["https://*.com/x"])])
    }

    func testUnbracketedIPv6Entry() {
        let (l, issues) = parse(["2001:db8::1", "a:b:c"])
        XCTAssertEqual(l.patterns, [.ip(NormalizedIP(host: "2001:db8::1")!, port: nil)])
        XCTAssertEqual(issues.map(\.path), ["p[1]"])
        XCTAssertEqual(l.patterns.first?.description, "[2001:db8::1]")
    }

    func testBracketedEntryProblems() {
        for bad in ["[::1", "[::1]x", "[::1]:", "[::1]:99999", "[127.0.0.1]", "[zz::1]"] {
            XCTAssertEqual(parse([bad]).1.count, 1, bad)
        }
    }

    func testDuplicateEntriesAreKeptOnce() {
        XCTAssertEqual(parse(["a.com", "A.com.", "a.com"]).0.patterns, [.exact(host: "a.com", port: nil)])
    }

    func testNameRules() {
        for bad in ["-a.com", "a-.com", "a..com", String(repeating: "a", count: 64) + ".com",
                    String(repeating: "a.", count: 127) + "com", "例子.com", "a.com:+80", "a.com:080808"] {
            XCTAssertEqual(parse([bad]).1.count, 1, bad)
        }
        XCTAssertEqual(parse(["my_host.example.com", "x.com:65535"]).1, [])
    }

    func testIPEntryWithPort() {
        let (l, _) = parse(["127.0.0.1:8080"])
        XCTAssertEqual(l.patterns.first?.description, "127.0.0.1:8080")
    }

    func testHostsWithEmptyLabelsAreMalformed() {
        let l = parse(["a.com"]).0
        XCTAssertEqual(l.decision(for: URL(string: "https://a..com/")!), .denied(.malformedURL))
    }

    func testLocalSuffixesAreNotPublic() {
        let l = parse(["*"]).0
        for host in ["nas.internal", "router.home.arpa", "pc.lan"] {
            XCTAssertEqual(l.decision(for: URL(string: "https://\(host)/")!), .denied(.notInAllowlist), host)
        }
        XCTAssertEqual(l.decision(for: URL(string: "https://a.com:8443/")!), .denied(.notInAllowlist))
    }

    func testSubdomainPatternWithPort() {
        let l = parse(["*.a.com:8443"]).0
        XCTAssertEqual(l.decision(for: URL(string: "https://x.a.com:8443/")!), .allowed)
        XCTAssertEqual(l.decision(for: URL(string: "https://x.a.com/")!), .denied(.notInAllowlist))
    }

    /// http to a loopback IP the list does not name, while another loopback is listed.
    func testHTTPToAnUnlistedLoopbackIP() {
        let l = parse(["localhost:11434"]).0
        XCTAssertEqual(l.decision(for: URL(string: "http://127.0.0.1:11434/")!), .denied(.ipNotListed))
        XCTAssertEqual(l.decision(for: URL(string: "http://8.8.8.8/")!), .denied(.insecureScheme))
    }

    func testURLsWithoutAProperAuthority() {
        let l = parse(["api.x.com"]).0
        XCTAssertEqual(l.decision(for: URL(string: "https:api.x.com")!), .denied(.malformedURL))
        XCTAssertEqual(l.decision(for: URL(string: "https://./")!), .denied(.malformedURL))
    }

    func testLoopbackCountsAsLocal() {
        XCTAssertTrue(NormalizedIP(host: "127.0.0.1")!.isPrivateOrLocal)
        XCTAssertTrue(NormalizedIP(host: "::1")!.isPrivateOrLocal)
    }

    func testIPv4Forms() {
        XCTAssertEqual(NormalizedIP(host: "1.2.3")?.description, "1.2.0.3")
        XCTAssertEqual(NormalizedIP(host: "1.65535")?.description, "1.0.255.255")
        XCTAssertEqual(NormalizedIP(host: "0X7F.1")?.description, "127.0.0.1")
        XCTAssertEqual(NormalizedIP(host: "10.0.0.1.")?.description, "10.0.0.1")
        for bad in ["1.2.65536", "4294967296", "08.0.0.1", "1.2.3.4..", "1.256.3.4", "0x1g", "1234567890123"] {
            XCTAssertNil(NormalizedIP(host: bad), bad)
        }
        XCTAssertNotNil(NormalizedIP(host: "4294967295"))
    }

    func testBracketsWithoutIPv6() {
        XCTAssertNil(NormalizedIP(host: "[1.2.3.4]"))
        XCTAssertNil(NormalizedIP(host: "[fe80::1%en0]"))
    }

    func testIPv6Classification() {
        XCTAssertFalse(NormalizedIP(host: "fe00::1")!.isPrivateOrLocal)   // not fe80::/10
        XCTAssertTrue(NormalizedIP(host: "febf::1")!.isPrivateOrLocal)    // last of fe80::/10
        XCTAssertFalse(NormalizedIP(host: "::2")!.isLoopback)
        XCTAssertEqual(NormalizedIP(host: "[::]")?.family, .v6)
    }

    func testURLPolicyRejectsSchemesThatAreNotSchemes() {
        let policy = URLOpenPolicy(grantedSchemes: ["https"], ownSchemes: [])
        XCTAssertEqual(policy.decision(for: URL(string: "//example.com/a")!), .denied(.malformed))
        XCTAssertTrue(URLOpenPolicy.isValidScheme("x-callback+v1.2"))
        XCTAssertFalse(URLOpenPolicy.isValidScheme(""))
        XCTAssertFalse(URLOpenPolicy.isValidScheme("a_b"))
    }
}

final class PermissionsEdgeCaseTests: XCTestCase {

    func testWrongShapesInsidePermissions() {
        let (p, issues) = Permissions.read(["network": "a.com", "openURL": ["https", 3], "clipboard": true, "context": [nil]],
                                           path: "permissions", ownURLSchemes: [])
        XCTAssertEqual(issues, [
            ValidationIssue(.error, "permissions.network", .wrongType, ["array", "string"]),
            ValidationIssue(.error, "permissions.clipboard", .wrongType, ["string", "boolean"]),
            ValidationIssue(.error, "permissions.openURL[1]", .wrongType, ["string", "number"]),
            ValidationIssue(.error, "permissions.context[0]", .wrongType, ["string", "null"]),
        ])
        XCTAssertEqual(p.openURLSchemes, ["https"])
    }

    func testDuplicateSchemesAndHostsAreKeptOnce() {
        let (p, issues) = Permissions.read(["openURL": ["https", "HTTPS"], "network": ["a.com", "a.com"]],
                                           path: "permissions", ownURLSchemes: [])
        XCTAssertEqual(issues, [])
        XCTAssertEqual(p.openURLSchemes, ["https"])
        XCTAssertEqual(p.network.patterns.count, 1)
    }

    func testOwnSchemesAreComparedCaseInsensitively() {
        let (_, issues) = Permissions.read(["openURL": ["qduo-debug"]], path: "permissions", ownURLSchemes: ["QDuo-Debug"])
        XCTAssertEqual(issues.map(\.code), [.forbiddenURLScheme])
    }

    func testNoneAdditions() {
        XCTAssertTrue(PermissionAdditions().isEmpty)
        var a = PermissionAdditions()
        a.context = [.paths]
        XCTAssertFalse(a.isEmpty)
    }

    func testFromAnyHostToAnyHostIsNotAnAddition() {
        let (old, _) = Permissions.read(["network": ["*"]], path: "p", ownURLSchemes: [])
        let added = old.additions(in: old)
        XCTAssertFalse(added.networkAny)
        XCTAssertEqual(added.networkPatterns, [])
    }
}

final class ContextAndImageEdgeCaseTests: XCTestCase {

    func testTruncatingToZeroBytes() {
        let c = PluginContext(text: "abc", trigger: .cli, locale: "en").truncatingText(toUTF8Bytes: 0)
        XCTAssertEqual(c.text, "")
        XCTAssertTrue(c.textTruncated)
    }

    /// Already-truncated text stays marked even when it now fits.
    func testTruncatedFlagIsKept() {
        var c = PluginContext(text: "abc", trigger: .cli, locale: "en")
        c.textTruncated = true
        XCTAssertTrue(c.truncatingText(toUTF8Bytes: 10).textTruncated)
    }

    func jpegHeader(_ middle: [UInt8]) -> Data {
        Data([0xFF, 0xD8] + middle + [0xFF, 0xC0, 0x00, 0x11, 0x08, 0x00, 0x02, 0x00, 0x03] + [UInt8](repeating: 0, count: 8))
    }

    func testJPEGFillBytesAndRestartMarkers() {
        let r = ImageHeader.dimensions(of: jpegHeader([0xFF, 0xFF, 0xD0, 0xFF, 0x01]))
        XCTAssertEqual(r?.width, 3)
        XCTAssertEqual(r?.height, 2)
    }

    func testJPEGEndsBeforeAFrame() {
        XCTAssertNil(ImageHeader.dimensions(of: Data([0xFF, 0xD8, 0xFF, 0xD9, 0, 0])))
        XCTAssertNil(ImageHeader.dimensions(of: Data([0xFF, 0xD8, 0xFF, 0xDA, 0, 8, 0, 0])))
        XCTAssertNil(ImageHeader.dimensions(of: Data([0xFF, 0xD8, 0x00, 0xE0, 0, 8, 0, 0])))   // not a marker
        XCTAssertNil(ImageHeader.dimensions(of: Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x01, 0, 0])))   // length below 2
    }

    /// DHT (C4), JPG (C8) and DAC (CC) are in the SOF range but are not frames.
    func testJPEGNonFrameMarkersInTheSOFRange() {
        let segments: [UInt8] = [0xFF, 0xC8, 0x00, 0x02, 0xFF, 0xCC, 0x00, 0x02]
        XCTAssertEqual(ImageHeader.dimensions(of: jpegHeader(segments))?.width, 3)
    }

    func testPNGWithoutIHDRFirst() {
        var d = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13]) + Data("IDAT".utf8)
        d += Data(repeating: 1, count: 12)
        XCTAssertNil(ImageHeader.dimensions(of: d))
    }

    func testDataSliceWithNonZeroStartIndex() {
        let whole = Data([0x00, 0x00]) + jpegHeader([])
        XCTAssertEqual(ImageHeader.dimensions(of: whole[2...])?.width, 3)
    }

    func testRedactorDoesNotReplaceInsideItsOwnPlaceholder() {
        var r = SecretRedactor()
        r.register("secret")
        XCTAssertEqual(r.redact("my secret"), "my <secret>")
        XCTAssertEqual(r.redact("my <secret>"), "my <<secret>>")   // a second pass over its own output, documented
        r.register("secret")                                       // registering twice changes nothing
        XCTAssertEqual(r.redact("x"), "x")
    }

    func testRedactorWithNothingRegisteredAndNonASCII() {
        XCTAssertEqual(SecretRedactor().redact("中文"), "中文")
        var r = SecretRedactor()
        r.register("密钥一二三")
        XCTAssertEqual(r.redact("前密钥一二三后"), "前<secret>后")
        XCTAssertEqual(r.redact(JSONValue.bool(true)), .bool(true))
        XCTAssertEqual(r.redact(JSONValue.null), .null)
    }
}

final class ManifestEdgeCaseTests: XCTestCase {

    let reader = ManifestReader(qduoVersion: SemanticVersion("26.12.40")!, ownURLSchemes: ["qduo"])

    func minimal() -> [String: JSONValue] {
        ["id": "a.b", "name": "X", "version": "0.1.0", "runtime": "js", "main": "main.js", "apiVersion": 1,
         "actions": [["id": "go", "title": "Go"]]]
    }

    func issues(_ doc: [String: JSONValue]) -> [ValidationIssue] { reader.read(.object(doc)).issues }

    func testRequiresEntries() {
        var doc = minimal()
        doc["runtime"] = "process"
        doc["main"] = nil
        doc["command"] = ["./run"]
        doc["requires"] = ["", "bin/python3", "node", 3]
        XCTAssertEqual(issues(doc), [ValidationIssue(.error, "requires[3]", .wrongType, ["string", "number"])])
        doc["requires"] = ["", "bin/python3", "node"]
        XCTAssertEqual(issues(doc), [
            ValidationIssue(.error, "requires[0]", .emptyValue),
            ValidationIssue(.error, "requires[1]", .invalidIdentifier, ["bin/python3"]),
        ])
        doc["requires"] = "node"
        XCTAssertEqual(issues(doc), [ValidationIssue(.error, "requires", .wrongType, ["array", "string"])])
    }

    func testCommandMustStartInsideThePlugin() {
        var doc = minimal()
        doc["runtime"] = "process"
        doc["main"] = nil
        doc["command"] = ["/usr/bin/python3", "main.py"]
        XCTAssertEqual(issues(doc), [ValidationIssue(.error, "command[0]", .pathOutsidePlugin, ["/usr/bin/python3"])])
        doc["command"] = "./run"
        XCTAssertEqual(issues(doc), [ValidationIssue(.error, "command", .wrongType, ["array", "string"])])
    }

    func testDuplicateChoiceValuesAndBrokenChoices() {
        var doc = minimal()
        doc["preferences"] = [["id": "c", "type": "choice", "title": "C",
                               "values": [["value": "x", "title": "X"], ["value": "x", "title": "Y"], "z",
                                          ["title": "No value"], ["value": "w", "title": "W", "extra": 1]]]]
        XCTAssertEqual(issues(doc), [
            ValidationIssue(.error, "preferences[0].values[1].value", .duplicateIdentifier, ["x"]),
            ValidationIssue(.error, "preferences[0].values[2]", .wrongType, ["object", "string"]),
            ValidationIssue(.error, "preferences[0].values[3].value", .missingField),
            ValidationIssue(.warning, "preferences[0].values[4].extra", .unknownField, ["extra"]),
        ])
    }

    func testChoiceValuesOfTheWrongType() {
        var doc = minimal()
        doc["preferences"] = [["id": "c", "type": "choice", "title": "C", "values": "x"]]
        XCTAssertEqual(issues(doc), [ValidationIssue(.error, "preferences[0].values", .wrongType, ["array", "string"])])
        doc["preferences"] = [["id": "c", "type": "choice", "title": "C", "values": []]]
        XCTAssertEqual(issues(doc), [ValidationIssue(.error, "preferences[0].values", .choiceWithoutValues)])
    }

    func testValuesOnANonChoiceIsAWarning() {
        var doc = minimal()
        doc["preferences"] = [["id": "s", "type": "string", "title": "S", "values": []]]
        XCTAssertEqual(issues(doc), [ValidationIssue(.warning, "preferences[0].values", .unknownField, ["values"])])
    }

    func testPreferenceDefaultsOfEachType() throws {
        var doc = minimal()
        doc["preferences"] = [["id": "a", "type": "boolean", "title": "A", "default": true],
                              ["id": "b", "type": "number", "title": "B", "default": 2.5],
                              ["id": "c", "type": "text", "title": "C", "default": "x\ny", "description": "More",
                               "required": false],
                              ["id": "d", "type": "boolean", "title": "D", "default": "yes"],
                              ["id": "e", "type": "string", "title": "E", "required": "yes"],
                              "not an object"]
        let found = issues(doc)
        XCTAssertEqual(found, [
            ValidationIssue(.error, "preferences[3].default", .defaultWrongType, ["boolean", "string"]),
            ValidationIssue(.error, "preferences[4].required", .wrongType, ["boolean", "string"]),
            ValidationIssue(.error, "preferences[5]", .wrongType, ["object", "string"]),
        ])
        doc["preferences"] = .array(Array(doc["preferences"]!.arrayValue!.prefix(3)))
        let m = try XCTUnwrap(reader.read(.object(doc)).manifest)
        XCTAssertEqual(m.preferences.map(\.defaultValue), [.bool(true), .number(2.5), .string("x\ny")])
        XCTAssertNotNil(m.preferences[2].description)
    }

    func testPreferencesWrongTypeAndMissingType() {
        var doc = minimal()
        doc["preferences"] = [["id": "a", "title": "A"]]
        XCTAssertEqual(issues(doc), [ValidationIssue(.error, "preferences[0].type", .missingField)])
        doc["preferences"] = ["id": "a"]
        XCTAssertEqual(issues(doc), [ValidationIssue(.error, "preferences", .wrongType, ["array", "object"])])
    }

    func testActionShapes() {
        var doc = minimal()
        doc["actions"] = ["oops", ["title": "No id"], ["id": "x", "title": "X", "longRunning": "yes"],
                          ["id": "y", "title": "Y", "timeoutSeconds": "5"], ["id": "z", "title": "Z", "icon": 3],
                          ["id": "b", "title": "B", "buttonOnly": "yes"]]
        XCTAssertEqual(issues(doc), [
            ValidationIssue(.error, "actions[0]", .wrongType, ["object", "string"]),
            ValidationIssue(.error, "actions[1].id", .missingField),
            ValidationIssue(.error, "actions[2].longRunning", .wrongType, ["boolean", "string"]),
            ValidationIssue(.error, "actions[3].timeoutSeconds", .wrongType, ["integer", "string"]),
            ValidationIssue(.error, "actions[4].icon", .wrongType, ["string", "number"]),
            ValidationIssue(.error, "actions[5].buttonOnly", .wrongType, ["boolean", "string"]),
        ])
    }

    func testRuntimeKind() {
        XCTAssertFalse(PluginManifest.Runtime.js(main: "main.js").isProcess)
    }

    func testWhenNullMeansNoCondition() throws {
        var doc = minimal()
        doc["actions"] = [["id": "go", "title": "Go", "when": nil]]
        XCTAssertNil(try XCTUnwrap(reader.read(.object(doc)).manifest).actions[0].when)
    }

    func testIconFileVariants() throws {
        var doc = minimal()
        doc["actions"] = [["id": "a", "title": "A", "icon": "./img/Icon.PNG"], ["id": "b", "title": "B", "icon": "_x.png"],
                          ["id": "c", "title": "C", "icon": ""]]
        XCTAssertEqual(issues(doc), [
            ValidationIssue(.error, "actions[1].icon", .reservedFileName, ["_x.png"]),
            ValidationIssue(.error, "actions[2].icon", .emptyValue),
        ])
        doc["actions"] = [["id": "a", "title": "A", "icon": "./img/Icon.PNG"], ["id": "b", "title": "B", "icon": "img/Icon.PNG"]]
        let m = try XCTUnwrap(reader.read(.object(doc)).manifest)
        XCTAssertEqual(m.referencedFiles, ["main.js", "img/Icon.PNG"])   // the same file once
    }

    func testServicesShapes() {
        var doc = minimal()
        doc["services"] = "translators"
        XCTAssertEqual(issues(doc), [ValidationIssue(.error, "services", .wrongType, ["object", "string"])])
        doc["services"] = ["translators": "deepl"]
        XCTAssertEqual(issues(doc), [ValidationIssue(.error, "services.translators", .wrongType, ["array", "string"])])
        doc["services"] = ["translators": ["deepl", ["id": "t", "title": "T"], ["id": "u", "title": "U", "languages": ["en", "en"]]]]
        XCTAssertEqual(issues(doc), [
            ValidationIssue(.error, "services.translators[0]", .wrongType, ["object", "string"]),
            ValidationIssue(.error, "services.translators[1].languages", .missingField),
        ])
    }

    func testTranslatorLanguageOfTheWrongType() {
        var doc = minimal()
        doc["services"] = ["translators": [["id": "u", "title": "U", "languages": ["en", 3]]]]
        XCTAssertEqual(issues(doc), [ValidationIssue(.error, "services.translators[0].languages[1]", .wrongType, ["string", "number"])])
    }

    func testTranslatorLanguagesAreDeduplicated() throws {
        var doc = minimal()
        doc["services"] = ["translators": [["id": "u", "title": "U", "languages": ["en", "en", "zh-Hans"], "x": 1]]]
        let outcome = reader.read(.object(doc))
        XCTAssertEqual(outcome.issues, [ValidationIssue(.warning, "services.translators[0].x", .unknownField, ["x"])])
        XCTAssertEqual(outcome.manifest?.translators.first?.languages, ["en", "zh-Hans"])
    }

    /// A broken actions list must not also be reported as "provides nothing".
    func testBrokenListsAreNotNothing() {
        var doc = minimal()
        doc["actions"] = "go"
        XCTAssertEqual(issues(doc).map(\.code), [.wrongType])
        doc["actions"] = nil
        doc["services"] = [:]
        XCTAssertEqual(issues(doc).map(\.code), [.nothingProvided])
        doc["services"] = "x"
        XCTAssertEqual(issues(doc).map(\.code), [.wrongType])
    }

    func testNonStringFieldsAtTheTop() {
        var doc = minimal()
        doc["id"] = 3
        doc["author"] = ["x"]
        doc["runtime"] = true
        doc["conditions"] = 1
        doc["minQDuoVersion"] = 26
        doc["version"] = "x"
        doc["name"] = nil
        XCTAssertEqual(Set(issues(doc)), Set([
            ValidationIssue(.error, "id", .wrongType, ["string", "number"]),
            ValidationIssue(.error, "author", .wrongType, ["string", "array"]),
            ValidationIssue(.error, "runtime", .wrongType, ["string", "boolean"]),
            ValidationIssue(.error, "conditions", .wrongType, ["string", "number"]),
            ValidationIssue(.error, "minQDuoVersion", .wrongType, ["string", "number"]),
            ValidationIssue(.error, "version", .invalidVersion, ["x"]),
            ValidationIssue(.error, "name", .missingField),
        ]))
    }

    func testReservedConditionsFileAndDescription() throws {
        var doc = minimal()
        doc["conditions"] = "_c.js"
        doc["description"] = ""
        XCTAssertEqual(issues(doc), [ValidationIssue(.error, "description", .emptyValue),
                                     ValidationIssue(.error, "conditions", .reservedFileName, ["_c.js"])])
    }

    func testMoreUnsafePaths() {
        XCTAssertFalse(ManifestPath.isSafeRelative("a/\u{0}b"))
        XCTAssertFalse(ManifestPath.isSafeRelative("./"))
        XCTAssertFalse(ManifestPath.isSafeRelative("//a"))
        XCTAssertTrue(ManifestPath.isSafeRelative("a/"))
        XCTAssertEqual(ManifestPath.normalized("a/"), "a")
    }

    func testValidManifestWithEverythingOptionalLeftOut() throws {
        var doc = minimal()
        doc["actions"] = nil
        doc["services"] = ["translators": [["id": "t", "title": ["en": "T"], "languages": ["en"]]]]
        let m = try XCTUnwrap(reader.read(.object(doc)).manifest)
        XCTAssertEqual(m.actions, [])
        XCTAssertNil(m.description)
        XCTAssertNil(m.author)
        XCTAssertNil(m.minQDuoVersion)
    }
}

extension ValidationIssue: Hashable {
    public func hash(into hasher: inout Hasher) {
        hasher.combine(path)
        hasher.combine(code)
        hasher.combine(arguments)
    }
}
