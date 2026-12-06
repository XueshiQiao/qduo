import XCTest

/// A single line break between two lines of prose is drawn as a new paragraph;
/// every line break Markdown needs as it is stays as it is.
final class ResultParagraphsTests: XCTestCase {

    private func split(_ text: String) -> String { ResultParagraphs.splittingLines(text) }

    func testProseLinesBecomeParagraphs() {
        XCTAssertEqual(split("第一段。\n第二段。\n第三段。"), "第一段。\n\n第二段。\n\n第三段。")
        XCTAssertEqual(split("One.\nTwo."), "One.\n\nTwo.")
        XCTAssertEqual(split("**注意**：第一段\n第二段"), "**注意**：第一段\n\n第二段", "bold at the start is still prose")
    }

    func testExistingParagraphBreaksAreUnchanged() {
        XCTAssertEqual(split("One.\n\nTwo."), "One.\n\nTwo.")
        XCTAssertEqual(split("One.\n"), "One.\n", "a trailing line break adds nothing")
        XCTAssertEqual(split("One."), "One.")
    }

    func testListsTablesHeadingsQuotesAreUnchanged() {
        let list = "Items:\n- a\n- b\n1. c\n2) d"
        XCTAssertEqual(split(list), list)
        let table = "| a | b |\n|---|---|\n| 1 | 2 |"
        XCTAssertEqual(split(table), table)
        XCTAssertEqual(split("# Title\nBody"), "# Title\nBody")
        XCTAssertEqual(split("> quoted\n> more"), "> quoted\n> more")
        XCTAssertEqual(split("Title\n===\nBody"), "Title\n===\nBody")
        XCTAssertEqual(split("Above\n---\nBelow"), "Above\n---\nBelow")
        XCTAssertEqual(split("- item\n  continued"), "- item\n  continued", "indented lines are kept")
    }

    func testCodeBlocksAreUnchanged() {
        let code = "Run:\n```\nfirst line\nsecond line\n```\nDone.\nAgain."
        XCTAssertEqual(split(code), "Run:\n```\nfirst line\nsecond line\n```\nDone.\n\nAgain.")
    }

    func testExplicitHardBreaksAreKept() {
        XCTAssertEqual(split("Line one  \nLine two"), "Line one  \nLine two")
        XCTAssertEqual(split("Line one\\\nLine two"), "Line one\\\nLine two")
    }

    func testWindowsLineEndings() {
        XCTAssertEqual(split("One.\r\nTwo."), "One.\n\nTwo.")
    }
}
