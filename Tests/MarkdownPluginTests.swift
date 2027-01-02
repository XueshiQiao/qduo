import XCTest
import JavaScriptCore
import PluginModel

/// Tests for the shipped Markdown plugin (`dev.xueshi.markdown`):
/// recommendation conditions and JS conversion helpers.
final class MarkdownPluginTests: CatalogTestCase {

    private func loadPluginJS() throws -> JSContext {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let scriptPath = root.appendingPathComponent("plugins/builtin/dev.xueshi.markdown/main.js")
        let scriptSource = try String(contentsOf: scriptPath, encoding: .utf8)
        let jsContext = try XCTUnwrap(JSContext())
        jsContext.evaluateScript("var module = { exports: {} };")
        jsContext.evaluateScript(scriptSource)
        XCTAssertNil(jsContext.exception, "Plugin JS threw on load: \(jsContext.exception?.toString() ?? "")")
        return jsContext
    }

    // MARK: - A01: Markdown to Rich Text recommendations

    func testMarkdownToRichTextRecommended() {
        let samples = [
            "# 标题\n\n这是**加粗**的说明。",
            "请先**备份数据**，再执行**升级操作**。",
            "# 参考文档\n\n详见[官方说明](https://example.com/docs)。",
            "查看[首页](https://example.com)和[文档](https://example.com/docs)。",
            "# 第一节\n\n正文内容。\n\n## 第二节\n\n更多内容。",
            "| 名称 | 价格 |\n| --- | --- |\n| 苹果 | 5 |\n| 香蕉 | 3 |",
            "# 使用示例\n\n```python\nprint('hello')\n```",
            "主要步骤：\n\n- **第一步**：安装依赖\n- **第二步**：启动服务",
            "# 清单\n\n- 第一项\n- 第二项",
            "看[指南](https://example.com/guide)了解**重点内容**。",
        ]
        for sampleText in samples {
            XCTAssertTrue(
                recommended(sampleText).contains("markdownToRichText"),
                "Expected markdownToRichText for:\n\(sampleText)\nGot: \(recommended(sampleText))"
            )
        }
    }

    func testMarkdownToRichTextNotRecommended() {
        let nonSamples = [
            "2 ** 3",
            "2 ** 3 ** 4",
            "2**3 + 4**5",
            "a * b * c",
            "# 注释",
            "# 第一行注释\n# 第二行注释",
            "数组[0](参数)",
            "数组[0](参数) 和 数组[1](参数)",
            "只有一个**加粗**",
            "只有一个[链接](https://example.com)",
            "普通的两行文字\n第二行文字",
            """
            # 计算圆面积
            def calc_area(radius):
                # 返回面积
                return 3.14 * radius ** 2
            """,
            """
            #!/bin/bash
            # 安装依赖
            brew install ffmpeg
            # 查看状态
            git status
            """,
            """
            def combine(*args, **kwargs):
                return dict(**kwargs)
            """,
            "{\"title\": \"**a**\", \"note\": \"**b**\"}",
            "<p><strong>你好</strong>和<a href=\"https://example.com\">链接</a></p>",
        ]
        for sampleText in nonSamples {
            XCTAssertFalse(
                recommended(sampleText).contains("markdownToRichText"),
                "Did not expect markdownToRichText for:\n\(sampleText)\nGot: \(recommended(sampleText))"
            )
        }
    }

    // MARK: - A01: Markdown to HTML conversion

    func testMarkdownToHTMLConversion() throws {
        let jsContext = try loadPluginJS()
        func convert(_ inputMarkdown: String) -> String {
            jsContext.setObject(inputMarkdown, forKeyedSubscript: "sampleMarkdown" as NSString)
            let htmlValue = jsContext.evaluateScript("markdownToHTML(sampleMarkdown)")?.toString() ?? ""
            XCTAssertNil(jsContext.exception, "JS exception: \(jsContext.exception?.toString() ?? "")")
            return htmlValue
        }

        let richMarkdown = """
        # 主标题

        这是**加粗**、*斜体*、~~删除线~~和`行内代码`，见[官网](https://example.com)。

        - 第一项
        - 第二项

        1. 步骤一
        2. 步骤二

        > 引用一段话

        | 名称 | 数量 |
        | --- | ---: |
        | 苹果 | 3 |

        ```js
        const sum = a < b ? 1 : 2;
        ```
        """
        let htmlOutput = convert(richMarkdown)
        XCTAssertTrue(htmlOutput.contains("<h1>主标题</h1>"), htmlOutput)
        XCTAssertTrue(htmlOutput.contains("<strong>加粗</strong>"), htmlOutput)
        XCTAssertTrue(htmlOutput.contains("<em>斜体</em>"), htmlOutput)
        XCTAssertTrue(htmlOutput.contains("<del>删除线</del>"), htmlOutput)
        XCTAssertTrue(htmlOutput.contains("<code>行内代码</code>"), htmlOutput)
        XCTAssertTrue(htmlOutput.contains(#"<a href="https://example.com">官网</a>"#), htmlOutput)
        XCTAssertTrue(htmlOutput.contains("<ul>\n<li>第一项</li>\n<li>第二项</li>\n</ul>"), htmlOutput)
        XCTAssertTrue(htmlOutput.contains("<ol>\n<li>步骤一</li>\n<li>步骤二</li>\n</ol>"), htmlOutput)
        XCTAssertTrue(htmlOutput.contains("<blockquote>"), htmlOutput)
        XCTAssertTrue(htmlOutput.contains("<table>"), htmlOutput)
        XCTAssertTrue(htmlOutput.contains(#"<td style="text-align:right">3</td>"#), htmlOutput)
        XCTAssertTrue(htmlOutput.contains(#"<pre><code class="language-js">const sum = a &lt; b ? 1 : 2;</code></pre>"#), htmlOutput)

        // Blocks unsafe javascript: URLs and escapes raw HTML
        let unsafeOutput = convert("[点我](javascript:alert(1)) <script>x</script>")
        XCTAssertFalse(unsafeOutput.contains("javascript:"), unsafeOutput)
        XCTAssertFalse(unsafeOutput.contains("<script>"), unsafeOutput)
        XCTAssertTrue(unsafeOutput.contains("&lt;script&gt;"), unsafeOutput)
    }
}
