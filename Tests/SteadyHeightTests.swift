import XCTest

final class SteadyHeightTests: XCTestCase {

    func testAGrowingAnswerNeverGetsShorter() {
        var steady = SteadyHeight()
        steady.grow()
        var heights: [CGFloat] = []
        for measured: CGFloat in [20, 60, 56, 80, 62, 90] {
            steady.measured(measured)
            heights.append(steady.height)
        }
        XCTAssertEqual(heights, [20, 60, 60, 80, 80, 90])
    }

    func testACompleteAnswerHasItsOwnHeight() {
        var steady = SteadyHeight()
        steady.grow()
        steady.measured(80)
        steady.measured(62)
        steady.settle()
        XCTAssertEqual(steady.height, 62)
        steady.measured(50)
        XCTAssertEqual(steady.height, 50, "a font size change on a finished result may shrink it")
    }

    func testTheNextAnswerStartsFresh() {
        var steady = SteadyHeight()
        steady.grow()
        steady.measured(500)
        steady.settle()      // a new run shows the empty panel first
        steady.measured(18)
        steady.grow()
        steady.measured(40)
        XCTAssertEqual(steady.height, 40)
    }
}
