import XCTest
import PluginModel
@testable import PluginProtocol

final class RPCMessageTests: XCTestCase {

    private func line(_ s: String) -> LineContent { RPCMessage.decode(Data(s.utf8)) }

    private func roundTrip(_ m: RPCMessage, file: StaticString = #filePath, line l: UInt = #line) {
        var data = m.encodedLine()
        XCTAssertEqual(data.last, 0x0A, file: file, line: l)
        XCTAssertEqual(data.filter { $0 == 0x0A }.count, 1, "exactly one newline", file: file, line: l)
        data.removeLast()
        XCTAssertEqual(RPCMessage.decode(data), .message(m), file: file, line: l)
    }

    func testRoundTrips() {
        roundTrip(.request(id: .number(1), method: "action.run", params: ["call": "c1", "text": "a\nb"]))
        roundTrip(.request(id: .string("x"), method: "shutdown", params: nil))
        roundTrip(.notification(method: "ui.append", params: ["call": "c1", "text": "🙂"]))
        roundTrip(.notification(method: "call.cancel", params: nil))
        roundTrip(.response(id: .number(7), result: ["type": "text", "text": "hi"]))
        roundTrip(.response(id: .number(8), result: nil))
        roundTrip(.error(id: .number(9), RPCError(.permissionDenied, "no network permission")))
        roundTrip(.error(id: nil, .parseError("bad")))
        roundTrip(.error(id: .string("q"), RPCError(code: -32602, message: "m", data: ["field": "call"])))
    }

    func testEncodedLineIsJSONRPC2() throws {
        let data = RPCMessage.notification(method: "log", params: ["level": "info", "message": "m"]).encodedLine()
        let v = try JSONValue.parse(data.dropLast())
        XCTAssertEqual(v.objectValue?["jsonrpc"], "2.0")
        XCTAssertNil(v.objectValue?["id"])
    }

    func testDecodeAcceptsTrailingCarriageReturn() {
        XCTAssertEqual(line("{\"jsonrpc\":\"2.0\",\"method\":\"log\"}\r"), .message(.notification(method: "log", params: nil)))
    }

    func testNotJSONIsALogLine() {
        XCTAssertEqual(line("Loading model…"), .notJSON("Loading model…"))
        XCTAssertEqual(line("[1, 2"), .notJSON("[1, 2"))
    }

    func testNotUTF8() {
        XCTAssertEqual(RPCMessage.decode(Data([0x7B, 0xFF, 0x7D])), .notUTF8)
    }

    func testInvalidMessages() {
        let invalid: [String] = [
            #"{"method":"log"}"#,                                     // no jsonrpc
            #"{"jsonrpc":"1.0","method":"log"}"#,                      // wrong version
            #"{"jsonrpc":"2.0"}"#,                                    // nothing
            #"{"jsonrpc":"2.0","id":1,"result":1,"error":{"code":1,"message":"m"}}"#,
            #"{"jsonrpc":"2.0","id":true,"method":"x"}"#,             // id of wrong type
            #"{"jsonrpc":"2.0","id":1.5,"method":"x"}"#,              // fractional id
            #"{"jsonrpc":"2.0","method":3}"#,                         // method not a string
            #"{"jsonrpc":"2.0","method":"x","params":3}"#,            // scalar params
            #"{"jsonrpc":"2.0","id":1,"error":{"message":"m"}}"#,     // error without code
            #"{"jsonrpc":"2.0","id":1,"error":"boom"}"#,
            #"[1,2]"#,                                                // batches are not supported
            #""just a string""#,
        ]
        for text in invalid {
            guard case .invalid = line(text) else { return XCTFail("expected invalid: \(text) → \(line(text))") }
        }
    }

    func testArrayParamsAreKeptForTheParserToReject() {
        // Positional params are valid JSON-RPC; PluginRequest.parse refuses them later.
        XCTAssertEqual(line(#"{"jsonrpc":"2.0","method":"log","params":[1]}"#),
                       .message(.notification(method: "log", params: [1])))
    }

    func testNullParamsAreKept() {
        XCTAssertEqual(line(#"{"jsonrpc":"2.0","method":"storage.keys","params":null,"id":3}"#),
                       .message(.request(id: .number(3), method: "storage.keys", params: .null)))
    }

    func testErrorWithNullID() {
        XCTAssertEqual(line(#"{"jsonrpc":"2.0","id":null,"error":{"code":-32700,"message":"m"}}"#),
                       .message(.error(id: nil, RPCError(code: -32700, message: "m"))))
    }

    func testRPCIDDescriptionAndJSON() {
        XCTAssertEqual(RPCID.number(3).json, 3)
        XCTAssertEqual(RPCID.string("a").json, "a")
        XCTAssertEqual(RPCID.number(3).description, "3")
        XCTAssertEqual(RPCID.string("a").description, "\"a\"")
    }

    func testErrorHelpers() {
        XCTAssertEqual(RPCError.parseError("x").code, -32700)
        XCTAssertEqual(RPCError.invalidRequest("x").code, -32600)
        XCTAssertEqual(RPCError.methodNotFound("m").code, -32601)
        XCTAssertTrue(RPCError.methodNotFound("m").message.contains("m"))
        XCTAssertEqual(RPCError.invalidParams("x").code, -32602)
        XCTAssertEqual(RPCError.internalError("x").code, -32603)
        XCTAssertEqual(RPCError(.timedOut, "t").pluginCode, .timedOut)
        XCTAssertNil(RPCError.parseError("x").pluginCode)
    }
}

final class LineFramerTests: XCTestCase {

    private func lines(_ outputs: [LineFramer.Output]) -> [String] {
        outputs.compactMap { if case .line(let d) = $0 { return String(decoding: d, as: UTF8.self) } else { return nil } }
    }

    func testSplitsAndReassembles() {
        var f = LineFramer(maxLineBytes: 100)
        XCTAssertEqual(lines(f.append(Data("ab".utf8))), [])
        XCTAssertEqual(f.bufferedByteCount, 2)
        XCTAssertEqual(lines(f.append(Data("c\nde\nf".utf8))), ["abc", "de"])
        XCTAssertEqual(lines(f.append(Data("g\n".utf8))), ["fg"])
        XCTAssertEqual(f.bufferedByteCount, 0)
    }

    func testCRLFAndEmptyLines() {
        var f = LineFramer(maxLineBytes: 100)
        XCTAssertEqual(lines(f.append(Data("a\r\n\n\r\nb\n".utf8))), ["a", "b"])
    }

    func testMultiByteCharacterSplitAcrossChunks() {
        var f = LineFramer(maxLineBytes: 100)
        let bytes = Array("中\n".utf8)
        XCTAssertEqual(lines(f.append(Data(bytes[0..<1]))), [])
        XCTAssertEqual(lines(f.append(Data(bytes[1...]))), ["中"])
    }

    func testOverflowBeforeNewline() {
        var f = LineFramer(maxLineBytes: 4)
        XCTAssertEqual(f.append(Data("abcd".utf8)), [])           // exactly the limit, still waiting
        XCTAssertEqual(f.append(Data("e".utf8)), [.overflow])
        // After an overflow nothing more comes out.
        XCTAssertEqual(f.append(Data("\nok\n".utf8)), [])
    }

    func testLineAtTheLimitIsFine() {
        var f = LineFramer(maxLineBytes: 4)
        XCTAssertEqual(lines(f.append(Data("abcd\n".utf8))), ["abcd"])
    }

    func testOverflowInsideOneChunk() {
        var f = LineFramer(maxLineBytes: 4)
        XCTAssertEqual(f.append(Data("ok\nabcdefg\nx\n".utf8)), [.line(Data("ok".utf8)), .overflow])
    }

    func testFinishReturnsTheUnterminatedTail() {
        var f = LineFramer(maxLineBytes: 100)
        _ = f.append(Data("a\nlast".utf8))
        XCTAssertEqual(f.finish(), Data("last".utf8))
        XCTAssertNil(f.finish())
        var g = LineFramer(maxLineBytes: 100)
        XCTAssertNil(g.finish())
    }

    func testDefaultLimitIsTheMessageLimit() {
        var f = LineFramer()
        let big = Data(repeating: 0x61, count: PluginLimits.maxMessageBytes)
        XCTAssertEqual(f.append(big), [])
        XCTAssertEqual(f.append(Data("a".utf8)), [.overflow])
    }
}

final class PendingRequestsTests: XCTestCase {

    func testRegisterAndResolve() {
        var p = PendingRequests()
        let a = p.register(method: "initialize")
        let b = p.register(method: "action.run")
        XCTAssertEqual(a, .number(1))
        XCTAssertEqual(b, .number(2))
        XCTAssertEqual(p.count, 2)
        XCTAssertEqual(p.resolve(b), .matched(method: "action.run"))
        XCTAssertEqual(p.resolve(b), .unknown)                     // duplicate reply
        XCTAssertEqual(p.resolve(.number(99)), .unknown)           // never sent
        XCTAssertEqual(p.resolve(.string("1")), .unknown)          // wrong id type
        XCTAssertEqual(p.count, 1)
    }

    func testAbandon() {
        var p = PendingRequests()
        let a = p.register(method: "x")
        XCTAssertTrue(p.abandon(a))
        XCTAssertFalse(p.abandon(a))
        XCTAssertEqual(p.resolve(a), .unknown)
    }

    func testDrainIsOldestFirst() {
        var p = PendingRequests()
        _ = p.register(method: "a")
        _ = p.register(method: "b")
        let drained = p.drain()
        XCTAssertEqual(drained.map(\.0), [.number(1), .number(2)])
        XCTAssertEqual(drained.map(\.1), ["a", "b"])
        XCTAssertEqual(p.count, 0)
        XCTAssertEqual(p.register(method: "c"), .number(3))       // ids are never reused
    }
}
