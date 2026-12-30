import XCTest

final class CodeTokensTests: XCTestCase {

    private func parts(_ code: String, _ language: String?) -> [CodeTokens.Kind: [String]] {
        Dictionary(grouping: CodeTokens.split(code, language: language), by: \.kind).mapValues { $0.map(\.text) }
    }

    func testPython() {
        let found = parts("@lru_cache(maxsize=1)\ndef load(path: str) -> Config:  # once\n    return open(path, \"r\")", "python")
        XCTAssertEqual(found[.keyword], ["def", "return"])
        XCTAssertEqual(found[.string], ["\"r\""])
        XCTAssertEqual(found[.comment], ["# once"])
        XCTAssertEqual(found[.number], ["1"])
        XCTAssertEqual(found[.type], ["Config"])
    }

    func testMarksInsideAStringAreNotComments() {
        XCTAssertNil(parts("let a = \"https://example.com\"", "swift")[.comment])
        XCTAssertNil(parts("a = '# no'", "python")[.comment])
        XCTAssertNil(parts("echo $# ${#a}", "bash")[.comment])
        XCTAssertEqual(parts("x // it's \"one\"", "swift")[.comment], ["// it's \"one\""])
    }

    func testRustLifetimesAreNotStrings() {
        XCTAssertEqual(parts("fn a<'a>(x: &'a str, c: char) { 'x' }", "rust")[.string], ["'x'"])
    }

    func testSQLKeywordsInEitherCase() {
        XCTAssertEqual(parts("SELECT id from t", "sql")[.keyword], ["SELECT", "from"])
    }

    func testConstantsAndNamesWithDigitsArePlain() {
        let found = parts("MAX_SIZE = utf8 + 0xFF + 1.5e3", "python")
        XCTAssertNil(found[.type])
        XCTAssertEqual(found[.number], ["0xFF", "1.5e3"])
    }

    func testTheLanguageIsTheFirstWordInAnyCase() {
        for language in ["Python", "python title=\"a.py\"", " PY "] {
            XCTAssertEqual(parts("return 1", language)[.keyword], ["return"], language)
        }
    }

    func testUnknownLanguagesStayPlain() {
        let tree = "src/\n  main.swift // \"x\" 12"
        for language in [nil, "", "text", "whatever"] {
            XCTAssertEqual(CodeTokens.split(tree, language: language), [.init(text: tree, kind: .plain)])
        }
    }

    /// A streamed answer shows every beginning of the code on its way.
    func testEveryBeginningKeepsAllItsText() {
        let code = "/* 说明 👍 */\nlet s = \"\"\"\n  多行 \\\"x\\\"\n  \"\"\"\nlet n = 0x1F // end\nlet u = \"open"
        for language in ["swift", "js", "python", "bash", "sql", "json", "rust", "php", "css", "go", "yaml", "c"] {
            for length in 0...code.count {
                let part = String(code.prefix(length))
                XCTAssertEqual(CodeTokens.split(part, language: language).map(\.text).joined(), part, language)
            }
        }
    }

    func testLongCodeIsQuick() {
        let code = String(repeating: "    let value = try await load(\"name\", 42) // comment\n", count: 400)
        let start = Date()
        _ = CodeTokens.split(code, language: "swift")
        let took = Date().timeIntervalSince(start)
        print("CODETOKENS 400 lines: \(Int(took * 1000)) ms")
        XCTAssertLessThan(took, 0.25)
    }
}
