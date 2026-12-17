import XCTest
@testable import PluginModel

final class JSONValueTests: XCTestCase {

    func testParsesEveryKind() throws {
        let v = try JSONValue.parse(Data(#"{"a":null,"b":true,"c":1.5,"d":"x","e":[1,2],"f":{"g":false}}"#.utf8))
        XCTAssertEqual(v, ["a": nil, "b": true, "c": 1.5, "d": "x", "e": [1, 2], "f": ["g": false]])
    }

    func testTopLevelScalarIsAllowed() throws {
        XCTAssertEqual(try JSONValue.parse(Data("42".utf8)), 42)
        XCTAssertEqual(try JSONValue.parse(Data(#""hi""#.utf8)), "hi")
    }

    /// JSONSerialization hands back NSNumber for both; a boolean must stay a boolean.
    func testBooleansAreNotNumbers() throws {
        XCTAssertEqual(try JSONValue.parse(Data("[true,1,false,0]".utf8)), [true, 1, false, 0])
    }

    func testUTF8ByteOrderMarkIsSkipped() throws {
        var data = Data([0xEF, 0xBB, 0xBF])
        data.append(Data(#"{"k":"v"}"#.utf8))
        XCTAssertEqual(try JSONValue.parse(data), ["k": "v"])
    }

    func testUTF16IsRefused() {
        let utf16 = #"{"k":"v"}"#.data(using: .utf16)!   // starts with a UTF-16 BOM
        XCTAssertThrowsError(try JSONValue.parse(utf16)) { XCTAssertEqual($0 as? JSONParseError, .notUTF8) }
    }

    func testInvalidUTF8IsRefused() {
        XCTAssertThrowsError(try JSONValue.parse(Data([0x22, 0xFF, 0x22]))) {
            XCTAssertEqual($0 as? JSONParseError, .notUTF8)
        }
    }

    func testInvalidJSONIsReported() {
        XCTAssertThrowsError(try JSONValue.parse(Data("{\"a\":".utf8))) { error in
            guard case .invalidJSON = error as? JSONParseError else { return XCTFail("\(error)") }
        }
        XCTAssertThrowsError(try JSONValue.parse(Data()))
    }

    func testNaNAndCommentsAreNotJSON() {
        XCTAssertThrowsError(try JSONValue.parse(Data("[NaN]".utf8)))
        XCTAssertThrowsError(try JSONValue.parse(Data("{// c\n}".utf8)))
    }

    func testSerializedIsCompactSortedAndOneLine() throws {
        let v: JSONValue = ["b": "line1\nline2", "a": [1, 2.5, true, nil], "c": "a/b"]
        let text = String(decoding: v.serialized(), as: UTF8.self)
        XCTAssertEqual(text, #"{"a":[1,2.5,true,null],"b":"line1\nline2","c":"a/b"}"#)
        XCTAssertFalse(text.contains("\n"))
    }

    func testSerializedRoundTrips() throws {
        let v: JSONValue = ["x": ["y": [1, "two", false, nil]], "emoji": "🙂", "big": 9007199254740991]
        XCTAssertEqual(try JSONValue.parse(v.serialized()), v)
    }

    func testSerializedIsDeterministic() {
        let a: JSONValue = ["z": 1, "a": 2, "m": ["q": 1, "b": 2]]
        let b: JSONValue = ["m": ["b": 2, "q": 1], "a": 2, "z": 1]
        XCTAssertEqual(a.serialized(), b.serialized())
    }

    func testIntValue() {
        XCTAssertEqual(JSONValue.number(3).intValue, 3)
        XCTAssertEqual(JSONValue.number(-7).intValue, -7)
        XCTAssertNil(JSONValue.number(3.5).intValue)
        XCTAssertEqual(JSONValue.number(9007199254740992).intValue, 9007199254740992)   // 2^53
        XCTAssertNil(JSONValue.number(9007199254740994).intValue)                      // past 2^53
        XCTAssertNil(JSONValue.number(.infinity).intValue)
        XCTAssertNil(JSONValue.string("3").intValue)
    }

    func testAccessorsReturnNilForOtherKinds() {
        let s: JSONValue = "x"
        XCTAssertNil(s.boolValue); XCTAssertNil(s.numberValue); XCTAssertNil(s.arrayValue); XCTAssertNil(s.objectValue)
        XCTAssertEqual(s.stringValue, "x")
        let n: JSONValue = 1
        XCTAssertNil(n.stringValue)
        XCTAssertEqual(JSONValue.bool(true).boolValue, true)
        XCTAssertEqual(JSONValue.array([1]).arrayValue, [1])
        XCTAssertEqual(JSONValue.object(["a": 1]).objectValue, ["a": 1])
        XCTAssertEqual(n.numberValue, 1)
    }

    func testTypeNames() {
        XCTAssertEqual(JSONValue.null.typeName, "null")
        XCTAssertEqual(JSONValue.bool(true).typeName, "boolean")
        XCTAssertEqual(JSONValue.number(1).typeName, "number")
        XCTAssertEqual(JSONValue.string("").typeName, "string")
        XCTAssertEqual(JSONValue.array([]).typeName, "array")
        XCTAssertEqual(JSONValue.object([:]).typeName, "object")
    }

    func testDictionaryLiteralKeepsLastDuplicate() {
        let v: JSONValue = ["a": 1, "a": 2]
        XCTAssertEqual(v, .object(["a": 2]))
    }
}
