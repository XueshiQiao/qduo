import XCTest
import PluginModel
import Conditions

final class PathFinderTests: XCTestCase {

    private let home = NSHomeDirectory()

    private func find(_ text: String, on disk: String...) -> [String] {
        let all = Set(disk.map { ($0 as NSString).expandingTildeInPath })
        return PathFinder.paths(in: text, exists: all.contains)
    }

    func testALineOfTerminalOutputWithItsFrame() {
        XCTAssertEqual(find("\n│  /Users/me/.config/cliamp/config.toml                                    │\n", on: "/Users/me/.config/cliamp/config.toml"),
                       ["/Users/me/.config/cliamp/config.toml"])
    }

    func testWhatIsAroundItIsLeftOut() {
        let file = "/Users/me/Code/main.swift"
        for text in ["see \(file).", "在\(file)这个文件里", "(\(file))", "`\(file)`", "\(file):12:5: error: x", "config=\(file),", "打开「\(file)」。",
                     "error in \(file)", "file://\(file)", "path:\(file)"] {
            XCTAssertEqual(find(text, on: file), [file], text)
        }
    }

    func testNamesWithSpaces() {
        let file = "/Users/me/My Files/a (1).png"
        XCTAssertEqual(find("Saved to \(file) just now", on: file, "/Users/me/My"), [file], "the longest that exists")
        XCTAssertEqual(find(#"open /Users/me/My\ Files/a\ \(1\).png now"#, on: file), [file])
        XCTAssertEqual(find("file:///Users/me/My%20Files/a%20(1).png", on: file), [file])
    }

    func testALineTheTerminalBroke() {
        let file = "/Users/me/Library/Application Support/thing/settings.json"
        XCTAssertEqual(find("│ /Users/me/Library/Application Support/th │\n│ ing/settings.json                        │", on: file), [file])
        XCTAssertEqual(find("│ /Users/me/Library/Application │\n│ Support/thing/settings.json   │", on: file), [file])
        // The folder is there as well; the file is what is meant.
        XCTAssertEqual(find("/Users/me/Code/\nREADME.md", on: "/Users/me/Code", "/Users/me/Code/README.md"), ["/Users/me/Code/README.md"])
        XCTAssertEqual(find("/Users/me/Code\n第二行", on: "/Users/me/Code"), ["/Users/me/Code"])
    }

    func testSeveralInOrderAndOnce() {
        XCTAssertEqual(find("cp ~/a.txt /tmp/b.txt && rm ~/a.txt", on: "~/a.txt", "/tmp/b.txt"), [home + "/a.txt", "/tmp/b.txt"])
    }

    func testNotEverySlashIsAPath() {
        for text in ["and/or", "2026/12/31", "https://example.com/Users/me", "1 / 2", "//", "/", "没有路径", "/no/such/file"] {
            XCTAssertEqual(find(text, on: "/", "/Users/me", "/12/31", "/or"), [], text)
        }
    }

    func testALongTextCostsLittle() {
        var checks = 0
        _ = PathFinder.paths(in: String(repeating: "/a b c d e f g h. ", count: 1000), exists: { _ in checks += 1; return false })
        XCTAssertLessThanOrEqual(checks, 600)
    }

    // MARK: When the plugin is recommended

    func testWhenExtractingIsRecommended() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let manifest = root.appendingPathComponent("plugins/builtin/dev.xueshi.extract/qduo-plugin.json")
        let object = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: manifest))
        let actions = try XCTUnwrap(object.objectValue?["actions"]?.arrayValue).compactMap(\.objectValue)
        let clock = { ProcessInfo.processInfo.systemUptime }
        let evaluator = ConditionEvaluator(now: clock, regex: TimedRegexMatcher(now: clock, onFirstTimeout: { _ in }))
        func fitting(_ text: String) throws -> [String] {
            let facts = AppSelectionFacts(text: text, appBundleID: nil, linkHint: false)
            return try actions.filter { action in
                let rule = try XCTUnwrap(action["suggest"]?.objectValue?["rule"])
                XCTAssertEqual(rule, action["when"])
                XCTAssertEqual(SuggestJudge.problems(rule), [])
                return evaluator.evaluate(try XCTUnwrap(SuggestJudge.parsed(rule)), facts: facts, js: nil, deadline: clock() + 1) == .yes
            }.compactMap { $0["id"]?.stringValue }
        }
        XCTAssertEqual(try fitting("│  /Users/me/.config/cliamp/config.toml        │"), ["path"])
        XCTAssertEqual(try fitting("在~/Code/a.txt里"), ["path"])
        XCTAssertEqual(try fitting("文档在 https://example.com/docs?id=3 ，你看下"), ["url"])
        XCTAssertEqual(try fitting(#"接口返回 {"code": 0, "data": [1]} 就对了"#), ["json"])
        for text in ["/Users/me/a.txt", "https://example.com/a/b", #"{"a": 1}"#, "好的，我看一下", "and/or", "1/2 cup", "2026/12/31", "See you tomorrow"] {
            XCTAssertEqual(try fitting(text), [], text)
        }
    }
}
