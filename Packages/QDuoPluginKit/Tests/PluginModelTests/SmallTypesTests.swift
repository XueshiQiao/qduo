import XCTest
@testable import PluginModel

final class LocalizedTextTests: XCTestCase {

    func testPlainString() {
        let (t, issues) = LocalizedText.read("Hello", path: "name")
        XCTAssertEqual(issues, [])
        XCTAssertEqual(t?.resolved(preferredLanguages: ["zh-Hans"]), "Hello")
    }

    func testTableResolutionOrder() {
        let (t, _) = LocalizedText.read(["en": "Translate", "zh-Hans": "翻译", "ja": "翻訳"], path: "title")
        XCTAssertEqual(t?.resolved(preferredLanguages: ["zh-Hans"]), "翻译")
        XCTAssertEqual(t?.resolved(preferredLanguages: ["zh-Hans-CN"]), "翻译")        // region dropped
        XCTAssertEqual(t?.resolved(preferredLanguages: ["ZH-hans"]), "翻译")           // case-insensitive
        XCTAssertEqual(t?.resolved(preferredLanguages: ["fr", "ja"]), "翻訳")          // second preference
        XCTAssertEqual(t?.resolved(preferredLanguages: ["fr"]), "Translate")          // falls back to en
    }

    func testWithoutEnglishFallsBackToFirstKey() {
        let (t, _) = LocalizedText.read(["zh-Hant": "翻譯", "ja": "翻訳"], path: "title")
        XCTAssertEqual(t?.resolved(preferredLanguages: ["fr"]), "翻訳")   // "ja" sorts before "zh-Hant"
    }

    func testRegionTagFallsBackToBaseLanguage() {
        let (t, _) = LocalizedText.read(["zh": "中文", "en": "Chinese"], path: "t")
        XCTAssertEqual(t?.resolved(preferredLanguages: ["zh-Hant-TW"]), "中文")
    }

    func testEmptyStringIsReported() {
        let (t, issues) = LocalizedText.read("", path: "name")
        XCTAssertNil(t)
        XCTAssertEqual(issues, [ValidationIssue(.error, "name", .emptyValue)])
    }

    func testEmptyTableIsReported() {
        let (t, issues) = LocalizedText.read([:], path: "name")
        XCTAssertNil(t)
        XCTAssertEqual(issues, [ValidationIssue(.error, "name", .emptyValue)])
    }

    func testNonStringEntryIsReported() {
        let (_, issues) = LocalizedText.read(["en": "ok", "zh-Hans": 3], path: "name")
        XCTAssertEqual(issues, [ValidationIssue(.error, "name.zh-Hans", .wrongType, ["string", "number"])])
    }

    func testWrongTypeIsReported() {
        let (t, issues) = LocalizedText.read(3, path: "name")
        XCTAssertNil(t)
        XCTAssertEqual(issues, [ValidationIssue(.error, "name", .wrongType, ["string or object", "number"])])
    }
}

final class SemanticVersionTests: XCTestCase {

    func testParses() {
        let v = SemanticVersion("1.2.3")
        XCTAssertEqual(v?.major, 1); XCTAssertEqual(v?.minor, 2); XCTAssertEqual(v?.patch, 3)
        XCTAssertEqual(v?.prerelease, [])
        XCTAssertEqual(SemanticVersion("1.2.0-beta.1")?.prerelease, [.text("beta"), .numeric(1)])
        XCTAssertEqual(SemanticVersion("26.12.40")?.description, "26.12.40")
        XCTAssertEqual(SemanticVersion("1.0.0+build.7")?.description, "1.0.0")   // metadata ignored
        XCTAssertEqual(SemanticVersion("1.0.0-rc.1")?.description, "1.0.0-rc.1")
    }

    func testRejects() {
        for bad in ["", "1", "1.2", "v1.2.0", "1.2.3.4", "01.2.3", "1.02.3", "1.2.3-", "1.2.3-01",
                    "1.2.3-a..b", "-1.2.3", "1.2.x", " 1.2.3", "1.2.3 ", "99999999999999999999.0.0"] {
            XCTAssertNil(SemanticVersion(bad), bad)
        }
    }

    func testOrdering() {
        let ordered = ["1.0.0-alpha", "1.0.0-alpha.1", "1.0.0-alpha.beta", "1.0.0-beta", "1.0.0-beta.2",
                       "1.0.0-beta.11", "1.0.0-rc.1", "1.0.0", "1.0.1", "1.1.0", "2.0.0"]
        let versions = ordered.map { SemanticVersion($0)! }
        for i in 0..<(versions.count - 1) {
            XCTAssertLessThan(versions[i], versions[i + 1], "\(ordered[i]) < \(ordered[i + 1])")
            XCTAssertFalse(versions[i + 1] < versions[i])
        }
        XCTAssertEqual(SemanticVersion("1.0.0+a"), SemanticVersion("1.0.0+b"))
        XCTAssertFalse(SemanticVersion("1.0.0")! < SemanticVersion("1.0.0")!)
    }
}

final class PluginIDTests: XCTestCase {

    func testValid() {
        for good in ["com.example.deepl", "a.b", "io.github.some-user.tool", "x1.y2", "com.example.a-b-c"] {
            XCTAssertNoThrow(try PluginID.parse(good).get(), good)
        }
    }

    func testProblems() {
        XCTAssertEqual(PluginID.parse("").failure, .empty)
        XCTAssertEqual(PluginID.parse("deepl").failure, .tooFewSegments)
        XCTAssertEqual(PluginID.parse("a..b").failure, .emptySegment)
        XCTAssertEqual(PluginID.parse(".a.b").failure, .emptySegment)
        XCTAssertEqual(PluginID.parse("a.b.").failure, .emptySegment)
        XCTAssertEqual(PluginID.parse("Com.example").failure, .invalidCharacter)
        XCTAssertEqual(PluginID.parse("com.ex ample").failure, .invalidCharacter)
        XCTAssertEqual(PluginID.parse("com.ex_ample").failure, .invalidCharacter)
        XCTAssertEqual(PluginID.parse("com.例子").failure, .invalidCharacter)
        XCTAssertEqual(PluginID.parse("com.-example").failure, .edgeHyphen)
        XCTAssertEqual(PluginID.parse("com.example-").failure, .edgeHyphen)
        XCTAssertEqual(PluginID.parse("a." + String(repeating: "b", count: 99)).failure, .tooLong)
        XCTAssertNoThrow(try PluginID.parse("a." + String(repeating: "b", count: 98)).get())   // exactly 100
    }

    func testReservedPrefix() throws {
        XCTAssertEqual(try PluginID.parse("app.qduo.deepl").get().reservedPrefix, "app.qduo.")
        XCTAssertEqual(try PluginID.parse("me.xueshi.thing").get().reservedPrefix, "me.xueshi.")
        XCTAssertNil(try PluginID.parse("app.qduoish.x").get().reservedPrefix)
        XCTAssertNil(try PluginID.parse("com.example").get().reservedPrefix)
    }

    func testOrderingAndDescription() {
        XCTAssertLessThan(PluginID(unchecked: "a.b"), PluginID(unchecked: "a.c"))
        XCTAssertEqual(PluginID(unchecked: "a.b").description, "a.b")
    }

    func testLocalIdentifier() {
        for good in ["translate", "t", "a_b", "a-b", "A1", String(repeating: "x", count: 64)] {
            XCTAssertTrue(LocalIdentifier.isValid(good), good)
        }
        for bad in ["", "1abc", "_a", "-a", "a b", "a.b", "a/b", "翻译", String(repeating: "x", count: 65)] {
            XCTAssertFalse(LocalIdentifier.isValid(bad), bad)
        }
    }
}

final class ValidationIssueTests: XCTestCase {

    func testMessageIncludesPathAndArguments() {
        let issue = ValidationIssue(.error, "actions[0].timeoutSeconds", .timeoutOutOfRange, ["500", "1", "300"])
        XCTAssertTrue(issue.message.contains("actions[0].timeoutSeconds"))
        XCTAssertTrue(issue.message.contains("500"))
        XCTAssertTrue(issue.message.contains("300"))
        XCTAssertEqual(issue.description, issue.message)
    }

    func testEveryCodeHasAMessage() {
        for code in IssueCode.allCases {
            let message = ValidationIssue(.error, "p", code, ["a", "b", "c"]).message
            XCTAssertFalse(message.isEmpty, code.rawValue)
            XCTAssertFalse(message.contains("%"), "unfilled placeholder in \(code.rawValue)")
        }
    }

    func testDocumentLevelIssueHasNoDanglingPath() {
        let message = ValidationIssue(.error, "", .invalidJSON, ["12"]).message
        XCTAssertFalse(message.hasPrefix(":"))
        XCTAssertFalse(message.hasPrefix(" "))
    }

    func testHasErrors() {
        XCTAssertFalse([ValidationIssue(.warning, "", .unknownField, ["x"])].hasErrors)
        XCTAssertTrue([ValidationIssue(.warning, "", .unknownField, ["x"]),
                       ValidationIssue(.error, "", .missingField)].hasErrors)
        XCTAssertFalse([ValidationIssue]().hasErrors)
    }
}

extension Result {
    var failure: Failure? {
        if case .failure(let f) = self { return f }
        return nil
    }
}
