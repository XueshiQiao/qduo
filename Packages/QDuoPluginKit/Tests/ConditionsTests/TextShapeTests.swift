import XCTest
import PluginModel
@testable import Conditions

final class TextShapeTests: XCTestCase {

    private func check(_ kind: TextKind, yes: [String], no: [String], file: StaticString = #filePath, line: UInt = #line) {
        for text in yes { XCTAssertEqual(TextShape.isWhole(kind, text), true, "should be \(kind): \(text)", file: file, line: line) }
        for text in no { XCTAssertEqual(TextShape.isWhole(kind, text), false, "should not be \(kind): \(text)", file: file, line: line) }
    }

    func testMath() {
        check(.math, yes: [
            "1+1", "(12+3)*4", "(12+3)*4=", "12 × 8", "３６÷４", "100-37", "3 - 5", "2^10", "2**8", "1,299*3", "100*15%", "50%*80",
            "sqrt(16)+2", "max(3, 5)", "√2", "π*3^2", "-5 + 3", "12*3=36", "2 * pi * 5", "1 + 2\n3 * 4", "5!/3", "((1+2)*3)/4",
            "¥399 + ¥58 + ¥12.5", "$5*3", "1_000_000 / 86_400",
        ], no: [
            "", "   ", "12", "1,234.5", "-5", "+5", "50%", "100!", "π", "¥2,399.00", "$5", "2π", "1-2", "10-20", "2020-2026", "2026-12-31", "2026/12/31", "12/31/2026",
            "3.14.2", "1.2.3-4", "24/7", "3/4", "138-1234-5678", "+86 10 1234 5678", "555 123 4567", "12-34-56", "a/b", "C++", "x+1=2",
            "10:30-11:00", "1-2 周", "…", "()", "1+1 apples", "第 3+1 章", String(repeating: "1+", count: 300) + "1",
        ])
    }

    func testJSON() {
        check(.json, yes: [
            #"{"a":1}"#, "  {\"a\": [1, 2]}\n", #"[{"id":1},{"id":2}]"#, #"["a"]"#, "[1, 2, 3, 4]", "{\n  \"名字\": \"值\"\n}", "[[1], [2]]",
        ], no: [
            "", "{}", "[]", "[1]", "[3, 4]", "[null]", "{name}", "{'a': 1}", #"{"a":1"#, "[1] 参考文献", "123", #""text""#,
            "{" + String(repeating: " ", count: TextShape.maxJSONCharacters) + "}",
        ])
    }

    func testCode() {
        check(.code, yes: [
            "func greet(_ name: String) -> String {\n    return \"Hello, \\(name)\"\n}",
            "def add(a, b):\n    return a + b",
            "const total = items.reduce((sum, item) => sum + item.price, 0);",
            "let count = 3", "import SwiftUI", "from pathlib import Path", "#include <stdio.h>",
            "print(\"hello\")", "console.log(user.name)", "x = foo(1)", "totals = {k: sum(v) for k, v in items.items()}", "xs[0] = [a, b]",
            "services:\n  web:\n    image: nginx:1.27\n    ports:\n      - \"8080:80\"", #"^(\d{4})-(0[1-9]|1[0-2])$"#, "echo ${HOME}/bin", "`${a} and ${b}`", "for (int i = 0; i < n; i++) {",
            "if err != nil {\n\treturn err\n}", "SELECT id, name FROM users WHERE age > 18", "select * from orders",
            "UPDATE users SET name = 'x' WHERE id = 1", "CREATE TABLE t (id INT);",
            ".card {\n  color: red;\n  padding: 8px;\n}", "<div class=\"card\">\n  <p>Hi</p>\n</div>", "<br/>",
            "git commit -m \"fix\"", "git status", "npm install", "brew install xcodegen", "ls -la ~/Downloads", "cd /usr/local",
            "find . -name '*.swift'", "go build ./...", "make test", "cat notes.txt | grep todo", "swift build", "$ echo hi", "#!/usr/bin/env python3",
            "struct Point: Codable {\n    // 横坐标\n    var x: Int\n    var y: Int\n}",
            "docker run --rm \\\n  -p 80:80 \\\n  nginx", "version: 2\njobs:\n  - name: build\n    run: make && make test",
            "class Cat(Animal):\n    def speak(self):\n        return 'meow'",
        ], no: [
            "", "print", "C++", "hello", "{name}", "a/b", "1+1", "Hello, world!", "我们明天再说", "function", "return",
            "git is a tool that helps you track changes.", "make sense of it", "find the answer", "go home", "cat food", "open the door",
            "I think we should import this from the other team.", "Let me know if it works (or not).", "if you can, call me",
            #"{"a": 1}"#, "# 标题\n\n一段正文，讲的是别的事情。", "- 买牛奶\n- 取快递", "第一行\n第二行\n第三行",
            "The function returns a value.\nIt is called once.\nThen it stops.", "// 只有一行注释", "时间：下午三点\n地点：会议室",
            "${userId}", "Name: Sam\nCity: Oslo\nAge: 30", "- one\n- two\n- three", #"C:\docs\notes"#,
            "Dear all,\n\nThe meeting is at 3.\n\nBest,\nSam",
        ])
    }

    func testContains() {
        XCTAssertEqual(TextShape.contains(.math, "总价\n12*3\n谢谢"), true)
        XCTAssertEqual(TextShape.contains(.math, "12*3"), true)
        XCTAssertEqual(TextShape.contains(.math, "总价 12*3"), false)
        XCTAssertEqual(TextShape.contains(.json, "返回：\n\n{\"a\": 1}\n\n就这样"), true)
        XCTAssertEqual(TextShape.contains(.code, "试试这个：\n\ngit status\n\n然后告诉我"), true)
        XCTAssertEqual(TextShape.contains(.code, "没有代码"), false)
    }

    func testTheOtherKindsAreNotToldByShape() {
        for kind in TextKind.allCases where ![.math, .json, .code].contains(kind) {
            XCTAssertNil(TextShape.isWhole(kind, "x"))
            XCTAssertNil(TextShape.contains(kind, "x"))
        }
    }

    /// A popup must not wait for these, whatever was selected.
    func testLongTextsAreQuick() {
        let prose = String(repeating: "This is a long line of prose about the weather, and it goes on. ", count: 2_000)
        let oneWord = String(repeating: "a", count: 200_000)
        let brackets = String(repeating: "(", count: 50_000)
        for text in [prose, oneWord, brackets, prose.replacingOccurrences(of: ". ", with: ".\n")] {
            let started = ProcessInfo.processInfo.systemUptime
            for kind in [TextKind.math, .json, .code] { XCTAssertEqual(TextShape.isWhole(kind, text), false) }
            XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - started, 0.25)
        }
    }

    func testEditable() {
        let (parsed, issues) = ConditionParser(allowJS: false).parse(["editable": true], path: "when")
        XCTAssertEqual(parsed, .editable(true))
        XCTAssertEqual(issues, [])
        XCTAssertEqual(ConditionParser(allowJS: false).parse(["editable": "yes"], path: "when").1,
                       [ValidationIssue(.error, "when.editable", .wrongType, ["boolean", "string"])])
        let facts = FakeFacts()
        let evaluator = ConditionEvaluator(now: { 0 }, regex: FakeRegex())
        func answer(_ wanted: Bool) -> Tri { evaluator.evaluate(.editable(wanted), facts: facts, js: nil, deadline: 1) }
        facts.isEditable = true
        XCTAssertEqual(answer(true), .yes)
        XCTAssertEqual(answer(false), .no)
        facts.isEditable = nil
        XCTAssertEqual(answer(true), .unknown(.unavailable))
        XCTAssertEqual(Condition.editable(true).jsFunctionNames, [])
    }
}
