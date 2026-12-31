import XCTest

/// Whose answer is used, with both recognizers replaced by fakes.
final class RecognitionChainTests: XCTestCase {

    private struct FakeFailure: Error {}

    private struct Outcome {
        var answers: [String] = []
        var notes: [RecognitionChain.FirstOutcome] = []
        var visionCalls = 0
        var wasOnMainThread = false
    }

    /// Runs the chain, then keeps listening for `extraWait` seconds, so a second
    /// completion would be seen.
    private func run(timeout: TimeInterval = 5, visionText: String = "from Vision", extraWait: TimeInterval = 0.1,
                     liveText: @escaping () async throws -> String) -> Outcome {
        let lock = NSLock()
        var outcome = Outcome()
        let answered = expectation(description: "completion")
        answered.assertForOverFulfill = false
        RecognitionChain.recognize(
            timeout: timeout,
            liveText: liveText,
            vision: { finish in
                lock.withLock { outcome.visionCalls += 1 }
                DispatchQueue.global().async { finish(visionText) }
            },
            note: { note in lock.withLock { outcome.notes.append(note) } },
            completion: { text in
                lock.withLock { outcome.answers.append(text); outcome.wasOnMainThread = Thread.isMainThread }
                answered.fulfill()
            })
        wait(for: [answered], timeout: 10)
        let settled = expectation(description: "settled")
        DispatchQueue.main.asyncAfter(deadline: .now() + extraWait) { settled.fulfill() }
        wait(for: [settled], timeout: extraWait + 5)
        return lock.withLock { outcome }
    }

    func testLiveTextAnswerIsUsedAndVisionIsNotAsked() {
        let outcome = run { "吾輩は猫である" }
        XCTAssertEqual(outcome.answers, ["吾輩は猫である"])
        XCTAssertEqual(outcome.visionCalls, 0)
        XCTAssertEqual(outcome.notes, [.text("吾輩は猫である")])
        XCTAssertTrue(outcome.wasOnMainThread)
    }

    func testSpacesAroundTheAnswerAreRemovedAndLineBreaksInsideStay() {
        XCTAssertEqual(run { "\n  one\ntwo \n" }.answers, ["one\ntwo"])
    }

    func testVisionIsAskedWhenLiveTextFindsNothing() {
        let outcome = run { " \n " }
        XCTAssertEqual(outcome.answers, ["from Vision"])
        XCTAssertEqual(outcome.visionCalls, 1)
        XCTAssertEqual(outcome.notes, [.empty])
        XCTAssertTrue(outcome.wasOnMainThread)
    }

    func testVisionIsAskedWhenLiveTextFails() {
        let outcome = run { throw FakeFailure() }
        XCTAssertEqual(outcome.answers, ["from Vision"])
        XCTAssertEqual(outcome.visionCalls, 1)
        XCTAssertEqual(outcome.notes, [.failed("FakeFailure()")])
    }

    /// The October 2026 test program waited for Live Text forever. The app must not.
    func testVisionIsAskedWhenLiveTextHangsAndTheLateAnswerIsDropped() {
        let outcome = run(timeout: 0.2, extraWait: 1) {
            // Ignores cancellation, like a system call that is stuck.
            await withCheckedContinuation { continuation in
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.7) { continuation.resume(returning: "too late") }
            }
        }
        XCTAssertEqual(outcome.answers, ["from Vision"])
        XCTAssertEqual(outcome.visionCalls, 1)
        XCTAssertEqual(outcome.notes, [.timedOut])
    }

    func testNoTextAnywhereGivesAnEmptyAnswerOnce() {
        let outcome = run(visionText: "") { "" }
        XCTAssertEqual(outcome.answers, [""])
        XCTAssertEqual(outcome.visionCalls, 1)
    }
}

/// Putting Vision's pieces into reading order.
final class TextReadingOrderTests: XCTestCase {

    /// `top` is measured from the bottom, as Vision does: 1 is the top edge.
    private func piece(_ text: String, left: CGFloat, top: CGFloat) -> TextReadingOrder.Piece {
        .init(text: text, box: CGRect(x: left, y: top - 0.03, width: 0.1, height: 0.03))
    }

    func testLinesGoFromTopToBottom() {
        XCTAssertEqual(TextReadingOrder.join([piece("three", left: 0, top: 0.2), piece("one", left: 0, top: 0.9),
                                              piece("two", left: 0, top: 0.5)]), "one\ntwo\nthree")
    }

    func testPiecesOnOneLineGoFromLeftToRight() {
        XCTAssertEqual(TextReadingOrder.join([piece("30", left: 0.6, top: 0.9), piece("苹果", left: 0.1, top: 0.895),
                                              piece("12", left: 0.3, top: 0.91)]), "苹果 12 30")
    }

    func testTopsFurtherApartThanTheToleranceAreTwoLines() {
        let distance = TextReadingOrder.sameLineTolerance + 0.005
        XCTAssertEqual(TextReadingOrder.join([piece("right", left: 0.5, top: 0.9),
                                              piece("left", left: 0.1, top: 0.9 - distance)]), "right\nleft")
    }

    func testEmptyPiecesLeaveNoGapsAndNoLines() {
        XCTAssertEqual(TextReadingOrder.join([piece("", left: 0.1, top: 0.9), piece("a", left: 0.3, top: 0.9),
                                              piece("", left: 0.1, top: 0.5), piece("b", left: 0.1, top: 0.2)]), "a\nb")
        XCTAssertEqual(TextReadingOrder.join([]), "")
    }
}
