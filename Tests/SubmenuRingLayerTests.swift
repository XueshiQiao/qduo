import XCTest
import SwiftUI
import CoreGraphics

/// The Core Animation second ring (`SubmenuRingLayer`) runs the spring ahead of
/// time and hands Core Animation a list of outlines to interpolate between. Two
/// things have to hold for that to look like the SwiftUI ring it replaced:
///
///  - every outline has the SAME number of points, whatever its size — Core
///    Animation only interpolates between paths that match point for point, and a
///    mismatch makes the ring jump instead of moving;
///  - each outline is the same shape `RoundedRingSector` draws, and the spring is
///    the same spring.
final class SubmenuRingLayerTests: XCTestCase {

    private let c = CGPoint(x: 200, y: 200)

    func testOutlineHasTheSamePointCountAtEverySize() {
        let expected = 2 * RingSectorOutline.arcPoints + 4 * RingSectorOutline.cornerPoints
        // Folded to nothing, tiny, a quarter, past the quarter boundaries where
        // `addArc` would gain segments, nearly closed, closed, thin band.
        let cases: [(span: Double, r0: CGFloat, r1: CGFloat)] = [
            (0, 116, 172), (0.01, 116, 172), (2, 116, 172), (30, 116, 172), (89.9, 116, 172),
            (90.1, 116, 172), (181, 116, 172), (359, 116, 172), (360, 116, 172),
            (120, 116, 116.5), (120, 60, 61),
        ]
        for k in cases {
            let pts = RingSectorOutline.points(center: c, startDegrees: -40, endDegrees: -40 + k.span,
                                               innerRadius: k.r0, outerRadius: k.r1, corner: 14)
            XCTAssertEqual(pts.count, expected, "span \(k.span) r0 \(k.r0) r1 \(k.r1)")
            XCTAssertFalse(pts.contains { !$0.x.isFinite || !$0.y.isFinite }, "span \(k.span)")
        }
    }

    /// Same shape as the SwiftUI ring: test a grid of points against both and allow
    /// disagreement only right at the edge, where the polygon's facets sit.
    func testOutlineMatchesRoundedRingSector() {
        let rect = CGRect(x: 0, y: 0, width: 400, height: 400)
        let cases: [(start: Double, end: Double)] = [(-110, -70), (-90, 30), (10, 200), (-180, 180)]
        for k in cases {
            let ours = RingSectorOutline.path(center: c, startDegrees: k.start, endDegrees: k.end,
                                              innerRadius: 121, outerRadius: 177, corner: 14)
            let theirs = RoundedRingSector(startAngle: k.start, endAngle: k.end,
                                           innerRadius: 121, outerRadius: 177, cornerRadius: 14)
                .path(in: rect).cgPath
            var mismatches = 0
            var y: CGFloat = 0
            while y < 400 {
                var x: CGFloat = 0
                while x < 400 {
                    let p = CGPoint(x: x, y: y)
                    if ours.contains(p) != theirs.contains(p) {
                        // Only acceptable within half a point of an edge.
                        let nearEdge = [CGPoint(x: x + 0.5, y: y), CGPoint(x: x - 0.5, y: y),
                                        CGPoint(x: x, y: y + 0.5), CGPoint(x: x, y: y - 0.5)]
                            .contains { theirs.contains($0) != theirs.contains(p) }
                        if !nearEdge { mismatches += 1 }
                    }
                    x += 1.7
                }
                y += 1.7
            }
            XCTAssertEqual(mismatches, 0, "\(k.start)…\(k.end)")
        }
    }

    func testSpringStartsWhereItIsAndSettlesOnTarget() {
        let s = RingSpring(response: 0.36, dampingFraction: 0.9)
        let start = s.state(from: 0, velocity: 3, to: 1, after: 0)
        XCTAssertEqual(start.x, 0, accuracy: 1e-9)
        XCTAssertEqual(start.v, 3, accuracy: 1e-9)

        let t = s.settleTime(from: 0, velocity: 0, to: 1, epsilon: 0.0005)
        XCTAssertGreaterThan(t, 0.2)
        XCTAssertLessThan(t, 1.0)
        // Within epsilon from the settle time on.
        for dt in stride(from: t, through: t + 1, by: 0.01) {
            XCTAssertEqual(s.state(from: 0, velocity: 0, to: 1, after: dt).x, 1, accuracy: 0.0005)
        }
    }

    /// The velocity the closed form reports is the derivative of the position it
    /// reports — which is what lets a ring that is retargeted mid-flight carry on
    /// without a kink.
    func testSpringVelocityIsTheDerivativeOfPosition() {
        let s = RingSpring()
        let h = 1e-6
        for t in stride(from: 0.0, through: 0.6, by: 0.05) {
            let a = s.state(from: -90, velocity: 40, to: 45, after: t)
            let b = s.state(from: -90, velocity: 40, to: 45, after: t + h)
            XCTAssertEqual(a.v, (b.x - a.x) / h, accuracy: 0.01 * max(1, abs(a.v)), "t \(t)")
        }
    }

    /// SwiftUI's `.spring(response:dampingFraction:)` is a damped harmonic
    /// oscillator with stiffness (2π / response)² and damping 4π·ζ / response
    /// (unit mass). Stepping that ODE numerically must agree with the closed form.
    func testSpringMatchesTheOscillatorSwiftUIDescribes() {
        let s = RingSpring(response: 0.36, dampingFraction: 0.9)
        let k = pow(2 * Double.pi / s.response, 2), d = 4 * Double.pi * s.dampingFraction / s.response
        var x = 0.0, v = 0.0
        let dt = 1e-5
        var t = 0.0
        while t < 0.5 {
            let a = -k * (x - 1) - d * v
            v += a * dt
            x += v * dt
            t += dt
            if abs(t.truncatingRemainder(dividingBy: 0.1)) < dt {
                XCTAssertEqual(s.state(from: 0, velocity: 0, to: 1, after: t).x, x, accuracy: 0.002, "t \(t)")
            }
        }
    }
}
