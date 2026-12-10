import CoreGraphics
import Foundation

// The pure parts of the Core Animation second ring (`SubmenuRingLayer.swift`):
// the spring it runs ahead of time and the outline it hands Core Animation. Kept
// apart, with no AppKit or SwiftUI in them, so the tests can build them alone.

/// The spring the wheel moves the ring with (`WheelActionsView.openSpring`),
/// solved in closed form so it can be run ahead of time.
struct RingSpring: Equatable {
    var response: Double = 0.36
    var dampingFraction: Double = 0.9

    /// Where a value that was at `x0` moving at `v0` is `t` seconds later, heading
    /// for `target`, and how fast it is moving then.
    func state(from x0: Double, velocity v0: Double, to target: Double, after t: Double) -> (x: Double, v: Double) {
        let w0 = 2 * Double.pi / response
        let z = dampingFraction
        let a = x0 - target
        if z < 1 {
            let wd = w0 * (1 - z * z).squareRoot()
            let b = (v0 + z * w0 * a) / wd
            let e = exp(-z * w0 * t)
            let c = cos(wd * t), s = sin(wd * t)
            let x = target + e * (a * c + b * s)
            let v = e * ((-z * w0) * (a * c + b * s) + (-a * wd * s + b * wd * c))
            return (x, v)
        }
        // Critically damped (or over-damped, treated as critical).
        let b = v0 + w0 * a
        let e = exp(-w0 * t)
        return (target + e * (a + b * t), e * (b - w0 * (a + b * t)))
    }

    /// How long until a value starting `x0`/`v0` away is within `epsilon` of its
    /// target and stays there (bounded by the decay envelope).
    func settleTime(from x0: Double, velocity v0: Double, to target: Double, epsilon: Double) -> Double {
        let w0 = 2 * Double.pi / response
        let z = min(dampingFraction, 1)
        let a = x0 - target
        let wd = w0 * max(1 - z * z, 1e-6).squareRoot()
        let b = (v0 + z * w0 * a) / wd
        let amp = (a * a + b * b).squareRoot()
        guard amp > epsilon else { return 0 }
        return log(amp / epsilon) / (z * w0)
    }
}

/// The ring's outline as a polygon with a FIXED number of points, whatever its
/// size, angle or whether it closed up into a full ring.
///
/// Core Animation interpolates a path point by point, and only when both ends have
/// the same points; a path built from `addArc` gains and loses curve segments as
/// the arc grows past each quarter turn. So the outline is sampled instead, finely
/// enough that the facets are a tenth of a point off the true circle.
///
/// Same geometry as `RoundedRingSector`: an annular sector with four tangent-arc
/// corners, the corner radius shrunk until it fits.
enum RingSectorOutline {
    static let arcPoints = 96
    static let cornerPoints = 7

    static func path(center c: CGPoint, startDegrees: Double, endDegrees: Double,
                     innerRadius r0: CGFloat, outerRadius r1In: CGFloat, corner: CGFloat) -> CGPath {
        let p = CGMutablePath()
        let pts = points(center: c, startDegrees: startDegrees, endDegrees: endDegrees,
                         innerRadius: r0, outerRadius: r1In, corner: corner)
        p.addLines(between: pts)
        p.closeSubpath()
        return p
    }

    static func points(center c: CGPoint, startDegrees: Double, endDegrees: Double,
                       innerRadius r0: CGFloat, outerRadius r1In: CGFloat, corner: CGFloat) -> [CGPoint] {
        let r1 = max(r1In, r0 + 0.01)
        let a0 = startDegrees * .pi / 180
        let span = max((endDegrees - startDegrees) * .pi / 180, 1e-5)
        let a1 = a0 + span

        func pt(_ center: CGPoint, _ r: CGFloat, _ a: Double) -> CGPoint {
            CGPoint(x: center.x + r * CGFloat(cos(a)), y: center.y + r * CGFloat(sin(a)))
        }
        var out: [CGPoint] = []
        out.reserveCapacity(2 * arcPoints + 4 * cornerPoints)
        // Plain loops on purpose: this runs some fifteen thousand times per
        // movement of the ring, and closures over ranges are slow in a Debug build.
        func arc(_ center: CGPoint, _ r: CGFloat, from s: Double, to e: Double, count: Int) {
            let step = count == 1 ? 0 : (e - s) / Double(count - 1)
            var i = 0
            while i < count {
                let a = s + step * Double(i)
                out.append(CGPoint(x: center.x + r * CGFloat(cos(a)), y: center.y + r * CGFloat(sin(a))))
                i += 1
            }
        }

        // A closed ring: the outer circle one way, the inner the other, joined by a
        // seam of zero width. The corner points are spent on the circles so the
        // count stays the same.
        if span >= 2 * .pi - 0.002 {
            let n = arcPoints + 2 * cornerPoints
            arc(c, r1, from: a0, to: a0 + 2 * .pi, count: n)
            arc(c, r0, from: a0 + 2 * .pi, to: a0, count: n)
            return out
        }

        // The corner radius, shrunk until it fits (same rule as RoundedRingSector).
        var cr = min(corner, (r1 - r0) / 2 - 0.5)
        var e0 = 0.0, e1 = 0.0
        var fits = false
        for _ in 0..<40 {
            guard cr > 0.6 else { break }
            e1 = asin(min(max(Double(cr / (r1 - cr)), -1), 1))
            e0 = asin(min(max(Double(cr / (r0 + cr)), -1), 1))
            if span > 2 * max(e0, e1) + 0.02 { fits = true; break }
            cr *= 0.82
        }
        if !fits || cr <= 0.6 {
            // Square corners: each corner's points all sit on the corner itself.
            cr = 0; e0 = 0; e1 = 0
        }
        let half = Double.pi / 2
        let cOuterEnd   = pt(c, r1 - cr, a1 - e1)
        let cInnerEnd   = pt(c, r0 + cr, a1 - e0)
        let cInnerStart = pt(c, r0 + cr, a0 + e0)
        let cOuterStart = pt(c, r1 - cr, a0 + e1)

        arc(c, r1, from: a0 + e1, to: a1 - e1, count: arcPoints)
        arc(cOuterEnd, cr, from: a1 - e1, to: a1 + half, count: cornerPoints)
        arc(cInnerEnd, cr, from: a1 + half, to: a1 + .pi - e0, count: cornerPoints)
        arc(c, r0, from: a1 - e0, to: a0 + e0, count: arcPoints)
        arc(cInnerStart, cr, from: a0 + .pi + e0, to: a0 + 1.5 * .pi, count: cornerPoints)
        arc(cOuterStart, cr, from: a0 + 1.5 * .pi, to: a0 + 2 * .pi + e1, count: cornerPoints)
        return out
    }
}
