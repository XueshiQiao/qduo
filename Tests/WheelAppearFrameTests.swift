import XCTest

/// The ring's bloom, swell, wash and deal entrances (`WheelAppearFrame`) must end
/// exactly where the ring rests: the moment the frames stop (nil) the ring is drawn
/// at its real size with nothing faded, so the last frame before that has to be
/// there already, or the ring visibly jumps when the entrance ends.
final class WheelAppearFrameTests: XCTestCase {
    private let inner = 54.0, outer = 114.0
    private let styles: [WheelAppear] = [.bloom, .swell, .wash, .deal]

    func testOnlyTheFourRadialStylesAreDrawnFromFrames() {
        for style in WheelAppear.allCases {
            XCTAssertEqual(WheelAppearFrame.covers(style), styles.contains(style), "\(style)")
        }
    }

    func testEndsAtRest() {
        for style in styles {
            let end = WheelAppearFrame.duration(style)
            XCTAssertNil(WheelAppearFrame.at(style, seconds: end, inner: inner, outer: outer), "\(style)")
            guard let f = WheelAppearFrame.at(style, seconds: end - 0.001, inner: inner, outer: outer) else {
                return XCTFail("\(style) has no frame just before its end")
            }
            XCTAssertEqual(f.inner, inner, accuracy: 0.6, "\(style) inner")
            XCTAssertEqual(f.outer, outer, accuracy: 0.6, "\(style) outer")
            XCTAssertEqual(f.opacity, 1, accuracy: 0.01, "\(style) opacity")
            XCTAssertEqual(f.glyphShown, 1, accuracy: 0.01, "\(style) icons shown")
            XCTAssertEqual(f.glyphScale, 1, accuracy: 0.01, "\(style) icon size")
            XCTAssertEqual(f.glyphBlur, 0, accuracy: 0.05, "\(style) icon blur")
            XCTAssertEqual(f.glyphRadius, (inner + outer) / 2, accuracy: 0.6, "\(style) icon radius")
            if let w = f.washRadius { XCTAssertGreaterThanOrEqual(w - f.washFeather, outer, "\(style) wash") }
        }
    }

    func testStartsWithTheRingNotYetThere() {
        // bloom and swell start as a thin band; wash starts with the soft circle
        // inside the hole; deal starts small and clear.
        let bloom = WheelAppearFrame.at(.bloom, seconds: 0, inner: inner, outer: outer)!
        XCTAssertLessThan(bloom.outer - bloom.inner, 20)
        let swell = WheelAppearFrame.at(.swell, seconds: 0, inner: inner, outer: outer)!
        XCTAssertLessThan(swell.outer - swell.inner, 12)
        let wash = WheelAppearFrame.at(.wash, seconds: 0, inner: inner, outer: outer)!
        XCTAssertLessThanOrEqual(wash.washRadius!, inner)
        let deal = WheelAppearFrame.at(.deal, seconds: 0, inner: inner, outer: outer)!
        XCTAssertEqual(deal.opacity, 0, accuracy: 0.001)
        XCTAssertLessThan(deal.glyphRadius, inner)
    }

    func testSpringMatchesItsEnds() {
        XCTAssertEqual(WheelAppearFrame.spring(0, response: 0.5, damping: 0.78), 0)
        XCTAssertEqual(WheelAppearFrame.spring(2, response: 0.5, damping: 0.78), 1, accuracy: 1e-4)
    }
}
