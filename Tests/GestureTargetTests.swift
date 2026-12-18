import ApplicationServices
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

    // MARK: decide — Chrome (100) frontmost, QDuo is 1

    func testOrdinarySelectionIsRead() {
        XCTAssertEqual(GestureTarget.decide(windowOwner: 100, frontmost: 100, ourselves: 1, focusOwner: 100), .read)
    }

    func testScreenshotOverlayLeavingTheFocusInChromeIsIgnored() {
        // Chrome may still hold an old selection: reading it would be wrong
        XCTAssertEqual(GestureTarget.decide(windowOwner: 200, frontmost: 100, ourselves: 1, focusOwner: 100), .ignore)
    }

    func testScreenshotOverlayTakingTheFocusIsReadWithoutCopy() {
        XCTAssertEqual(GestureTarget.decide(windowOwner: 200, frontmost: 100, ourselves: 1, focusOwner: 200),
                       .readWithoutCopy)
    }

    func testSpotlightIsReadWithoutCopy() {
        XCTAssertEqual(GestureTarget.decide(windowOwner: 300, frontmost: 100, ourselves: 1, focusOwner: 300),
                       .readWithoutCopy)
    }

    func testPanelWhoseFocusBelongsToAThirdProcessIsReadWithoutCopy() {
        // a panel drawn by one process with its text field in another
        XCTAssertEqual(GestureTarget.decide(windowOwner: 300, frontmost: 100, ourselves: 1, focusOwner: 301),
                       .readWithoutCopy)
    }

    func testUnknownFocusOnAnotherAppsWindowIsReadWithoutCopy() {
        XCTAssertEqual(GestureTarget.decide(windowOwner: 300, frontmost: 100, ourselves: 1, focusOwner: nil),
                       .readWithoutCopy)
    }

    func testUnknownWindowOwnerIsReadAsBefore() {
        XCTAssertEqual(GestureTarget.decide(windowOwner: nil, frontmost: 100, ourselves: 1, focusOwner: 100), .read)
    }

    func testOurOwnWindowIsReadAsBefore() {
        XCTAssertEqual(GestureTarget.decide(windowOwner: 1, frontmost: 100, ourselves: 1, focusOwner: 100), .read)
    }

    func testFocusOwnerOfAnAppElementIsThatApp() {
        XCTAssertEqual(GestureTarget.focusOwner(AXUIElementCreateApplication(getpid())), getpid())
        XCTAssertNil(GestureTarget.focusOwner(nil))
    }
}
