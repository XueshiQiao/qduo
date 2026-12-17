import XCTest

/// A drag on another app's overlay is not a selection in the frontmost app (issue #37).
final class GestureTargetTests: XCTestCase {

    func testDragOnAnotherAppsWindowIsIgnored() {
        // a screenshot tool's capture overlay (pid 200) over Chrome (pid 100)
        XCTAssertTrue(GestureTarget.landedOnAnotherApp(windowOwner: 200, frontmost: 100, ourselves: 1))
    }

    func testDragInTheFrontmostAppCounts() {
        XCTAssertFalse(GestureTarget.landedOnAnotherApp(windowOwner: 100, frontmost: 100, ourselves: 1))
    }

    func testDragOnOurOwnWindowIsNotTreatedAsAnotherApp() {
        XCTAssertFalse(GestureTarget.landedOnAnotherApp(windowOwner: 1, frontmost: 100, ourselves: 1))
    }

    func testUnknownOwnerOrFrontmostNeverBlocks() {
        XCTAssertFalse(GestureTarget.landedOnAnotherApp(windowOwner: nil, frontmost: 100, ourselves: 1))
        XCTAssertFalse(GestureTarget.landedOnAnotherApp(windowOwner: 200, frontmost: nil, ourselves: 1))
    }
}
