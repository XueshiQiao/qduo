import XCTest

/// What Copy and Replace put down for a result shown as Markdown: plain text
/// without the marks, and HTML with the bold and the links.
final class ResultExportTests: XCTestCase {

    private let sample = """
        # 标题

        这些发现**不影响 NIST 的后量子标准**，见[其 12 月 2 日的公告](<https://e.example/a(b)>)。
        第二段，只隔了一个换行。

        - **发现弱点**：一直存在
        - 第二条，`**kwargs` 和 2**8 保持原样

        3. 三
        4. 四

        ```
        x = a ** b
        ```
        """

    func testPlainDropsTheMarksAndKeepsTheLayout() {
        XCTAssertEqual(ResultExport(markdown: sample).plain, """
            标题

            这些发现不影响 NIST 的后量子标准，见其 12 月 2 日的公告。

            第二段，只隔了一个换行。

            - 发现弱点：一直存在
            - 第二条，**kwargs 和 2**8 保持原样

            3. 三
            4. 四

            x = a ** b
            """)
    }

    func testHTMLKeepsBoldAndLinksAndDropsRawHTML() {
        let html = ResultExport(markdown: sample + "\n\n<script>alert(1)</script> <b>x</b>").html
        XCTAssertTrue(html.hasPrefix("<meta charset=\"utf-8\">"))
        XCTAssertTrue(html.contains("<strong>不影响 NIST 的后量子标准</strong>"))
        XCTAssertTrue(html.contains(#"<a href="https://e.example/a(b)">其 12 月 2 日的公告</a>"#))
        XCTAssertTrue(html.contains("<code>**kwargs</code>"))
        XCTAssertFalse(html.contains("<script>"))
        XCTAssertFalse(html.contains("<b>x</b>"))
    }

    func testPlainTextStaysPlain() {
        let text = "第一行\n\n第二行"
        XCTAssertEqual(ResultExport(markdown: text).plain, text)
    }

    func testNestedListAndTable() {
        let md = "- 外层\n  - 里层\n- 第二\n\n| a | b |\n|---|---|\n| 1 | 2 |"
        XCTAssertEqual(ResultExport(markdown: md).plain, "- 外层\n  - 里层\n- 第二\n\na\tb\n1\t2")
    }

    // MARK: Text that is not Markdown

    func testTextFromALocalToolIsNotMarkdown() {
        func form(_ op: TextTransform) -> ResultForm { ResultForm(of: DefaultActions.transform("x", "x", op), text: "**a**") }
        XCTAssertEqual(form(.jsonPretty), .json)
        XCTAssertEqual(form(.sortLines), .plain)
        XCTAssertEqual(form(.count), .markdown)
    }

    func testAnAnswerThatIsPlainlyNotMarkdown() {
        func form(_ text: String) -> ResultForm { ResultForm(of: DefaultActions.ai("x", "x", "p"), text: text) }
        XCTAssertEqual(form("**重点**：看这里"), .markdown)
        XCTAssertEqual(form("{\n  \"a\": 1\n}"), .json)
        XCTAssertEqual(form("/a/__init__.py\n~/b.txt"), .plain)
        XCTAssertEqual(form("[1] 见附录"), .markdown)
        XCTAssertEqual(form(""), .markdown)
    }

    func testACodeBlockKeepsIndentationAndCannotBeEndedFromInside() {
        XCTAssertEqual(ResultForm.codeBlock("{\n  \"a\": 1\n}", language: "json"), "```json\n{\n  \"a\": 1\n}\n```")
        XCTAssertTrue(ResultForm.codeBlock("\"```\"", language: "json").hasPrefix("````json\n"))
    }
}
