import XCTest
import JavaScriptCore
import PluginModel

/// Tests for the shipped Markdown plugin (`dev.xueshi.markdown`):
/// recommendation conditions, ResultForm handling, and JS conversion helpers.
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

    // MARK: - A02: HTML to Markdown / Plain Text recommendations

    func testHTMLActionsRecommended() {
        let htmlSamples = [
            "<p>你好</p>",
            "<p>查看<a href=\"https://example.com\">文档</a></p><ul><li>第一条</li><li>第二条</li></ul>",
            "<div><h2>说明</h2><p>这是<strong>重点</strong>内容。</p></div>",
            "<P>第一段<P>第二段",
            "<pre><code class=\"language-js\">\nconst total = 1;\n</code></pre>",
            "<img src=\"https://example.com/pic.png\" alt=\"示意图\">",
            "<table><tr><th>名称</th><th>数量</th></tr><tr><td>苹果</td><td>3</td></tr></table>",
        ]
        for sampleHTML in htmlSamples {
            let picks = recommended(sampleHTML)
            XCTAssertTrue(picks.contains("htmlToMarkdown"), "Expected htmlToMarkdown for:\n\(sampleHTML)\nGot: \(picks)")
        }
        // Without URLs competing for the top 3 recommendation slots, both HTML actions appear.
        for plainHTML in [
            "<p>你好</p>",
            "<div><h2>说明</h2><p>这是<strong>重点</strong>内容。</p></div>",
            "<P>第一段<P>第二段",
            "<table><tr><th>名称</th><th>数量</th></tr><tr><td>苹果</td><td>3</td></tr></table>",
        ] {
            let picks = recommended(plainHTML)
            XCTAssertTrue(picks.contains("htmlToText"), "Expected htmlToText for:\n\(plainHTML)\nGot: \(picks)")
        }
    }

    func testHTMLActionsNotRecommended() {
        let nonHTMLSamples = [
            "a < b && c > d",
            "if (count < 10 && total > 0) return true",
            "List<String>",
            "Map<String, Int>",
            "Box<i>",
            "Result<Data, Error>",
            "Tom &amp; Jerry &#39;s",
            "<https://example.com>",
            "{\"html\": \"<p>hello</p>\"}",
            """
            function Card({ title }) {
              return (
                <div className="card">
                  <h2>{title}</h2>
                </div>
              )
            }
            """,
            "<div className=\"box\"><p>Hello</p></div>",
            "<button onClick={handleSave}>Save</button>",
            "<Card><p>Hello</p></Card>",
            "<><p>First</p><p>Second</p></>",
            "<p>{user.name}</p>",
            "<ul>{items.map(item => <li>{item}</li>)}</ul>",
            """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
              <key>CFBundleName</key>
              <string>QDuo</string>
            </dict>
            </plist>
            """,
            "<dict><key>Name</key><string>Demo</string></dict>",
            "<svg viewBox=\"0 0 10 10\"><circle cx=\"5\" cy=\"5\" r=\"4\"/></svg>",
            "# 标题\n\n第一行<br>第二行\n\n**加粗**",
        ]
        for sampleText in nonHTMLSamples {
            let picks = recommended(sampleText)
            XCTAssertFalse(picks.contains("htmlToMarkdown"), "Did not expect htmlToMarkdown for:\n\(sampleText)\nGot: \(picks)")
            XCTAssertFalse(picks.contains("htmlToText"), "Did not expect htmlToText for:\n\(sampleText)\nGot: \(picks)")
        }
    }

    // MARK: - A02: HTML to Markdown and Plain Text conversion (including messy web HTML)

    func testHTMLToMarkdownStandardElements() throws {
        let jsContext = try loadPluginJS()
        func toMarkdown(_ rawHTML: String) -> String {
            jsContext.setObject(rawHTML, forKeyedSubscript: "sampleHTML" as NSString)
            let output = jsContext.evaluateScript("htmlToMarkdown(sampleHTML)")?.toString() ?? ""
            XCTAssertNil(jsContext.exception, "JS exception: \(jsContext.exception?.toString() ?? "")")
            return output
        }

        let cleanHTML = """
        <h1>文章标题</h1>
        <p>这是<strong>加粗</strong>、<em>斜体</em>、<del>删除</del>和<code>code()</code>，见<a href="https://example.com/a">链接</a>。</p>
        <ul>
          <li>苹果
            <ul>
              <li>红富士</li>
            </ul>
          </li>
          <li>香蕉</li>
        </ul>
        <ol start="3">
          <li>第三步</li>
          <li>第四步</li>
        </ol>
        <blockquote><p>一段引用</p></blockquote>
        <pre><code class="language-swift">let x = a &lt; b &amp;&amp; c &gt; d</code></pre>
        <table>
          <thead><tr><th>项目</th><th>说明</th></tr></thead>
          <tbody><tr><td>A</td><td>a | b</td></tr></tbody>
        </table>
        <p><img src="https://example.com/logo.png" alt="图标"></p>
        """
        let mdOutput = toMarkdown(cleanHTML)
        XCTAssertTrue(mdOutput.contains("# 文章标题"), mdOutput)
        XCTAssertTrue(mdOutput.contains("这是**加粗**、*斜体*、~~删除~~和`code()`，见[链接](https://example.com/a)。"), mdOutput)
        XCTAssertTrue(mdOutput.contains("- 苹果\n  - 红富士\n- 香蕉"), mdOutput)
        XCTAssertTrue(mdOutput.contains("3. 第三步\n4. 第四步"), mdOutput)
        XCTAssertTrue(mdOutput.contains("> 一段引用"), mdOutput)
        XCTAssertTrue(mdOutput.contains("```swift\nlet x = a < b && c > d\n```"), mdOutput)
        XCTAssertTrue(mdOutput.contains("| 项目 | 说明 |\n| --- | --- |\n| A | a \\| b |"), mdOutput)
        XCTAssertTrue(mdOutput.contains("![图标](https://example.com/logo.png)"), mdOutput)
    }

    func testHTMLToMarkdownHandlesMessyBrowserHTML() throws {
        let jsContext = try loadPluginJS()
        func toMarkdown(_ rawHTML: String) -> String {
            jsContext.setObject(rawHTML, forKeyedSubscript: "sampleHTML" as NSString)
            let output = jsContext.evaluateScript("htmlToMarkdown(sampleHTML)")?.toString() ?? ""
            XCTAssertNil(jsContext.exception, "JS exception: \(jsContext.exception?.toString() ?? "")")
            return output
        }

        // Chrome fragment wrapper, head/style/script/svg noise, unclosed tags,
        // Google Docs font-weight:normal wrapper, inline style bold, '>' inside attribute,
        // whitespace inside <strong>, hidden element, stray closing tags, data URI image.
        let messyHTML = """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"><title>Ignored Title</title><style>p { color: red; }</style></head>
        <body><!--StartFragment-->
        <b id="docs-internal-guid-1" style="font-weight:normal;">
          <h2 title="a > b">节标题<a class="anchor" href="#sec"><svg><path d="M0 0"/></svg></a></h2>
          <p>第一段有<span style="font-weight: 700;"> 加粗文字 </span>和<em> 斜体 </em>，以及 a < b。
          <p>第二段带<custom-widget>自定义标签文字</custom-widget>和<span style="display:none">隐藏内容</span>。
          <ul>
            <li><input type="checkbox" checked>已完成任务
            <li><input type="checkbox">待办任务
          </ul>
          <script>alert("xss")</script>
          <img src="data:image/gif;base64,R0lGODlhAQABAAAAACw=" alt="">
          <a href="javascript:void(0)">安全纯文字</a>
        </b></div></span>
        <!--EndFragment--></body></html>
        """
        let mdOutput = toMarkdown(messyHTML)
        XCTAssertTrue(mdOutput.contains("## 节标题"), mdOutput)
        XCTAssertTrue(mdOutput.contains("第一段有 **加粗文字** 和 *斜体* ，以及 a < b。"), mdOutput)
        XCTAssertTrue(mdOutput.contains("第二段带自定义标签文字和。"), mdOutput)
        XCTAssertTrue(mdOutput.contains("- [x] 已完成任务"), mdOutput)
        XCTAssertTrue(mdOutput.contains("- [ ] 待办任务"), mdOutput)
        XCTAssertTrue(mdOutput.contains("安全纯文字"), mdOutput)
        XCTAssertFalse(mdOutput.contains("Ignored Title"), mdOutput)
        XCTAssertFalse(mdOutput.contains("color: red"), mdOutput)
        XCTAssertFalse(mdOutput.contains("alert"), mdOutput)
        XCTAssertFalse(mdOutput.contains("隐藏内容"), mdOutput)
        XCTAssertFalse(mdOutput.contains("data:image"), mdOutput)
        XCTAssertFalse(mdOutput.contains("javascript:"), mdOutput)
        // Must NOT wrap the entire Google Docs body in **...**
        XCTAssertFalse(mdOutput.hasPrefix("**"), mdOutput)
    }

    func testHTMLToPlainTextConversion() throws {
        let jsContext = try loadPluginJS()
        func toPlain(_ rawHTML: String) -> String {
            jsContext.setObject(rawHTML, forKeyedSubscript: "sampleHTML" as NSString)
            let output = jsContext.evaluateScript("htmlToPlainText(sampleHTML)")?.toString() ?? ""
            XCTAssertNil(jsContext.exception, "JS exception: \(jsContext.exception?.toString() ?? "")")
            return output
        }

        let sampleHTML = """
        <style>.x { display: block; }</style>
        <h2>公告</h2>
        <p>请访问<a href="https://example.com">官网</a>查看<strong>最新通知</strong> &amp; 详情。</p>
        <ul><li>第一项</li><li>第二项</li></ul>
        <table><tr><th>甲</th><th>乙</th></tr><tr><td>1</td><td>2</td></tr></table>
        """
        let plainOutput = toPlain(sampleHTML)
        XCTAssertEqual(plainOutput, "公告\n\n请访问官网查看最新通知 & 详情。\n\n- 第一项\n- 第二项\n\n甲\t乙\n1\t2")
    }

    func testMarkdownPluginTextResultKeepsRawMarks() {
        var action = PopBarActionConfig(title: "HTML 转 Markdown", iconSymbol: "doc.text", kind: .plugin)
        action.plugin = "dev.xueshi.markdown"
        action.pluginAction = "htmlToMarkdown"
        XCTAssertEqual(ResultForm(of: action, text: "# 标题\n\n**加粗**"), .plain)
    }
}
