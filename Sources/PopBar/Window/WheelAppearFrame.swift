import Foundation

/// How the ring comes in when it pops up (user 2026-12-09: it used to just appear
/// all at once, "咔"). Sweep and spin were picked from `design/ring-appear-options.html`;
/// bloom, swell, wash and deal from the second round, `design/ring-appear-options-2.html`.
/// All but the sweep play on the Liquid and 3D rings (spin on the 3D ring too since
/// the user asked for it, 2026-12-09); the sweep is Liquid-only.
enum WheelAppear: String, CaseIterable, Hashable {
    /// All at once, as before.
    case none
    /// The ring fades in clockwise from the first slice's edge, both ends of the
    /// shown part soft (no cut, no rim); each slice's icon and name come in as it
    /// is reached.
    case sweep
    /// The ring turns in from half a turn back while growing to size; the icons and
    /// names stay upright and come in one after another.
    case spin
    /// From here on drawn from `WheelAppearFrame` on the 3D ring.
    /// A thin band round the hole widens outward to full width.
    case bloom
    /// A thin band on the ring's centre line swells inward and outward.
    case swell
    /// A soft edge travels from the hole out to the rim, showing the ring.
    case wash
    /// The ring grows in; the icons slide out from the hole's edge to their places.
    case deal
}

/// One frame of the ring's entrance, for the entrances that only change the ring's
/// size, turn its dividers, fade it with a soft circle round its centre and move its
/// icons: spin, bloom, swell, wash and deal (`WheelAppear`). The 3D ring draws all
/// five from these numbers; the Liquid ring draws the last four from them and the
/// spin on its own SwiftUI spring with the same numbers, so the two skins move alike.
/// (The sweep is Liquid-only and drawn in `WheelActionsView.liquidVisuals`.)
///
/// Worked out from the time since the entrance started, in "design seconds": the
/// timings tried on `design/ring-appear-options-2.html`. Played at 0.75 of that
/// pace at normal speed (`designRate`), the pace the user picked for the sweep.
///
///     spin:   the ring grows from 55% to full size on a spring while its dividers
///             and icons turn in from 150° back (counter-clockwise); the icons come
///             in one after another, slice 0 first (`glyphShown(at:)`)
///     bloom:  a thin band hugging the hole widens outward to full width on a spring
///             (it overshoots a little); the icons ride the band's middle outward
///     swell:  a thin band on the ring's centre line swells inward and outward to
///             full width; the icons stay put and come into focus
///     wash:   the ring at nearly full size, shown from the hole outward by a soft
///             edge travelling to the outer rim, while it grows from 94% to full
///     deal:   the ring grows from 85% to full and fades in; the icons start bunched
///             at the hole's edge and slide out to their places on a spring
///
/// Example, wash at 0.25 design seconds on a 54/114 ring: eased 0.88 of the way, so
/// the soft edge is at radius 40 + 110 × 0.88 ≈ 137: the ring is fully shown out to
/// ~102 and fading over its last ~12 points; the ring is at 99% size.
struct WheelAppearFrame: Equatable {
    /// The ring's inner and outer radius, in points.
    var inner: Double
    var outer: Double
    /// How opaque the whole ring is, icons included.
    var opacity: Double = 1
    /// The soft circle the ring shows through, when there is one: fully shown
    /// inside `washRadius - washFeather`, not at all past `washRadius`.
    var washRadius: Double?
    var washFeather: Double = 35
    /// Where the icons are (distance from the centre), how far they have come in
    /// (0 = not there, 1 = fully there), and their size and blur.
    var glyphRadius: Double
    var glyphShown: Double
    var glyphScale: Double = 1
    var glyphBlur: Double = 0
    /// How far the dividers and icons are turned from their places, in degrees
    /// clockwise (the spin starts at -150 and turns forward to 0).
    var turn: Double = 0
    /// The spin's spring, 0 → 1 (it overshoots a little): when set, each icon comes
    /// in on its own, one after another, instead of all at `glyphShown`/`glyphScale`.
    var stagger: Double?

    /// How far icon `index` has come in, 0…1. With the spin's stagger, icon 0
    /// starts at 12% of the spring and each next one 4.5% later, each taking 35%
    /// (the same numbers as the Liquid spin in `WheelActionsView.liquidIcons`).
    /// Example: at stagger 0.3, icon 0 is (0.3 − 0.12) / 0.35 ≈ 51% in, icon 4
    /// (starts at 0.30) not yet.
    func glyphShown(at index: Int) -> Double {
        guard let t = stagger else { return glyphShown }
        return Self.clamp((t - (0.12 + Double(index) * 0.045)) / 0.35)
    }

    /// Icon `index`'s size: with the stagger it grows from 70% as it comes in.
    func glyphScale(at index: Int) -> Double {
        guard stagger != nil else { return glyphScale }
        return 0.7 + 0.3 * glyphShown(at: index)
    }

    /// Normal speed plays the design timings at three quarters of their pace.
    static let designRate = 0.75

    /// Whether `style` is one of the entrances drawn from these frames (and so is
    /// offered on the 3D ring too).
    static func covers(_ style: WheelAppear) -> Bool {
        switch style {
        case .spin, .bloom, .swell, .wash, .deal: return true
        case .none, .sweep: return false
        }
    }

    /// How long `style` runs, in design seconds; past this the ring is at rest.
    static func duration(_ style: WheelAppear) -> Double {
        switch style {
        case .bloom: return 1.0
        case .swell, .wash: return 0.6
        case .spin, .deal: return 0.8
        case .none, .sweep: return 0
        }
    }

    /// The frame `s` design seconds into `style`'s entrance on a ring of radii
    /// `inner`/`outer`; nil once it is over (or for a style these frames don't draw):
    /// the ring is then exactly at rest.
    static func at(_ style: WheelAppear, seconds s: Double, inner: Double, outer: Double) -> WheelAppearFrame? {
        guard covers(style), s < duration(style) else { return nil }
        let mid = (inner + outer) / 2, half = (outer - inner) / 2
        switch style {
        case .spin:
            // The Liquid spin's spring (response 0.613 s at normal speed = 0.46
            // design seconds, damping 0.8); by 0.8 s it is within 0.02% of rest.
            let t = spring(s, response: 0.46, damping: 0.8), g = 0.55 + 0.45 * t
            return WheelAppearFrame(inner: inner * g, outer: outer * g,
                                    glyphRadius: mid * g, glyphShown: 1,
                                    turn: -150 * (1 - t), stagger: t)
        case .bloom:
            let t = spring(s, response: 0.5, damping: 0.78)
            let i0 = inner - 6, o0 = i0 + 14
            let ri = i0 + 6 * t, ro = o0 + (outer - o0) * t
            let k = smooth((t - 0.15) / 0.45)
            return WheelAppearFrame(inner: ri, outer: ro, opacity: clamp(s / 0.06),
                                    glyphRadius: (ri + ro) / 2, glyphShown: k,
                                    glyphScale: 0.8 + 0.2 * k, glyphBlur: (1 - k) * 3)
        case .swell:
            let hw = 5 + (half - 5) * backOut(s / 0.45, 0.6)
            let k = smooth(s / 0.4)
            return WheelAppearFrame(inner: mid - hw, outer: mid + hw, opacity: clamp(s / 0.06),
                                    glyphRadius: mid, glyphShown: k,
                                    glyphScale: 0.85 + 0.15 * k, glyphBlur: (1 - k) * 4)
        case .wash:
            let e = outCubic(s / 0.5), g = 0.94 + 0.06 * e, feather = 35.0
            let r = (inner - 14) + (outer + 36 - (inner - 14)) * e
            let k = smooth((r - feather / 2 - mid) / 30)
            return WheelAppearFrame(inner: inner * g, outer: outer * g,
                                    washRadius: e >= 1 ? nil : r, washFeather: feather,
                                    glyphRadius: (mid - 6 + 6 * k) * g, glyphShown: k, glyphBlur: (1 - k) * 3)
        case .deal:
            let e = outCubic(s / 0.25), g = 0.85 + 0.15 * e
            let t = spring(s, response: 0.45, damping: 0.75), from = inner - 4
            return WheelAppearFrame(inner: inner * g, outer: outer * g, opacity: e,
                                    glyphRadius: from + (mid - from) * t, glyphShown: smooth(s / 0.15),
                                    glyphScale: 0.5 + 0.5 * clamp(t), glyphBlur: (1 - clamp(t)) * 3)
        case .none, .sweep:
            return nil
        }
    }

    // MARK: Curves

    private static func clamp(_ x: Double) -> Double { min(max(x, 0), 1) }
    private static func smooth(_ x: Double) -> Double { let c = clamp(x); return c * c * (3 - 2 * c) }
    private static func outCubic(_ x: Double) -> Double { 1 - pow(1 - clamp(x), 3) }
    /// Ease-out that overshoots by about `c` / 20 before settling.
    private static func backOut(_ x: Double, _ c: Double) -> Double {
        let y = clamp(x) - 1
        return 1 + (c + 1) * y * y * y + c * y * y
    }
    /// SwiftUI's `.spring(response:dampingFraction:)` stepping from 0 to 1.
    static func spring(_ s: Double, response: Double, damping z: Double) -> Double {
        guard s > 0 else { return 0 }
        let w = 2 * Double.pi / response, wd = w * (1 - z * z).squareRoot()
        return 1 - exp(-z * w * s) * (cos(wd * s) + (z * w / wd) * sin(wd * s))
    }
}
