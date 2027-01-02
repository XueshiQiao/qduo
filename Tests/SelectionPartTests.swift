import XCTest
import PluginModel
import Conditions

/// The step between the selection and an action: finding the one part the
/// action takes. The same for what is shown, what is recommended and what runs.
final class SelectionPartTests: XCTestCase {

    private func part(_ taken: TakenPart, _ text: String) -> String? { PartFinder.part(taken, in: text)?.text }
    private func address(_ text: String) -> String? { part(.kind(.url), text) }

    // MARK: Finding

    func testAnAddressAmongWords() {
        for (text, wanted) in [
            ("看看这个 https://example.com 不错", "https://example.com"), ("（https://example.com/a_(b)）里有", "https://example.com/a_(b)"),
            ("[文字](https://example.com/a)", "https://example.com/a"), ("git clone https://github.com/apple/swift.git", "https://github.com/apple/swift.git"),
            ("去 example.com 看看", "example.com"), ("www.example.com/a 打不开", "www.example.com/a"), ("见 https://example.com/a。", "https://example.com/a"),
            ("https://v.example.com/iRabc12/ 复制此链接，打开看", "https://v.example.com/iRabc12/"),
            ("https://example.com/a\nhttps://example.com/a", "https://example.com/a"),
        ] { XCTAssertEqual(address(text), wanted, text) }
    }

    /// The system's detector goes on into the Chinese behind an address.
    func testAnAddressEndsWhereChineseBegins() {
        for (text, wanted) in [
            ("看看https://example.com不错", "https://example.com"), ("链接：https://example.com/abc复制打开", "https://example.com/abc"),
            ("看example.com/abc吧", "example.com/abc"), ("이 https://example.com/a한국어", "https://example.com/a"), ("https://example.com/abc，你看看", "https://example.com/abc"),
            // These belong to the address.
            ("见 https://zh.wikipedia.org/wiki/苹果公司 的介绍", "https://zh.wikipedia.org/wiki/苹果公司"),
            ("https://example.com/?q=中文&x=1 的结果", "https://example.com/?q=中文&x=1"), ("https://中文.com/a 看", "https://中文.com/a"),
        ] { XCTAssertEqual(address(text), wanted, text) }
    }

    func testWhatOnlyLooksLikeAnAddressAmongWords() {
        for text in ["ASP.NET 教程", "item.id 是空的", "看 README.md 和 main.py", "写信到 someone@example.com", "今天开会", "", "https://a@example.com 点这里"] {
            XCTAssertNil(address(text), text)
        }
    }

    /// Which of several is meant is not ours to say, and one alone is the
    /// selection itself.
    func testNoneWithSeveralAndNoneWhenItIsOne() {
        XCTAssertNil(address("https://example.com/a 和 https://example.com/b"))
        XCTAssertNil(address("https://example.com/a"))
        XCTAssertNil(address(" “https://example.com/a”。\n"))
        for alone in ["https://zh.wikipedia.org/wiki/2026年苹果公司", "https://zh.wikipedia.org/wiki/我，机器人", "https://example.com/{id}", "localhost:3000/a"] {
            XCTAssertNil(address(alone), "alone, all of it is the address: \(alone)")
        }
    }

    func testTheOtherKinds() {
        XCTAssertEqual(part(.kind(.email), "联系someone@example.com谢谢"), "someone@example.com")
        XCTAssertEqual(part(.kind(.email), "写给 mailto:someone@example.com 就行"), "someone@example.com")
        XCTAssertNil(part(.kind(.email), "https://example.com 里有"))
        XCTAssertEqual(part(.kind(.phone), "电话 138 0013 8000 找我"), "138 0013 8000")
        XCTAssertEqual(part(.kind(.date), "交货 2027-03-05 之前"), "2027-03-05")
        XCTAssertEqual(part(.kind(.address), "Meet at 1 Infinite Loop, Cupertino, CA 95014 tomorrow"), "1 Infinite Loop, Cupertino, CA 95014")
        XCTAssertNil(part(.kind(.code), "x let a = 1;"), "cannot be taken")
    }

    func testJSONAmongWords() {
        for (text, wanted) in [
            (#"接口返回 {"code": 0, "data": [1]} 就对了"#, #"{"code": 0, "data": [1]}"#),
            (#"2026-12-17 10:00:00 [INFO] [worker-1] resp={"id":1,"user":{"name":"a }"}} cost=12ms"#, #"{"id":1,"user":{"name":"a }"}}"#),
            (#"结果：[{"a":1},{"a":2}]。"#, #"[{"a":1},{"a":2}]"#), (#"it's {"a":"\"}","b":2} here"#, #"{"a":"\"}","b":2}"#),
            ("body:\n{\n  \"a\": 1,\n  \"b\": \"中文😀\"\n}\nend", "{\n  \"a\": 1,\n  \"b\": \"中文😀\"\n}"),
            (#"{"a":1,"b":2} trailing"#, #"{"a":1,"b":2}"#), (#"{not json {"a":1,"b":2}"#, #"{"a":1,"b":2}"#),
        ] { XCTAssertEqual(part(.kind(.json), text), wanted, text) }
        for text in [#"{"a":1,"b":2}"#, "see [1] and [2, 3]", "if a { b() }", #"let names = ["a", "b"]"#, #"传 {"id": 5} 就行"#, "{'a': 1, 'b': 2} 这样", "[[1,2],[3,4]] 矩阵",
                     #"{"a":1,"b":2} 和 {"a":1,"b":3}"#, #"{"a":1,"b":{"c": 断了"#, "没有", "{", "a ["] {
            XCTAssertNil(part(.kind(.json), text), text)
        }
        let started = ProcessInfo.processInfo.systemUptime
        XCTAssertNil(part(.kind(.json), String(repeating: "{\"", count: 40_000)))
        XCTAssertNil(part(.kind(.json), String(repeating: "[[", count: 40_000)))
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - started, 1)
    }

    /// A file that is there, with the line behind it.
    func testAPathAmongWords() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("part-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.path + "/main.swift", other = folder.path + "/my notes.txt"
        for path in [file, other] { try Data("x".utf8).write(to: URL(fileURLWithPath: path)) }
        func found(_ text: String) -> String? { part(.kind(.path), text) }
        for (text, wanted) in [
            ("看看 \(file) 这个文件", file), ("在\(file)里", file), ("\(file) 打不开", file), ("\(file):12:5: error: x", file + ":12:5"), ("at \(file):12", file + ":12"),
            ("\(file):12:30:01 started", file), ("Saved to \(other) just now", other), ("cat \(file) > /dev/null", file), ("│ \(file)   │\n第二行", file),
            ("/bin/rm \(file)", file), ("\(file)\n\(file)", file), ("open \(other.replacingOccurrences(of: " ", with: "\\ "))", other.replacingOccurrences(of: " ", with: "\\ ")),
        ] { XCTAssertEqual(found(text), wanted, text) }
        for text in [file, "“\(file)”", file + ":12", "\(file) \(other)", "#!/bin/bash\nls", "#!/usr/bin/env python3", "GET /users 200", "see /no/such/file", "and/or", "echo x > /dev/null",
                     "/home/me/app.log 里有", "/net/server/a 里有", "没有路径", "", "/Users/me/Code/\nREADME.md"] {
            XCTAssertNil(found(text), text)
        }
        // Broken by a terminal: the two lines are one path, and not one part.
        let middle = folder.path.index(folder.path.endIndex, offsetBy: -4)
        XCTAssertNil(found("│ \(folder.path[..<middle]) │\n│ \(folder.path[middle...])/main.swift │"))
        XCTAssertEqual(PartFinder.part(.kind(.path), in: "a \(file) b \n c")?.replaced(by: "X"), "a X b \n c")
        XCTAssertTrue(PartFinder.asksDisk(.kind(.path)))
        XCTAssertFalse(PartFinder.asksDisk(.kind(.url)) || PartFinder.asksDisk(nil))
    }

    func testAPatternAndItsGroup() {
        XCTAssertEqual(part(.pattern(#"#\d+"#, caseInsensitive: false), "fixed in #42, thanks"), "#42")
        XCTAssertEqual(part(.pattern(#"pr (\d+)"#, caseInsensitive: true), "see PR 1234 please"), "1234")
        XCTAssertNil(part(.pattern(#"pr (\d+)"#, caseInsensitive: false), "see PR 1234 please"))
        XCTAssertNil(part(.pattern(#"#\d+"#, caseInsensitive: false), "#1 and #2"))
        XCTAssertNil(part(.pattern(#"#\d+"#, caseInsensitive: false), " #42 "))
        XCTAssertNil(part(.pattern("(", caseInsensitive: false), "a (b"))
        XCTAssertNil(part(.pattern("x*", caseInsensitive: false), "abc"), "nothing, found everywhere")
        let started = ProcessInfo.processInfo.systemUptime
        XCTAssertNil(part(.pattern("(a+)+$", caseInsensitive: false), String(repeating: "a", count: 60) + "b"))
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - started, 1)
    }

    func testAResultTakesThePlaceOfThePart() {
        let found = PartFinder.part(.kind(.url), in: "看 https://example.com/a 吧\n第二行")
        XCTAssertEqual(found?.replaced(by: "这里"), "看 这里 吧\n第二行")
    }

    // MARK: Parcels and flights

    private let parcels = DefaultActions.openURL("快递", "shippingbox", "https://www.kuaidi100.com/chaxun?nu={text}")
    private let flights = DefaultActions.openURL("航班", "airplane", "https://www.flightaware.com/live/flight/{text}")
    private let opening = DefaultActions.openURL("打开", "link", "{text}")

    private func given(_ action: PopBarActionConfig, _ text: String) -> String? { BuiltinSuggest.takes(action).flatMap { part($0, text) } }

    func testParcels() {
        for (text, wanted) in [
            ("您的快递 SF1234567890123 已发出", "SF1234567890123"), ("单号：YT1234567890123，请查收", "YT1234567890123"),
            ("【驿站】您的中通包裹 773012345678901 已到，凭 1-2-3003 取件", "773012345678901"), ("快递单号:773012345678", "773012345678"),
            ("Your package 773012345678 has shipped", "773012345678"), ("运单号 1Z999AA10123456784 派送中", "1Z999AA10123456784"),
        ] { XCTAssertEqual(given(parcels, text), wanted, text) }
        for text in ["订单号：773012345678901", "时间戳 1767225600000", "快递电话 13800138000", "快递 SF1234567890123 和 SF1234567890124", "转账 773012345678 元", "您的快递已发出"] {
            XCTAssertNil(given(parcels, text), text)
        }
    }

    func testFlights() {
        for (text, wanted) in [
            ("您乘坐的 CA1234 次航班延误", "CA1234"), ("航班 MU 5101 已起飞", "MU 5101"), ("My flight is UA857, see you", "UA857"), ("Flight BA 039 to London", "BA 039"),
        ] { XCTAssertEqual(given(flights, text), wanted, text) }
        for text in ["请看 PR 1234", "CI 2027 路线图", "HD 1080 屏幕", "航班 CA1234 转 CA1235", "FM 1017 频道", "the flight was good"] {
            XCTAssertNil(given(flights, text), text)
        }
    }

    // MARK: What is recommended and shown

    private func recommended(_ text: String, _ actions: [PopBarActionConfig], manifests: [String: PluginManifest] = [:]) -> [SuggestCandidate] {
        let clock = { ProcessInfo.processInfo.systemUptime }
        let evaluator = ConditionEvaluator(now: clock, regex: TimedRegexMatcher(now: clock, onFirstTimeout: { _ in }))
        let facts = AppSelectionFacts(text: text, appBundleID: nil, linkHint: false)
        let offered = WhenFilter.filter(actions, manifests: manifests, facts: facts, evaluator: evaluator, runner: { _ in nil }, deadline: clock() + 2)
        return SuggestRing.candidates(in: [], offered: offered, manifests: manifests, languages: ["zh-Hans"], facts: facts,
                                      evaluator: evaluator, deadline: clock() + 2).filter { $0.verdict == .fits }
    }

    func testAnActionIsRecommendedForItsPart() {
        let all = [parcels, flights, opening]
        XCTAssertEqual(recommended("看看这个 https://example.com 不错", all).map(\.action.title), ["打开"])
        XCTAssertEqual(recommended("您的快递 SF1234567890123 已发出", all).map(\.action.title), ["快递"])
        XCTAssertEqual(recommended("您乘坐的 CA1234 次航班延误", all).map(\.action.title), ["航班"])
        XCTAssertEqual(recommended("https://example.com/a 和 https://example.com/b", all).map(\.action.title), [])
        XCTAssertTrue(recommended("看看这个 https://example.com 不错", all)[0].isSpecific)
        // Alone, as before.
        XCTAssertEqual(recommended("https://example.com", all).map(\.action.title), ["打开"])
        XCTAssertEqual(recommended("SF1234567890123", all).map(\.action.title), ["快递"])
    }

    /// How much is around the part counts, not how long the part is.
    func testALongPartWithLittleAroundIt() {
        let pretty = DefaultActions.transform("JSON", "x", .jsonPretty), address = "https://example.com/a?token=" + String(repeating: "a1", count: 300)
        let answer = "{\"items\": [" + (1...60).map { "{\"id\": \($0), \"name\": \"第 \($0) 个\"}" }.joined(separator: ", ") + "]}"
        XCTAssertEqual(recommended("看看这个 \(address) 不错", [opening, pretty]).map(\.action.title), ["打开"])
        XCTAssertEqual(recommended("2026-12-17 INFO resp=\(answer) cost=12ms", [opening, pretty]).map(\.action.title), ["JSON"])
        let words = String(repeating: "这是一篇文章里的一句话。", count: 20)
        XCTAssertEqual(recommended(words + address, [opening, pretty]), [])
        XCTAssertEqual(recommended(words + answer, [opening, pretty]), [])
    }

    func testWhichOfQDuosOwnActionsTakeAPart() {
        let quickLook = PopBarActionConfig(title: "x", iconSymbol: "x", kind: .quickLook), preview = PopBarActionConfig(title: "预览", iconSymbol: "x", kind: .webPreview)
        XCTAssertEqual(BuiltinSuggest.takes(quickLook), .kind(.path))
        XCTAssertEqual(BuiltinSuggest.takes(DefaultActions.openURL("x", "x", "mailto:{text}?subject=a")), .kind(.email))
        XCTAssertNil(BuiltinSuggest.takes(DefaultActions.openURL("x", "x", "mailto:?body={text}")), "sends the text itself")
        XCTAssertNil(BuiltinSuggest.takes(DefaultActions.transform("x", "x", .uppercase)))
        XCTAssertNil(BuiltinSuggest.takes(PopBarActionConfig(title: "x", iconSymbol: "x", kind: .qrCode)), "the user has not decided (2027-01-02)")
        let mail = DefaultActions.openURL("写信", "x", "mailto:{text}"), pretty = DefaultActions.transform("JSON", "x", .jsonPretty), minify = DefaultActions.transform("压缩", "x", .jsonMinify)
        XCTAssertEqual(recommended("联系 someone@example.com 谢谢", [mail, preview]).map(\.action.title), ["写信"])
        XCTAssertEqual(recommended("看看https://example.com不错", [mail, preview]).map(\.action.title), ["预览"])
        XCTAssertEqual(recommended(#"返回 {"a":1,"b":2} 了"#, [pretty, minify]).map(\.action.title), ["JSON"], "on one line already")
        XCTAssertEqual(recommended("返回 {\"a\":1,\n\"b\":2} 了", [pretty, minify]).map(\.action.title), ["JSON", "压缩"])
    }

    func testNotInALongText() {
        let words = String(repeating: "这是一篇文章里的一句话。", count: 20)
        XCTAssertEqual(recommended(words + "https://example.com/a", [opening]), [])
        XCTAssertEqual(given(opening, words + "https://example.com/a"), "https://example.com/a", "a click on it still finds the address")
        XCTAssertNil(given(opening, String(repeating: "字", count: PartFinder.longestSearched) + " https://example.com/a"))
    }

    /// An action's own word comes first, and "selection" takes the part away.
    func testTheActionSaysItself() throws {
        var own = opening
        own.takes = "selection"
        XCTAssertNil(BuiltinSuggest.takes(own))
        XCTAssertEqual(recommended("看看这个 https://example.com 不错", [own]), [])
        own = DefaultActions.openURL("工单", "ticket", "https://example.com/browse/{text}")
        XCTAssertNil(BuiltinSuggest.takes(own))
        own.takes = .object(["regex": .string(#"\b[A-Z]{2,5}-\d+\b"#)])
        own.suggest = ActionSuggest(text: "工单号", rule: .object(["regex": .string(#"^[A-Z]{2,5}-\d+$"#)]), source: .user).json
        XCTAssertEqual(recommended("麻烦看下 ABC-123，谢谢", [own]).map(\.action.title), ["工单"])
        let back = try JSONDecoder().decode(PopBarActionConfig.self, from: JSONEncoder().encode(own))
        XCTAssertEqual(back, own)
        XCTAssertEqual(back.takes, own.takes)
    }

    /// The same key in a plugin's manifest, for its `when` as well.
    func testAPluginSaysSoInItsManifest() throws {
        let json = #"""
        { "id": "com.example.time", "name": "Time", "version": "1.0.0", "runtime": "js", "main": "main.js", "apiVersion": 1,
          "actions": [{ "id": "go", "title": "Time", "takes": { "regex": "(?<!\\d)1\\d{9}(?!\\d)" },
                        "when": { "regex": "^\\s*1\\d{9}\\s*$" }, "suggest": { "text": "时间戳", "rule": { "regex": "^\\s*1\\d{9}\\s*$" } } },
                      { "id": "page", "title": "Page", "takes": "url", "when": { "is": "url" },
                        "suggest": { "text": "仓库", "rule": { "is": "url", "regex": "^https://github\\.com/" } } }] }
        """#
        let reader = try ManifestReader(qduoVersion: XCTUnwrap(SemanticVersion("99.0.0")), ownURLSchemes: [])
        let manifest = try XCTUnwrap(reader.read(Data(json.utf8)).manifest)
        func action(_ name: String) -> PopBarActionConfig {
            var action = PopBarActionConfig(title: name, iconSymbol: "x", kind: .plugin)
            action.plugin = "com.example.time"
            action.pluginAction = name
            return action
        }
        let manifests = ["com.example.time": manifest], all = [action("go"), action("page")]
        XCTAssertEqual(recommended("created at 1767225600 by me", all, manifests: manifests).map(\.action.title), ["go"])
        XCTAssertEqual(recommended("created by me", all, manifests: manifests), [])
        // A kind says what to look for; the plugin's rule is asked about it.
        XCTAssertEqual(recommended("仓库在 https://github.com/apple/swift 这里", all, manifests: manifests).map(\.action.title), ["page"])
        XCTAssertEqual(recommended("官网是 https://example.com 这里", all, manifests: manifests), [])
    }

    func testTheReasonNamesThePart() {
        let reason = recommended("您的快递 SF1234567890123 已发出", [parcels]).first?.reason
        XCTAssertEqual(reason, String(format: L("suggest.why.part"), "SF1234567890123"))
        XCTAssertEqual("abcdefghijklmnop".shortened(to: 9), "abcdef…op")
        XCTAssertEqual("abc".shortened(to: 9), "abc")
    }

    /// A plugin gets the same addresses the recommendations are about.
    func testPluginsGetAddressesCutTheSameWay() {
        XCTAssertEqual(PluginContextFacts.webAddresses(in: "看看https://example.com不错", linked: []), ["https://example.com"])
    }
}
