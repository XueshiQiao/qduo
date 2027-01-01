import XCTest
import PluginModel
@testable import PluginProtocol

final class QDuoToPluginMessageTests: XCTestCase {

    func testInitializeRoundTrip() throws {
        let p = InitializeParams(apiVersion: 1, qduoVersion: "26.12.40", locale: "zh-Hans",
                                 pluginID: PluginID(unchecked: "com.example.a"), pluginVersion: "1.0.0",
                                 grants: Permissions(network: NetworkAllowlist(patterns: [.exact(host: "a.com", port: nil)]), ai: true),
                                 preferences: ["formality": "more"], source: "module.exports = {}")
        XCTAssertEqual(try InitializeParams.parse(p.json).get(), p)
        var noSource = p
        noSource.source = nil
        XCTAssertNil(noSource.json.objectValue?["source"])
        XCTAssertEqual(try InitializeParams.parse(noSource.json).get(), noSource)
    }

    func testInitializeParseErrors() {
        XCTAssertEqual(InitializeParams.parse(nil).failure?.code, -32602)
        XCTAssertEqual(InitializeParams.parse(["apiVersion": 1]).failure?.code, -32602)
    }

    func testInitializeResult() throws {
        let r = InitializeResult(apiVersion: 1, actions: ["translate"], translators: ["deepl"])
        XCTAssertEqual(try InitializeResult.parse(r.json).get(), r)
        XCTAssertNil(r.json.objectValue?["loadWarnings"])
        let w = InitializeResult(apiVersion: 1, actions: ["a"], translators: [], loadWarnings: ["fetch at load time"])
        XCTAssertEqual(try InitializeResult.parse(w.json).get(), w)
        // Missing lists are empty, not errors (a plugin with only actions).
        XCTAssertEqual(try InitializeResult.parse(["apiVersion": 1, "exports": ["actions": ["a"]]]).get(),
                       InitializeResult(apiVersion: 1, actions: ["a"], translators: []))
        XCTAssertEqual(InitializeResult.parse(["exports": [:]]).failure?.code, -32602)       // no apiVersion
        XCTAssertEqual(InitializeResult.parse(["apiVersion": 1, "exports": ["actions": [1]]]).failure?.code, -32602)
        XCTAssertEqual(InitializeResult.parse("x").failure?.code, -32602)
    }

    func testActionRun() throws {
        var ctx = PluginContext(text: "hi", trigger: .button, locale: "en")
        ctx.app = .init(bundleID: "a.b", name: "B", windowTitle: nil)
        let p = ActionRunParams(call: CallID("c1"), action: "go", context: ctx, data: ["page": 2])
        let back = try ActionRunParams.parse(p.json).get()
        XCTAssertEqual(back.call, CallID("c1"))
        XCTAssertEqual(back.action, "go")
        XCTAssertEqual(back.context, ctx.json)
        XCTAssertEqual(back.data, ["page": 2])
        let noData = ActionRunParams(call: CallID("c2"), action: "go", context: ctx, data: nil)
        XCTAssertNil(noData.json.objectValue?["data"])
        XCTAssertEqual(ActionRunParams.parse(["call": "c"]).failure?.code, -32602)
    }

    func testTranslate() throws {
        let p = TranslateParams(call: CallID("c"), translator: "deepl", text: "hello", from: nil, to: "zh")
        XCTAssertEqual(p.json.objectValue?["from"], .null)
        XCTAssertEqual(try TranslateParams.parse(p.json).get(), p)
        let q = TranslateParams(call: CallID("c"), translator: "deepl", text: "hello", from: "en", to: "zh-TW")
        XCTAssertEqual(try TranslateParams.parse(q.json).get(), q)
        XCTAssertEqual(TranslateParams.parse(["call": "c", "translator": "t", "text": "x"]).failure?.code, -32602)
    }

    func testCallResult() throws {
        XCTAssertEqual(try CallResult.parse(nil).get(), .nothing)
        XCTAssertEqual(try CallResult.parse(["type": "text", "text": "a"]).get(), .text("a"))
        XCTAssertEqual(try CallResult.parse(["type": "markdown", "text": "**a**"]).get(), .markdown("**a**"))
        XCTAssertEqual(try CallResult.parse(["type": "keep"]).get(), .keep)
        let png = pngHeader(10, 10).base64EncodedString()
        XCTAssertEqual(try CallResult.parse(["type": "image", "data": .string(png), "mime": "image/png", "alt": "chart"]).get(),
                       .image(base64: png, mime: "image/png", alt: "chart"))
        for r: CallResult in [.nothing, .text("x"), .markdown("y"), .keep, .image(base64: png, mime: "image/png", alt: "a")] {
            XCTAssertEqual(try CallResult.parse(r.json).get(), r)
        }
    }

    func testCallResultProblems() {
        XCTAssertEqual(CallResult.parse("just a string").failure, .wrongType("result"))
        XCTAssertEqual(CallResult.parse(["text": "a"]).failure, .missingField("type"))
        XCTAssertEqual(CallResult.parse(["type": "html", "text": "a"]).failure, .unknownType("html"))
        XCTAssertEqual(CallResult.parse(["type": "text"]).failure, .missingField("text"))
        XCTAssertEqual(CallResult.parse(["type": "text", "text": 3]).failure, .wrongType("text"))
        XCTAssertEqual(CallResult.parse(["type": "image", "data": "x", "mime": "image/gif"]).failure, .unsupportedImageType("image/gif"))
        let huge = String(repeating: "A", count: (PluginLimits.maxImageResultBytes / 3 + 1) * 4 + 8)
        XCTAssertEqual(CallResult.parse(["type": "image", "data": .string(huge), "mime": "image/png"]).failure,
                       .imageTooLarge(bytes: huge.count / 4 * 3))
    }

    func pngHeader(_ w: UInt32, _ h: UInt32) -> Data {
        var d = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52])
        d += withUnsafeBytes(of: w.bigEndian) { Data($0) }
        d += withUnsafeBytes(of: h.bigEndian) { Data($0) }
        return d + Data([8, 6, 0, 0, 0, 0, 0, 0, 0])
    }

    func testImageChecksUseTheHeader() {
        let ok = pngHeader(800, 600).base64EncodedString()
        XCTAssertEqual(try CallResult.parse(["type": "image", "data": .string(ok), "mime": "image/png"]).get(),
                       .image(base64: ok, mime: "image/png", alt: nil))
        let huge = pngHeader(5000, 10).base64EncodedString()
        XCTAssertEqual(CallResult.parse(["type": "image", "data": .string(huge), "mime": "image/png"]).failure,
                       .imageDimensionsTooLarge(width: 5000, height: 10))
        XCTAssertEqual(CallResult.parse(["type": "image", "data": "not base64!", "mime": "image/png"]).failure, .imageUnreadable)
        XCTAssertEqual(CallResult.parse(["type": "image", "data": .string(ok), "mime": "image/jpeg"]).failure, .imageUnreadable,
                       "the bytes must be what mime says")
    }

    func testAIDelta() throws {
        let d = AIDelta(request: .number(4), text: "abc")
        XCTAssertNil(d.json.objectValue?["reset"])
        XCTAssertEqual(try AIDelta.parse(d.json).get(), d)
        let r = AIDelta(request: .string("s"), text: "new", reset: true)
        XCTAssertEqual(r.json.objectValue?["reset"], true)
        XCTAssertEqual(try AIDelta.parse(r.json).get(), r)
        XCTAssertEqual(AIDelta.parse(["text": "x"]).failure?.code, -32602)
    }

    func testDeltaTracker() {
        var t = DeltaTracker()
        XCTAssertEqual(t.delta(forCumulative: "Hel").delta, "Hel")
        XCTAssertEqual(t.delta(forCumulative: "Hello").delta, "lo")
        XCTAssertEqual(t.delta(forCumulative: "Hello").delta, "")
        let rewritten = t.delta(forCumulative: "Hi there")
        XCTAssertEqual(rewritten.delta, "Hi there")
        XCTAssertTrue(rewritten.restarted)
        XCTAssertEqual(t.delta(forCumulative: "Hi there!").delta, "!")
        XCTAssertFalse(t.delta(forCumulative: "Hi there!!").restarted)
    }

    /// Streams extend the last character all the time; that is a continuation.
    func testExtendingTheLastCharacterIsNotARewrite() {
        let cases: [(String, String, String)] = [
            ("a👍", "a👍🏽", "🏽"),                 // skin-tone modifier
            ("กร", "กรุ", "\u{0E38}"),           // Thai vowel sign
            ("cafe", "cafe\u{0301}", "\u{0301}"), // combining accent
            ("🇨", "🇨🇳", "🇳"),                    // second half of a flag
            ("a\r", "a\r\n", "\n"),             // CR then LF
        ]
        for (first, second, expected) in cases {
            var t = DeltaTracker()
            _ = t.delta(forCumulative: first)
            let d = t.delta(forCumulative: second)
            XCTAssertFalse(d.restarted, "\(first) → \(second)")
            XCTAssertEqual(d.delta.unicodeScalars.map(\.value), expected.unicodeScalars.map(\.value))
        }
    }
}

final class PluginRequestTests: XCTestCase {

    private func parse(_ method: String, _ params: JSONValue?) -> PluginRequest? {
        try? PluginRequest.parse(method: method, params: params).get()
    }

    private func error(_ method: String, _ params: JSONValue?) -> RPCError? {
        PluginRequest.parse(method: method, params: params).failure
    }

    func testUIMessages() {
        XCTAssertEqual(parse("ui.append", ["call": "c", "text": "x"]), .uiAppend(call: CallID("c"), text: "x"))
        XCTAssertEqual(parse("ui.set", ["call": "c", "markdown": "# x"]), .uiSet(call: CallID("c"), markdown: "# x"))
        XCTAssertEqual(parse("ui.progress", ["call": "c", "message": "m", "fraction": 0.5]),
                       .uiProgress(call: CallID("c"), message: "m", fraction: 0.5))
        XCTAssertEqual(parse("ui.progress", ["call": "c"]), .uiProgress(call: CallID("c"), message: nil, fraction: nil))
        XCTAssertEqual(parse("ui.addButton", ["call": "c", "title": "Copy", "action": "copySummary", "data": ["k": 1]]),
                       .uiAddButton(call: CallID("c"), title: "Copy", action: "copySummary", data: ["k": 1]))
        XCTAssertEqual(parse("ui.notify", ["call": "c", "title": "Done"]), .uiNotify(call: CallID("c"), title: "Done", body: nil))
        XCTAssertEqual(parse("ui.choose", ["call": "c", "items": [["title": "A", "value": 1], ["title": "B", "subtitle": "b", "value": "x"]]]),
                       .uiChoose(call: CallID("c"), title: nil, items: [ChooseItem(title: "A", subtitle: nil, value: 1),
                                                                        ChooseItem(title: "B", subtitle: "b", value: "x")], multiple: false))
        XCTAssertEqual(parse("ui.input", ["call": "c", "title": "Ask", "multiline": true]),
                       .uiInput(call: CallID("c"), title: "Ask", placeholder: nil, multiline: true, menus: []))
    }

    func testInputMenus() {
        let items: JSONValue = [["title": "A", "subtitle": "a", "value": 1], ["title": "B", "value": "x"]]
        func ask(_ menus: JSONValue) -> PluginRequest? { parse("ui.input", ["call": "c", "menus": menus]) }
        let read = [ChooseItem(title: "A", subtitle: "a", value: 1), ChooseItem(title: "B", subtitle: nil, value: "x")]
        XCTAssertEqual(ask([["id": "place", "title": "P", "items": items, "selected": 1]]),
                       .uiInput(call: CallID("c"), title: nil, placeholder: nil, multiline: false,
                                menus: [InputMenu(id: "place", title: "P", items: read, selected: 1)]))
        XCTAssertEqual(ask(.null), .uiInput(call: CallID("c"), title: nil, placeholder: nil, multiline: false, menus: []))
        let one: JSONValue = ["id": "a", "title": "P", "items": items]
        for wrong: JSONValue in ["text", [one, one], [["id": "", "title": "P", "items": items]], [["id": "a", "title": "P", "items": []]],
                                 [["id": "a", "title": "P", "items": items, "selected": 2]], [["id": "a", "title": "P", "items": items, "selected": 1e300]],
                                 [["id": "a", "title": "P", "items": items, "selected": 0.5]], [["id": "a", "title": "P", "items": [["title": "A"]]]]] {
            XCTAssertNil(ask(wrong), "\(wrong)")
        }
        let five: JSONValue = .array((0..<5).map { ["id": .string("m\($0)"), "title": "P", "items": items] })
        XCTAssertNil(ask(five))
    }

    func testAnInputAnswerHasMenusOnlyWhenThereWereAny() {
        let menu = InputMenu(id: "place", title: "P", items: [ChooseItem(title: "A", subtitle: nil, value: 1), ChooseItem(title: "B", subtitle: nil, value: 2)], selected: 1)
        XCTAssertEqual(InputAnswer(text: "t").json(for: []), "t")
        XCTAssertEqual(InputAnswer(text: "t", picked: [0]).json(for: [menu]), ["text": "t", "menus": ["place": 1]])
        XCTAssertEqual(InputAnswer(text: "t").json(for: [menu]), ["text": "t", "menus": ["place": 2]])
    }

    func testFractionMustBeBetweenZeroAndOne() {
        XCTAssertEqual(error("ui.progress", ["call": "c", "fraction": 1.5])?.code, -32602)
        XCTAssertEqual(error("ui.progress", ["call": "c", "fraction": -0.1])?.code, -32602)
    }

    func testChooseLimits() {
        XCTAssertEqual(error("ui.choose", ["call": "c", "items": []])?.code, -32602)
        let tooMany = JSONValue.array(Array(repeating: ["title": "x", "value": 1], count: PluginLimits.maxChooseItems + 1))
        XCTAssertEqual(error("ui.choose", ["call": "c", "items": tooMany])?.code, PluginErrorCode.limitExceeded.rawValue)
        XCTAssertEqual(error("ui.choose", ["call": "c", "items": [["value": 1]]])?.code, -32602)   // no title
    }

    func testEffects() {
        XCTAssertEqual(parse("effect.copy", ["call": "c", "text": "t"]), .effectCopy(call: CallID("c"), text: "t"))
        XCTAssertEqual(parse("effect.openURL", ["call": "c", "url": "https://a.com"]),
                       .effectOpenURL(call: CallID("c"), url: "https://a.com", inPreview: false))
        XCTAssertEqual(parse("effect.openURL", ["call": "c", "url": "https://a.com", "in": "preview"]),
                       .effectOpenURL(call: CallID("c"), url: "https://a.com", inPreview: true))
        XCTAssertEqual(error("effect.openURL", ["call": "c", "url": "https://a.com", "in": "tab"])?.code, -32602)
        XCTAssertEqual(parse("effect.quickLook", ["call": "c", "path": "/tmp/a"]), .effectQuickLook(call: CallID("c"), path: "/tmp/a"))
        XCTAssertEqual(parse("effect.revealInFinder", ["call": "c", "path": "/tmp/a"]), .effectRevealInFinder(call: CallID("c"), path: "/tmp/a"))
        XCTAssertEqual(parse("effect.speak", ["call": "c", "text": "t"]), .effectSpeak(call: CallID("c"), text: "t"))
    }

    func testAI() {
        XCTAssertEqual(parse("ai.complete", ["call": "c", "system": "s", "text": "hello"]),
                       .aiComplete(call: CallID("c"), request: AIRequest(system: "s", messages: [.init(role: .user, content: "hello")], model: .default)))
        XCTAssertEqual(parse("ai.stream", ["call": "c", "messages": [["role": "user", "content": "a"], ["role": "assistant", "content": "b"], ["role": "user", "content": "c"]],
                                           "model": ["provider": "deepseek", "model": "deepseek-chat"]]),
                       .aiStream(call: CallID("c"), request: AIRequest(system: nil, messages: [.init(role: .user, content: "a"), .init(role: .assistant, content: "b"), .init(role: .user, content: "c")],
                                                                       model: .specific(provider: "deepseek", model: "deepseek-chat"))))
        XCTAssertEqual(parse("ai.complete", ["call": "c", "text": "x", "model": "default"]),
                       .aiComplete(call: CallID("c"), request: AIRequest(system: nil, messages: [.init(role: .user, content: "x")], model: .default)))
    }

    func testAIProblems() {
        XCTAssertEqual(error("ai.complete", ["call": "c"])?.code, -32602)                                   // no text, no messages
        XCTAssertEqual(error("ai.complete", ["call": "c", "text": "a", "messages": []])?.code, -32602)       // both
        XCTAssertEqual(error("ai.complete", ["call": "c", "messages": []])?.code, -32602)                    // empty
        XCTAssertEqual(error("ai.complete", ["call": "c", "messages": [["role": "system", "content": "x"]]])?.code, -32602)
        XCTAssertEqual(error("ai.complete", ["call": "c", "messages": [["role": "assistant", "content": "x"]]])?.code, -32602) // must end with user
        XCTAssertEqual(error("ai.complete", ["call": "c", "text": "a", "model": ["provider": "x"]])?.code, -32602)
    }

    func testStorageSecretsAndLog() {
        XCTAssertEqual(parse("storage.get", ["key": "k"]), .storageGet(key: "k"))
        XCTAssertEqual(parse("storage.set", ["key": "k", "value": [1, 2]]), .storageSet(key: "k", value: [1, 2]))
        XCTAssertEqual(parse("storage.set", ["key": "k", "value": nil]), .storageSet(key: "k", value: .null))
        XCTAssertEqual(error("storage.set", ["key": "k"])?.code, -32602)                                     // value missing
        XCTAssertEqual(parse("storage.delete", ["key": "k"]), .storageDelete(key: "k"))
        XCTAssertEqual(parse("storage.keys", nil), .storageKeys)
        XCTAssertEqual(parse("storage.keys", .null), .storageKeys)
        XCTAssertEqual(error("storage.get", ["key": ""])?.code, -32602)
        XCTAssertEqual(error("storage.get", ["key": .string(String(repeating: "k", count: 257))])?.code,
                       PluginErrorCode.limitExceeded.rawValue)
        XCTAssertEqual(parse("secrets.get", ["call": "c", "id": "apiKey"]), .secretsGet(call: CallID("c"), id: "apiKey"))
        XCTAssertEqual(parse("log", ["level": "warn", "message": "m"]), .log(level: .warn, message: "m"))
        XCTAssertEqual(error("log", ["level": "loud", "message": "m"])?.code, -32602)
    }

    func testUnknownMethodAndBadParams() {
        XCTAssertEqual(error("ui.explode", ["call": "c"])?.code, -32601)
        XCTAssertEqual(error("ui.append", nil)?.code, -32602)
        XCTAssertEqual(error("ui.append", [1, 2])?.code, -32602)            // positional params
        XCTAssertEqual(error("ui.append", ["text": "x"])?.code, -32602)     // no call
        XCTAssertEqual(error("ui.append", ["call": 3, "text": "x"])?.code, -32602)
        XCTAssertEqual(error("ui.append", ["call": "", "text": "x"])?.code, -32602)
        XCTAssertTrue(error("ui.append", ["call": "c"])?.message.contains("text") ?? false)   // names the field
    }

    func testCallAndReplyAndMethod() {
        XCTAssertEqual(parse("ui.append", ["call": "c", "text": "x"])?.call, CallID("c"))
        XCTAssertNil(parse("storage.keys", nil)?.call)
        XCTAssertNil(parse("log", ["level": "info", "message": "m"])?.call)

        let notificationOnly = ["ui.append", "ui.set", "ui.progress", "ui.addButton", "ui.notify", "log"]
        let samples: [String: JSONValue] = [
            "ui.append": ["call": "c", "text": "x"], "ui.set": ["call": "c", "markdown": "x"],
            "ui.progress": ["call": "c"], "ui.addButton": ["call": "c", "title": "t", "action": "a"],
            "ui.notify": ["call": "c", "title": "t"], "log": ["level": "info", "message": "m"],
            "ui.choose": ["call": "c", "items": [["title": "a", "value": 1]]], "ui.input": ["call": "c"],
            "effect.copy": ["call": "c", "text": "t"], "effect.openURL": ["call": "c", "url": "https://a"],
            "effect.quickLook": ["call": "c", "path": "/a"], "effect.revealInFinder": ["call": "c", "path": "/a"],
            "effect.speak": ["call": "c", "text": "t"], "ai.complete": ["call": "c", "text": "t"],
            "ai.stream": ["call": "c", "text": "t"], "storage.get": ["key": "k"], "storage.set": ["key": "k", "value": 1],
            "storage.delete": ["key": "k"], "storage.keys": nil, "secrets.get": ["call": "c", "id": "k"],
        ]
        for (method, params) in samples {
            let r = parse(method, params)
            XCTAssertNotNil(r, method)
            XCTAssertEqual(r?.method, method)
            XCTAssertEqual(r?.expectsReply, !notificationOnly.contains(method), method)
        }
    }
}

extension Result {
    var failure: Failure? {
        if case .failure(let f) = self { return f }
        return nil
    }
}
