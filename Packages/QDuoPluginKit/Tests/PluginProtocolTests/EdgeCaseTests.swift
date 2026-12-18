import XCTest
import PluginModel
@testable import PluginProtocol

/// The condition host's messages, tested where they live (the JS runtime tests
/// use them too), plus boundaries found while implementing step 3, block 3.
final class ConditionMessagesTests: XCTestCase {

    let a = PluginID(unchecked: "com.example.a")

    func testVerdictsRoundTrip() {
        for v: ConditionMessages.Verdict in [.yes, .no, .unknown(.timedOut), .unknown(.threw),
                                             .unknown(.notBoolean), .unknown(.functionMissing)] {
            XCTAssertEqual(ConditionMessages.parseVerdict(ConditionMessages.verdictJSON(v)), v)
        }
        XCTAssertNil(ConditionMessages.parseVerdict(["result": "maybe"]))
        XCTAssertNil(ConditionMessages.parseVerdict(["result": "unknown", "reason": "aliens"]))
        XCTAssertNil(ConditionMessages.parseVerdict(["result": "unknown"]))
        XCTAssertNil(ConditionMessages.parseVerdict("yes"))
    }

    func testEvaluateResult() {
        let all: [String: ConditionMessages.Verdict] = ["a": .yes, "b": .unknown(.threw)]
        XCTAssertEqual(ConditionMessages.parseEvaluateResult(ConditionMessages.evaluateResult(all)), all)
        XCTAssertEqual(ConditionMessages.parseEvaluateResult(["results": ["a": ["result": "yes"], "b": ["result": "??"]]]), ["a": .yes])
        XCTAssertNil(ConditionMessages.parseEvaluateResult("x"))
        XCTAssertNil(ConditionMessages.parseEvaluateResult(["results": [1]]))
        XCTAssertEqual(ConditionMessages.parseEvaluateResult(["results": [:]]), [:])
    }

    func testLoad() throws {
        XCTAssertEqual(ConditionMessages.parseLoadResult(ConditionMessages.loadResult(functions: ["f", "g"])), ["f", "g"])
        XCTAssertNil(ConditionMessages.parseLoadResult([:]))
        XCTAssertNil(ConditionMessages.parseLoadResult(["functions": [1]]))
        let (p, src) = try ConditionMessages.parseLoadParams(ConditionMessages.loadParams(plugin: a, source: "s")).get()
        XCTAssertEqual(p, a)
        XCTAssertEqual(src, "s")
        XCTAssertEqual(ConditionMessages.parseLoadParams(["plugin": "com.example.a"]).failure?.code, -32602)
        XCTAssertEqual(ConditionMessages.parseLoadParams(nil).failure?.code, -32602)
    }

    func testEvaluateParams() throws {
        let e = try ConditionMessages.parseEvaluateParams(
            ConditionMessages.evaluateParams(plugin: a, functions: ["f"], selection: ["text": "t"], timeLimit: 0.01)).get()
        XCTAssertEqual(e.plugin, a)
        XCTAssertEqual(e.functions, ["f"])
        XCTAssertEqual(e.selection, ["text": "t"])
        XCTAssertEqual(e.timeLimit, 0.01)
        XCTAssertEqual(ConditionMessages.parseEvaluateParams(["plugin": "Bad ID"]).failure?.code, -32602)
        for limit: JSONValue in [0, -1, "x", nil] {
            let params: JSONValue = ["plugin": "com.example.a", "functions": [], "selection": [:], "timeLimit": limit]
            XCTAssertEqual(ConditionMessages.parseEvaluateParams(params).failure?.code, -32602, "\(limit)")
        }
        let noSelection: JSONValue = ["plugin": "com.example.a", "functions": [], "timeLimit": 1]
        XCTAssertEqual(ConditionMessages.parseEvaluateParams(noSelection).failure?.code, -32602)
    }
}

final class ProtocolEdgeCaseTests: XCTestCase {

    private func line(_ s: String) -> LineContent { RPCMessage.decode(Data(s.utf8)) }

    func testMoreInvalidMessages() {
        let invalid: [String] = [
            #"{"jsonrpc":"2.0","id":null,"method":"x"}"#,            // request with a null id
            #"{"jsonrpc":"2.0","result":1}"#,                         // response without id
            #"{"jsonrpc":"2.0","error":{"code":1,"message":"m"}}"#,   // error without any id key
            #"{"jsonrpc":"2.0","method":"x","result":1}"#,            // request carrying a result
            #"{"jsonrpc":"2.0","id":1,"error":{"code":1.5,"message":"m"}}"#,
            #"{"jsonrpc":2,"method":"x"}"#,
        ]
        for text in invalid {
            guard case .invalid = line(text) else { return XCTFail("expected invalid: \(text) → \(line(text))") }
        }
    }

    /// `"result": null` is a response whose result is null, not a missing result.
    func testNullResultIsAResponse() {
        XCTAssertEqual(line(#"{"jsonrpc":"2.0","id":2,"result":null}"#), .message(.response(id: .number(2), result: .null)))
    }

    func testStringIDsAndErrorData() {
        XCTAssertEqual(line(#"{"jsonrpc":"2.0","id":"r1","method":"m","params":{}}"#),
                       .message(.request(id: .string("r1"), method: "m", params: [:])))
        XCTAssertEqual(line(#"{"jsonrpc":"2.0","id":3,"error":{"code":-32001,"message":"no","data":{"k":1}}}"#),
                       .message(.error(id: .number(3), RPCError(code: -32001, message: "no", data: ["k": 1]))))
    }

    func testEncodedStringsNeverBreakTheLine() {
        let m = RPCMessage.notification(method: "log", params: ["message": "a\nb\r\u{2028}c"])
        let data = m.encodedLine()
        XCTAssertEqual(data.filter { $0 == 0x0A }.count, 1)
        XCTAssertEqual(RPCMessage.decode(data.dropLast()), .message(m))
    }

    func testBlankAndWhitespaceLines() {
        XCTAssertEqual(line("   "), .notJSON("   "))
        XCTAssertEqual(line("\r"), .notJSON(""))
    }

    func testFramerSlicesWithNonZeroIndices() {
        var f = LineFramer(maxLineBytes: 100)
        let whole = Data("xxa\nb\n".utf8)
        XCTAssertEqual(f.append(whole[2...]), [.line(Data("a".utf8)), .line(Data("b".utf8))])
    }

    func testFramerOverflowAcrossChunksBeforeANewline() {
        var f = LineFramer(maxLineBytes: 4)
        XCTAssertEqual(f.append(Data("abc".utf8)), [])
        XCTAssertEqual(f.append(Data("de\n".utf8)), [.overflow])
        XCTAssertNil(f.finish())
    }

    func testAbandonAndResolveOfAStringID() {
        var p = PendingRequests()
        XCTAssertFalse(p.abandon(.string("1")))
        XCTAssertEqual(p.drain().count, 0)
    }

    func testInitializeWithBadGrants() {
        let params: JSONValue = ["apiVersion": 1, "qduoVersion": "1", "locale": "en",
                                 "plugin": ["id": "com.example.a", "version": "1.0.0"],
                                 "grants": ["network": ["https://x.com/"]], "preferences": [:]]
        let error = InitializeParams.parse(params).failure
        XCTAssertEqual(error?.code, -32602)
        XCTAssertTrue(error?.message.contains("grants") ?? false)
    }

    func testInitializeResultWithoutExports() throws {
        XCTAssertEqual(try InitializeResult.parse(["apiVersion": 1]).get(), InitializeResult(apiVersion: 1, actions: [], translators: []))
        XCTAssertEqual(InitializeResult.parse(["apiVersion": 1, "exports": "x"]).failure?.code, -32602)
    }

    func testAIModelOfTheWrongShape() {
        for model: JSONValue in [3, "gpt", ["provider": "x", "model": ""]] {
            XCTAssertEqual(PluginRequest.parse(method: "ai.complete", params: ["call": "c", "text": "a", "model": model]).failure?.code,
                           -32602, "\(model)")
        }
        XCTAssertEqual(try PluginRequest.parse(method: "ai.complete", params: ["call": "c", "text": "a", "model": nil]).get(),
                       .aiComplete(call: CallID("c"), request: AIRequest(system: nil, messages: [.init(role: .user, content: "a")], model: .default)))
    }

    func testOptionalFieldsGivenAsNull() throws {
        XCTAssertEqual(try PluginRequest.parse(method: "ui.progress", params: ["call": "c", "message": nil, "fraction": nil]).get(),
                       .uiProgress(call: CallID("c"), message: nil, fraction: nil))
        XCTAssertEqual(try PluginRequest.parse(method: "ui.addButton", params: ["call": "c", "title": "t", "action": "a", "data": nil]).get(),
                       .uiAddButton(call: CallID("c"), title: "t", action: "a", data: nil))
    }

    func testOptionalFieldsOfTheWrongType() {
        let cases: [(String, JSONValue)] = [
            ("ui.progress", ["call": "c", "message": 1]),
            ("ui.progress", ["call": "c", "fraction": "half"]),
            ("ui.input", ["call": "c", "multiline": "yes"]),
            ("ui.choose", ["call": "c", "items": "x"]),
            ("ui.choose", ["call": "c", "items": [["title": "a"]]]),           // no value
            ("ui.choose", ["call": "c", "items": [1]]),
            ("ai.complete", ["call": "c", "messages": "x"]),
            ("ai.complete", ["call": "c", "messages": [["role": "user"]]]),
            ("storage.keys", [1]),
            ("log", ["level": 1, "message": "m"]),
        ]
        for (method, params) in cases {
            XCTAssertEqual(PluginRequest.parse(method: method, params: params).failure?.code, -32602, "\(method) \(params)")
        }
    }

    /// The storage key limit counts UTF-8 bytes: 86 Chinese characters are 258 bytes.
    func testStorageKeyLimitIsInBytes() {
        let key = String(repeating: "键", count: 86)
        XCTAssertEqual(PluginRequest.parse(method: "storage.get", params: ["key": .string(key)]).failure?.code,
                       PluginErrorCode.limitExceeded.rawValue)
        XCTAssertNotNil(try? PluginRequest.parse(method: "storage.get", params: ["key": .string(String(repeating: "k", count: 256))]).get())
    }

    func testCallResultImageEdges() {
        XCTAssertEqual(CallResult.parse(["type": "image", "mime": "image/png"]).failure, .missingField("data"))
        XCTAssertEqual(CallResult.parse(["type": 3]).failure, .wrongType("type"))
        // A JPEG whose header says 10 x 5000.
        var jpeg = Data([0xFF, 0xD8, 0xFF, 0xC0, 0x00, 0x11, 0x08])
        jpeg += Data([0x13, 0x88, 0x00, 0x0A]) + Data(repeating: 0, count: 10)
        XCTAssertEqual(CallResult.parse(["type": "image", "data": .string(jpeg.base64EncodedString()), "mime": "image/jpeg"]).failure,
                       .imageDimensionsTooLarge(width: 10, height: 5000))
        // Exactly at the edge limit is fine.
        var edge = Data([0xFF, 0xD8, 0xFF, 0xC0, 0x00, 0x11, 0x08, 0x10, 0x00, 0x10, 0x00]) + Data(repeating: 0, count: 10)
        XCTAssertNoThrow(try CallResult.parse(["type": "image", "data": .string(edge.base64EncodedString()), "mime": "image/jpeg"]).get())
        edge.removeAll()
    }

    func testDeltaTrackerFromEmptyAndBackToEmpty() {
        var t = DeltaTracker()
        XCTAssertEqual(t.delta(forCumulative: "").delta, "")
        _ = t.delta(forCumulative: "abc")
        let d = t.delta(forCumulative: "")
        XCTAssertTrue(d.restarted)
        XCTAssertEqual(d.delta, "")
    }
}
