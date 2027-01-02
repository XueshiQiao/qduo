import XCTest
import JavaScriptCore
import PluginModel

/// Tests for the built-in `dev.xueshi.text` plugin: recommendation rules and
/// actual transformations.
final class TextPluginTests: CatalogTestCase {

    private func runTextPlugin(_ functionName: String, inputText: String) throws -> String {
        let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let scriptPath = repoRoot.appendingPathComponent("plugins/builtin/dev.xueshi.text/main.js")
        let scriptSource = try String(contentsOf: scriptPath, encoding: .utf8)
        let jsContext = try XCTUnwrap(JSContext())
        jsContext.evaluateScript("var module = { exports: {} }")
        jsContext.evaluateScript(scriptSource)
        jsContext.setObject(inputText, forKeyedSubscript: "sampleInput" as NSString)
        let resultValue = jsContext.evaluateScript("\(functionName)(sampleInput)")
        XCTAssertNil(jsContext.exception, jsContext.exception?.toString() ?? "")
        return try XCTUnwrap(resultValue?.toString())
    }

    // MARK: - A04: English punctuation in Chinese text

    func testPunctuationRecommended() {
        let shouldRecommend = [
            "你好,世界.",
            "真的吗?",
            "他说:\"好\"",
            "他说:'好'",
            "太好了!",
            "第一;第二",
            "注意:明天放假",
            "测试(括号内容)",
            "你好, 世界",
            "Mac,很好用.",
            "价格是3.5元,便宜(真的)!",
            "他说:\"好\"!",
            "你好（测试）.",
            "他说：“好”!",
            "《三体》,很好看.",
            "网址:https://example.com",
        ]
        for sampleText in shouldRecommend {
            XCTAssertTrue(recommended(sampleText).contains("punctuation"),
                          "Expected punctuation for \(sampleText), got \(recommended(sampleText))")
        }
    }

    func testPunctuationNotRecommended() {
        let shouldNotRecommend = [
            // Required negative examples
            "3.14",
            "v1.2.3",
            "10:30",
            "看 a.txt",
            "https://example.com",
            "https://example.com/中文?a=1",
            "看 https://example.com/中文?a=1 吧",
            "print(\"你好\")",
            "const msg = \"你好,世界.\";",
            "{\"title\": \"你好,世界\"}",
            "def greet():\n    return \"你好,世界.\"",
            "1,200 元",
            "Hello, world.",
            "价格是3.5元",
            // Extra edge cases
            "报告.pdf",
            "下载 说明.txt",
            "1.第一项\n2.第二项",
            "时间是 10:30",
            "Don't 忘记 it's 很重要",
            "今天 (2027) 很好",
            "身高 5'10\" 的人",
            "今天很开心...",
            "好的，我看一下。",
            "点击 [文档](https://example.com/中文)",
            "使用 &amp;你好",
            "\"hello\" 忘记 \"world\"",
            "'hello' 忘记 'world'",
            "<p title=\"你好\">测试</p>",
            "金额 $1,234.56 元",
            "日本語,テスト",
        ]
        for sampleText in shouldNotRecommend {
            XCTAssertFalse(recommended(sampleText).contains("punctuation"),
                           "Did not expect punctuation for \(sampleText), got \(recommended(sampleText))")
        }
    }

    func testPunctuationConversion() throws {
        let conversionCases: [(String, String)] = [
            ("你好,世界.", "你好，世界。"),
            ("真的吗?", "真的吗？"),
            ("真的吗?!", "真的吗？！"),
            ("他说:\"好\"", "他说：“好”"),
            ("他说:'好'", "他说：‘好’"),
            ("他说:\"好\"!", "他说：“好”！"),
            ("测试(括号内容)", "测试（括号内容）"),
            ("外层(中间(内层))", "外层（中间（内层））"),
            ("价格是3.5元,便宜(真的)!", "价格是3.5元，便宜（真的）！"),
            ("时间: 10:30,看 a.txt 和报告.pdf,详见 https://example.com/a?x=1.",
             "时间： 10:30，看 a.txt 和报告.pdf，详见 https://example.com/a?x=1."),
            ("1.第一项,苹果(红)\n2.第二项,香蕉",
             "1.第一项，苹果（红）\n2.第二项，香蕉"),
            ("Don't 忘记 it's 很重要, \"hello\" 和 \"世界\".",
             "Don't 忘记 it's 很重要， \"hello\" 和 “世界”。"),
            ("1,200 元", "1,200 元"),
            ("看 a.txt", "看 a.txt"),
            ("Hello, world.", "Hello, world."),
            ("价格是3.5元", "价格是3.5元"),
            ("今天很开心...", "今天很开心..."),
            ("点击 [文档](https://example.com/中文),不错.",
             "点击 [文档](https://example.com/中文)，不错。"),
            ("网址:https://example.com/中文?a=1", "网址：https://example.com/中文?a=1"),
            ("使用 &amp;你好,行吗?", "使用 &amp;你好，行吗？"),
            ("“Hello,” he said.", "“Hello,” he said."),
            ("他说：“好”!", "他说：“好”！"),
        ]
        for (inputText, expectedOutput) in conversionCases {
            XCTAssertEqual(try runTextPlugin("toChinesePunctuation", inputText: inputText), expectedOutput, inputText)
        }
    }

    // MARK: - A05: Fullwidth letters and digits to halfwidth

    func testHalfwidthRecommended() {
        let shouldRecommend = [
            "ＡＢＣ１２３",
            "ａｂｃ",
            "２０２７年",
            "型号：ＡＢ１２",
            "价格：１００元，打９折！",
            "账号ｘｙ９９",
            "Ａ１",
        ]
        for sampleText in shouldRecommend {
            XCTAssertTrue(recommended(sampleText).contains("halfwidth"),
                          "Expected halfwidth for \(sampleText), got \(recommended(sampleText))")
        }
    }

    func testHalfwidthNotRecommended() {
        let shouldNotRecommend = [
            // Required negative examples
            "你好，世界。",
            "カタカナ",
            "Ａ",
            "选Ａ项",
            "第１章",
            // Extra edge cases
            "选项Ａ、选项Ｂ",
            "ａ，ｂ，ｃ",
            "ABC123",
            "（你好）！：；？",
            "カタカナ１つ",
            "价格　３元",
        ]
        for sampleText in shouldNotRecommend {
            XCTAssertFalse(recommended(sampleText).contains("halfwidth"),
                           "Did not expect halfwidth for \(sampleText), got \(recommended(sampleText))")
        }
    }

    func testHalfwidthConversion() throws {
        let conversionCases: [(String, String)] = [
            ("ＡＢＣ１２３", "ABC123"),
            ("ａｂｃｘｙｚ０９", "abcxyz09"),
            ("型号：ＡＢ１２（测试）！", "型号：AB12（测试）！"),
            ("价格：１００元，打９折！", "价格：100元，打9折！"),
            ("カタカナＡＢ１２", "カタカナAB12"),
            ("你好，世界。", "你好，世界。"),
            ("カタカナ", "カタカナ"),
            ("全角空格　ＡＢ", "全角空格　AB"),
        ]
        for (inputText, expectedOutput) in conversionCases {
            XCTAssertEqual(try runTextPlugin("toHalfwidthAlphanumeric", inputText: inputText), expectedOutput, inputText)
        }
    }
}
