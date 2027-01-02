import XCTest
import PluginModel
@testable import Conditions

final class TakenPartTests: XCTestCase {

    private func part(_ value: JSONValue) -> TakenPart? { TakenPart.parse(value, path: "takes").0 }
    private func issues(_ value: JSONValue) -> [ValidationIssue] { TakenPart.parse(value, path: "takes").1 }

    func testTheForms() {
        for kind in TakenPart.kinds {
            XCTAssertEqual(part(.string(kind.rawValue)), .kind(kind))
            XCTAssertEqual(issues(.string(kind.rawValue)), [])
        }
        XCTAssertEqual(part(["regex": "#\\d+"]), .pattern("#\\d+", caseInsensitive: false))
        XCTAssertEqual(part(["regex": ["pattern": "pr (\\d+)", "flags": "i"]]), .pattern("pr (\\d+)", caseInsensitive: true))
        XCTAssertNil(part("selection"))
        XCTAssertEqual(issues("selection"), [], "the selection as it is, said on purpose")
    }

    func testWhatCannotBeTaken() {
        // Every kind is either a part or refused: a new one must be decided on.
        for kind in TextKind.allCases where !TakenPart.kinds.contains(kind) {
            XCTAssertNil(part(.string(kind.rawValue)))
            XCTAssertEqual(issues(.string(kind.rawValue)).map(\.code), [.invalidCondition], kind.rawValue)
        }
        XCTAssertEqual(issues("link").map(\.code), [.invalidCondition])
        XCTAssertEqual(issues(["has": "url"]).map(\.code), [.invalidCondition], "a condition says whether, not which part")
        XCTAssertEqual(issues(["regex": "("]), [ValidationIssue(.error, "takes.regex", .invalidRegex, ["("])])
        XCTAssertEqual(issues(3), [ValidationIssue(.error, "takes", .wrongType, ["string or object", "number"])])
    }
}
