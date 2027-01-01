import SwiftUI
import AppKit
import Foundation

/// Geometry for the radial "wheel" presentation. The v1 defaults were locked with
/// the user against the HTML mockup (`docs/popbar-radial-mockup.html`): full ring,
/// icon+label per slice, outer 114 / inner 54 / gap 0 (seamless, hairline divider).
///
/// Kept as a value type so the wheel can later size itself to the action count
/// (more actions → larger radii) WITHOUT touching the view — the user explicitly
/// asked to keep these three knobs (inner/outer/gap) parameterized for that.
struct WheelLayout: Equatable {
    var outerRadius: CGFloat = 114
    var innerRadius: CGFloat = 54
    /// Gap between adjacent slices, in degrees. 0 = seamless ring (slices touch,
    /// separated only by the hairline divider).
    var gapDegrees: Double = 0
    /// Transparent breathing room around the ring so the window's drop shadow and a
    /// hovered slice's glow aren't clipped by the content edge.
    var pad: CGFloat = 10
    /// Max width for a slice's caption. Titles are user-editable free text, so the
    /// label MUST be bounded + truncated or a long title would render across
    /// adjacent slices / outside the ring (`lineLimit(1)` alone doesn't truncate
    /// without a width). Mirrors the capsule's fixed-tile caption width.
    var labelWidth: CGFloat = 64
    /// Whether each slice shows its SF Symbol icon (user setting).
    var showIcons: Bool = true
    /// Whether each slice shows its text label (user setting).
    var showLabels: Bool = true

    // MARK: - Second ring (submenu)

    /// Transparent gap between the main ring's outer edge and the submenu ring.
    /// User-adjustable (`popbar.wheel.subSeam`).
    var submenuSeam: CGFloat = 6
    /// Band width of the submenu ring. User-adjustable (`popbar.wheel.subThickness`).
    var submenuThickness: CGFloat = 52
    /// Corner radius of the submenu arc's four corners. Locked at 14 with the user
    /// against `docs/popbar-wheel-submenu-mockup.html` (the "一整条 + 圆角" option).
    var submenuCorner: CGFloat = 14
    /// Width of ONE child, measured along the second ring's midline. User-adjustable
    /// (`popbar.wheel.subItemWidth`).
    ///
    /// A width and not an angle: the second ring sits far out, so a fixed angle
    /// (it used to be 40°) came out at about 100 pt per child — twice a main-ring
    /// slice — and grew further whenever the ring was made bigger. Half a turn
    /// held four and a half children. The angle is worked out from this instead.
    var submenuItemWidth: CGFloat = 60

    var submenuInnerRadius: CGFloat { outerRadius + submenuSeam }
    var submenuOuterRadius: CGFloat { submenuInnerRadius + submenuThickness }
    /// Radius at which a child's icon/label sits.
    var submenuMidRadius: CGFloat { (submenuInnerRadius + submenuOuterRadius) / 2 }
    /// Angular width of ONE child: `submenuItemWidth` along the midline.
    var submenuStepDegrees: Double {
        SubmenuPlan.stepDegrees(width: submenuItemWidth, atRadius: submenuMidRadius)
    }
    /// The angle each of `count` children gets. A lone child is never narrower
    /// than the band is thick: the 3D skin rounds the ends of the arc with caps
    /// as wide as the band, so a narrower child would be drawn wider than the
    /// part of it that answers the pointer.
    func submenuStepDegrees(count: Int) -> Double {
        guard count == 1 else { return submenuStepDegrees }
        return max(submenuStepDegrees,
                   SubmenuPlan.stepDegrees(width: submenuThickness, atRadius: submenuMidRadius))
    }
    /// Max width of a child's name when each child is `stepDegrees` wide, for a
    /// name drawn at `radius` (the midline unless a skin draws it elsewhere).
    func submenuLabelWidth(stepDegrees: Double, atRadius radius: CGFloat? = nil) -> CGFloat {
        SubmenuPlan.labelWidth(stepDegrees: stepDegrees, atRadius: radius ?? submenuMidRadius, cap: labelWidth)
    }

    /// The square content side the wheel needs.
    var diameter: CGFloat { (outerRadius + pad) * 2 }
    /// The square side needed once a submenu can unfold.
    ///
    /// The window is sized for the EXPANDED state up front rather than resized when
    /// a submenu opens: an NSWindow resize mid-hover rebuilds the tracking areas,
    /// which AppKit reports as a spurious `mouseExited` — exactly the signal that
    /// auto-hide treats as "the pointer left the ring", so the wheel would vanish
    /// the moment a submenu opened. The extra area costs nothing: it is transparent
    /// and stays click-through (see `WheelHitRegion`).
    /// How far past the second ring's visible edge still counts as being on the
    /// wheel.
    ///
    /// Reaching for a child is a push outward, and a push overshoots — the ring is
    /// about fifty points wide and the hand does not stop on a line. Without this
    /// the wheel is gone the instant the pointer passes the edge by a pixel, and the
    /// whole selection starts again.
    ///
    /// It is deliberately a DISTANCE and not a delay. A delay would have to be paid
    /// every time the wheel is dismissed on purpose, which makes getting rid of it
    /// feel sticky; this costs nothing, because the pointer either is within reach
    /// of the ring or it is not, and the answer is known the moment it moves.
    var overshootSlack: CGFloat = 26

    var expandedDiameter: CGFloat { (submenuOuterRadius + overshootSlack + pad) * 2 }
    /// Radius at which a slice's icon/label sits (the band's midline).
    var midRadius: CGFloat { (innerRadius + outerRadius) / 2 }
}

/// Which visual skin the wheel uses. Geometry + interaction are identical for both;
/// only the rendering differs. `.liquid` = the locked "Liquid Glass" look (`docs/popbar-wheel-liquid.html`): a
/// translucent frosted ring (no borders) with soft volumetric depth that adapts to the
/// popup's appearance — bright ring + dark glyphs in light mode, dark ring + light
/// glyphs in dark mode. `.donut` = the ray-marched 3D ring (`docs/wheel-3d-donut.html`,
/// stage B) that leans toward the pointer; see `Donut/`.
enum WheelSkin: Equatable { case liquid, donut(dividers: Bool) }

/// Hands its content the animated value of `progress` on every frame. SwiftUI
/// interpolates `animatableData` of a view that is `Animatable` and re-runs its body
/// per frame, so a whole layout can be worked out from one animated number.
struct AppearDriver<Content: View>: View, Animatable {
    var progress: Double
    let content: (Double) -> Content
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }
    var body: some View { content(progress) }
}

/// One equal slice of the ring as an annular sector. Used BOTH to fill the wedge
/// and (critically) as its `.contentShape`, so the WHOLE wedge hit-tests — never
/// just the icon (the user's standing rule about clickable areas).
/// How much of the Liquid ring the clockwise-sweep entrance shows, as an opacity
/// for every angle — so the shown part has soft ends instead of straight cuts.
///
///     a = degrees clockwise from twelve o'clock (0…360)
///     the start edge (twelve o'clock):  fades in from clear over `startFeather`°
///     the leading end (`head`):         fades out to clear over the `feather`° behind it
///     at the end of the sweep the leading end goes on past twelve o'clock and fills
///     in the start fade, so at t = 1 every angle is fully shown
///
/// Example, t = 0.5: head = 0.5 × (360 + 48 + 36) = 222°; at a = 10° the ring is
/// ~19% shown (inside the start fade), at a = 150° fully, at a = 200° ~44%,
/// past 222° not at all.
struct SweepReveal {
    static let feather = 48.0
    static let startFeather = 36.0
    /// Degrees past twelve o'clock where the leading fade reaches clear.
    let head: Double

    init(t: Double) { head = t * (360 + Self.feather + Self.startFeather) }

    /// 0…1: how much of the ring shows `a`° clockwise from twelve o'clock.
    func alpha(_ a: Double) -> Double {
        let firstLap = Self.smooth(a / Self.startFeather) * Self.smooth((head - a) / Self.feather)
        let secondLap = Self.smooth((head - 360 - a) / Self.feather)
        return max(firstLap, secondLap)
    }

    /// How far round the icons are: the middle of the leading fade, as a 0…1
    /// fraction of the ring.
    var iconProgress: Double { (head - Self.feather / 2) / 360 }

    /// A full-turn gradient from twelve o'clock clockwise, white at the opacity
    /// `value(a)` gives for every 4° (used as a mask).
    func gradient(_ value: (Double) -> Double) -> AngularGradient {
        let stops = (0...90).map { i -> Gradient.Stop in
            let a = Double(i) * 4
            return .init(color: Color.white.opacity(min(max(value(a), 0), 1)), location: a / 360)
        }
        return AngularGradient(gradient: Gradient(stops: stops), center: .center,
                               startAngle: .degrees(-90), endAngle: .degrees(270))
    }

    private static func smooth(_ x: Double) -> Double {
        let c = min(max(x, 0), 1)
        return c * c * (3 - 2 * c)
    }
}

struct RingSector: Shape {
    var startAngle: Angle
    var endAngle: Angle
    var innerRadius: CGFloat
    var outerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        var p = Path()
        p.addArc(center: c, radius: outerRadius, startAngle: startAngle, endAngle: endAngle, clockwise: false)
        p.addArc(center: c, radius: innerRadius, startAngle: endAngle, endAngle: startAngle, clockwise: true)
        p.closeSubpath()
        return p
    }
}

/// A flat ring (outer disc minus inner disc), used to mask layers to the ring band so
/// only the ring shows and the centre stays clear (the cursor/selection shows through
/// the hole). Even-odd filled so the inner circle punches a hole.
private struct Annulus: Shape {
    var innerRadius: CGFloat
    var outerRadius: CGFloat
    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        var p = Path()
        p.addEllipse(in: CGRect(x: c.x - outerRadius, y: c.y - outerRadius,
                                width: outerRadius * 2, height: outerRadius * 2))
        p.addEllipse(in: CGRect(x: c.x - innerRadius, y: c.y - innerRadius,
                                width: innerRadius * 2, height: innerRadius * 2))
        return p
    }
}

/// A full annular ring as a single path with a genuine hole — the outer circle and
/// inner circle wind in OPPOSITE directions, so the default (nonzero) fill leaves the
/// centre empty. Used as the clip shape for the system `.glassEffect(in:)` (which
/// uses nonzero winding), so the Liquid Glass renders as a ring with a clear centre.
struct RingShape: Shape {
    var innerRadius: CGFloat
    var outerRadius: CGFloat
    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        var p = Path()
        // Two SEPARATE closed circles (opposite winding) — no connecting line between
        // them, so there's no radial seam artifact along the ring.
        p.addArc(center: c, radius: outerRadius, startAngle: .degrees(0), endAngle: .degrees(360), clockwise: false)
        p.closeSubpath()
        p.move(to: CGPoint(x: c.x + innerRadius, y: c.y))
        p.addArc(center: c, radius: innerRadius, startAngle: .degrees(0), endAngle: .degrees(360), clockwise: true)
        p.closeSubpath()
        return p
    }
}

/// The radial "wheel" action presentation: the ring itself is sliced into N equal
/// sectors, one per action. Push the cursor outward onto a slice → the whole wedge
/// highlights; click it → the SAME `onAction` the capsule uses fires (the trigger/
/// LLM core is shared, only this UI differs).
struct WheelActionsView: View {

    let actions: [PopBarActionConfig]
    var layout = WheelLayout()
    var skin: WheelSkin = .liquid
    /// Hide the ring when the pointer moves outside it (user setting; wheel styles only).
    var autoHideOnExit: Bool = false
    /// Liquid skin only: hairline dividers between slices (user setting, off by default).
    var liquidDividers: Bool = false
    /// Liquid skin only: how the ring comes in when it pops up.
    var appear: WheelAppear = .none
    /// How fast the entrance plays: 1 = normal, 0.1 = ten times slower, 1.25 a
    /// little faster.
    var appearSpeed: Double = 1
    /// Changes on every show (see `PopBarPanelModel.appearToken`), so the entrance
    /// plays again even when this view stays on screen between popups.
    var appearToken: Int = 0
    /// What starts an entrance: a new show (`appearToken`), or the entrance or its
    /// speed changed (the settings preview).
    private struct AppearCue: Equatable {
        let token: Int
        let style: WheelAppear
        let speed: Double
        /// Carried along, and no cause by itself: an `onChange` can run with the
        /// view from before the change, whose `actions` are the last popup's.
        let suggestions: SuggestionCue
        static func == (a: Self, b: Self) -> Bool { a.token == b.token && a.style == b.style && a.speed == b.speed }
    }

    /// The "Recommended" button and whether it is to open by itself.
    private struct SuggestionCue: Equatable {
        let group: PopBarActionConfig?
        let index: Int
        let count: Int
        let opens: Bool
    }
    private var suggestionCue: SuggestionCue {
        let index = actions.firstIndex(where: \.isSuggestGroup)
        return SuggestionCue(group: index.map { actions[$0] }, index: index ?? 0, count: actions.count, opens: opensSuggestions)
    }
    /// 3D skin only: draw the ring inside this view instead of in a click-through
    /// window under it. Only for the settings-page preview, where clicks do nothing
    /// and the ring has to scroll and clip with the page.
    var drawsDonutInline: Bool = false
    /// Unfold the "Recommended" button as the ring appears.
    var opensSuggestions = false
    /// The pointer came onto the "Recommended" button or its actions, or left.
    var onPointAtSuggestions: (Bool) -> Void = { _ in }
    /// Live bridge to the panel's AppKit hit-test, so the clickable region grows
    /// with the submenu ring and shrinks back when it closes.
    var hitRegion: WheelHitRegion?
    /// Called when the pointer leaves the ring and `autoHideOnExit` is on.
    var onExitRing: () -> Void = {}
    let onAction: (PopBarActionConfig) -> Void

    /// Whether the popup is in dark mode. The locked mockup
    /// (`docs/popbar-wheel-liquid.html`) defined BOTH a light and a dark variant, but
    /// the first implementation only baked in the light palette — so in dark mode the
    /// dark-navy glyphs vanished against the dark ring.
    ///
    /// Read from the raw OS setting and WATCHED, through `SystemDarkMode` (which says
    /// why neither SwiftUI's colour scheme nor the window's appearance will do). The
    /// popup's panel is reused, not rebuilt on every show, so a value read once went
    /// stale when the system switched appearance on its own.
    @ObservedObject private var darkMode = SystemDarkMode.shared
    private var isDark: Bool { darkMode.isDark }

    /// id of the hovered slice (nil = none).
    @State private var hovered: String?
    /// The submenu currently on screen. RETAINED through the closing animation —
    /// clearing it outright would make the second ring disappear instantly instead
    /// of folding back under the main ring.
    @State private var submenu: OpenSubmenu?
    /// Whether that submenu is unfolded. Flipping this (not `submenu`) is what the
    /// open/close animation interpolates.
    @State private var expanded = false
    /// Bumped on every open/collapse so an unfold scheduled for the next pass can be
    /// cancelled if the pointer has moved on by then.
    @State private var openToken = 0
    /// When the ring was last told to fold shut. Used to tell "opening from nothing"
    /// from "opening while the previous one is still visibly folding away".
    @State private var collapsedAt: Date?
    /// When the ring will have finished moving. Until then a child cannot be
    /// picked — see `hit(at:)`.
    @State private var settledAt: Date?
    /// What the hover handler remembers between samples (the aim tracker, the last
    /// position). Held in a plain reference box, NOT as `@State` values: it changes
    /// on every mouse movement, and nothing drawn depends on it, so writing it must
    /// not make SwiftUI recompute the wheel. It used to: the last position was
    /// `@State` and the body read it, so every mouse movement rebuilt the whole
    /// wheel, both glass rings included (docs/investigation-wheel-submenu-lag.md).
    @State private var scratch = HoverScratch()
    /// While this is in the future, the pointer is treated as being on its way OUT
    /// to the open ring, and slices it crosses do not steal it.
    @State private var aimingUntil: Date?
    /// Scopes the one re-check scheduled for when the aim grace runs out.
    @State private var aimToken = 0
    /// id of the hovered child on the second ring (nil = none).
    /// Becomes true once the pointer has been within the ring at least once, so we only
    /// auto-hide on EXIT — not immediately when the wheel is clamped near a screen edge
    /// and the cursor starts outside the ring. Reset each time the wheel appears.
    @State private var enteredRing = false
    @State private var hoveredChild: String?
    /// Last hover location (view-`.local`), used by the `.ended` handler to tell a
    /// genuine outward exit from a spurious one: only a pointer that was actually
    /// at/past the ring's outer edge when the hover ended counts as leaving.
    /// Lives in `scratch` so that writing it does not redraw anything.
    private var lastHover: CGPoint? {
        get { scratch.lastHover }
        nonmutating set { scratch.lastHover = newValue }
    }
    /// Whether the pointer is out past the main ring. The one thing about the
    /// pointer's position that IS drawn (the open parent's softer tint), so it is
    /// observed — and written only when it flips.
    @State private var pointerPastMainRing = false
    /// The pointer, for the 3D ring only: it leans toward it, so it does need every
    /// movement. Never written on the other skins.
    @State private var donutPointer: CGPoint?
    /// The recommendations opened by themselves and are still what is open. They
    /// then stay while the pointer is in the centre or on an ordinary action,
    /// and give way to another group only when the pointer rests on it.
    @State private var openedByItself = false
    /// The pointer has moved far enough to mean it. Until then nothing on the
    /// second ring can be clicked: near a screen edge the ring can come up with
    /// the pointer already on it, and the third click of a triple click would
    /// run whatever is there.
    @State private var hasMoved = false
    /// The group the pointer is on while `openedByItself`, waited on.
    @State private var restingOn: String?

    /// Bumped on every fresh start, so the Core Animation second ring jumps to
    /// closed instead of folding the last popup's ring away (`SubmenuRingSpec`).
    @State private var ringResetToken = 0
    /// Donut skin only: the springs behind its tilt, unfold and highlights. Plain
    /// `@State`, not `@StateObject`, on purpose — this view must not re-render on
    /// every animation frame; only the donut's own overlay observes it.
    @State private var motion = DonutMotion()
    /// Whether the pointer is on the wheel at all (cleared only by a genuine exit),
    /// so the donut can settle back to flat once it has gone.
    @State private var pointerOnWheel = false
    /// The entrance, 0 → 1 (`appear`). Animated as a whole; everything that moves
    /// with it is worked out from this one number per frame (`AppearDriver`).
    @State private var appearT: Double = 1

    var body: some View {
        let d = canvas
        ZStack {
            if case .donut(let dividers) = skin {
                // One ray-marched scene draws both rings (and their shadow), so the
                // donut replaces the whole flat stack below rather than a layer of it.
                donutVisuals(dividers: dividers)
                    .allowsHitTesting(false)
            } else {
                // The submenu ring is drawn UNDER the main ring, so unfolding reads as
                // the second ring sliding out from beneath the first rather than being
                // pasted on top of it.
                submenuVisuals
                    .allowsHitTesting(false)

                // Decorative ring — strictly non-interactive. A wedge `Shape` fills the
                // whole square frame (it only DRAWS its sector), so if it hit-tested, the
                // topmost wedge would swallow every hover (the "stuck on 复制" bug). All
                // interaction lives on the dedicated clear layer below, never here.
                ringVisuals
                    .allowsHitTesting(false)
            }

            interactiveSurface
        }
        .frame(width: d, height: d)
        .onAppear {
            startFresh()
            playAppear(appear, speed: appearSpeed)
            openByItself(suggestionCue)
        }
        // A new show (or, in the settings preview, another entrance or speed).
        // The panel only orders its window out between popups, so when the last
        // popup ended on this ring the view is still here and `onAppear` does not
        // run: start fresh here too, or the last popup's open second ring folds
        // away as the ring comes back — its arc shrinking to a small ball that
        // fades (user 2026-12-09).
        // The entrance to play comes in through the changed value, NOT read off
        // `self`: this (pre-macOS 14) `onChange` can run with the view from BEFORE
        // the change, so in the settings preview, switching the entrance from A to
        // B played A (user 2026-12-09).
        .onChange(of: AppearCue(token: appearToken, style: appear, speed: appearSpeed, suggestions: suggestionCue)) { cue in
            startFresh()
            playAppear(cue.style, speed: cue.speed)
            openByItself(cue.suggestions)
        }
        // Other recommendations in a ring that stays up: the selection grew, or
        // a model answered.
        .onChange(of: suggestionCue) { cue in
            guard let group = cue.group else { return }
            if cue.opens, group.hasChildren {
                openByItself(cue)
            } else if group.hasChildren, hovered == group.id {
                openSubmenu(for: group, mid: middle(of: cue.index, count: cue.count))
            } else if expanded, submenu?.parentID == group.id {
                collapseSubmenu()
            }
        }
    }

    /// Re-arm the auto-hide and start closed, flat and unlit: for each fresh wheel,
    /// and for each new show of a wheel that stayed on screen.
    private func startFresh() {
        enteredRing = false
        pointerOnWheel = false
        motion.reset()
        submenu = nil
        expanded = false
        hovered = nil        // a stayed-on wheel would otherwise open with the last slice lit
        hoveredChild = nil
        settledAt = nil
        aimingUntil = nil
        scratch.aim.restart()
        scratch.aimRunParent = nil
        scratch.firstHover = nil
        openedByItself = false
        hasMoved = false
        restingOn = nil
        pointerPastMainRing = false
        donutPointer = nil
        ringResetToken &+= 1
        openToken &+= 1
        hitRegion?.outerRadius = 0
        // The 3D ring's rising side is drawn ~2pt past the flat edge at full tilt.
        hitRegion?.drawnOverhang = isDonut ? 4 : 0
    }

    /// Start the entrance from nothing. The ring is set to "not there yet" at once,
    /// with no animation, and only a moment later told to come in — by then the
    /// window is on screen, so the first frames of the motion are not spent behind
    /// a window that has not been ordered front yet (`PopBarPanel.show`).
    ///
    ///     3D ring:     only the entrances drawn from `WheelAppearFrame`; its own
    ///                  frame clock plays them (`DonutMotion.startAppear`)
    ///     Liquid ring: sweep and spin run on their own curves; the others run
    ///                  `appearT` evenly from 0 to 1 over their length, and
    ///                  `WheelAppearFrame` turns that back into seconds and eases
    private func playAppear(_ style: WheelAppear, speed rawSpeed: Double) {
        let speed = min(max(rawSpeed, 0.1), 1.25)
        if isDonut {
            motion.startAppear(style, speed: speed)
            appearT = 1
            return
        }
        guard skin == .liquid, style != .none else { appearT = 1; return }
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { appearT = 0 }
        // Normal speed: the sweep takes 0.67 s, the spin's spring responds in 0.61 s.
        // (These were 0.5 s / 0.46 s; the user found that too fast and picked three
        // quarters of that speed as normal.)
        let slow = 1 / speed
        let animation: Animation = {
            switch style {
            case .spin: return .spring(response: 0.613 * slow, dampingFraction: 0.8)
            case .sweep, .none: return .timingCurve(0.25, 0.6, 0.3, 1, duration: 0.667 * slow)
            case .bloom, .swell, .wash, .deal:
                return .linear(duration: WheelAppearFrame.duration(style) / (WheelAppearFrame.designRate * speed))
            }
        }()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
            withAnimation(animation) { appearT = 1 }
        }
    }

    /// How opaque the invisible backing has to be.
    ///
    /// Not zero, because a fully transparent window pixel is not the window's: a
    /// click on it goes to whatever is behind. Kept as low as it can be, and — more
    /// importantly — never painted anywhere the ring does not already cover, because
    /// anywhere else it IS visible: two parts in 255 still reads as a grey film on a
    /// dark backdrop.
    private var backingOpacity: Double { 0.008 }

    /// The single interactive surface. The wheel is ONE control: which slice (or
    /// which child on the second ring) the pointer is on is resolved from its
    /// angle + radius in `hit(at:)`, so hover and tap always agree with what's
    /// drawn, on both rings.
    ///
    /// The bands are PAINTED here (a near-invisible fill) rather than `Color.clear`
    /// so the NSWindow has real, non-transparent backing pixels across them.
    /// Without that, the window server passes a mouse-DOWN straight THROUGH to the
    /// app behind before our `hitTest` ever runs — which is exactly why the Liquid
    /// Glass skin's clicks fell through (its `.glassEffect` is composited server-
    /// side and leaves the app backing clear; hover still worked because tracking
    /// areas aren't subject to click-through).
    private var interactiveSurface: some View {
        let d = canvas
        return ZStack {
            // EXACTLY the ring band, never a point further. Anything painted past
            // the ring's outer edge is not covered by anything and the user sees it —
            // a faint ring in the seam, plainly visible on a dark backdrop.
            //
            // Which is why the seam is NOT covered, even though the pointer crossing
            // it is what ends the hover: an event landing on a window pixel with
            // nothing painted in it is not ours to receive. That is handled where it
            // does no harm instead — an exit reported while the pointer is still
            // demonstrably on the wheel is ignored outright (see the hover `.ended`
            // branch), so the ring stays open, the child stays lit, and hover picks
            // up again by itself about seven milliseconds later on the far side.
            Annulus(innerRadius: layout.innerRadius, outerRadius: layout.outerRadius)
                .fill(Color.white.opacity(backingOpacity), style: FillStyle(eoFill: true))
            // Same treatment for the open submenu, painted to the ARC only so the
            // transparent space around it stays click-through.
            if let open = submenu, expanded {
                submenuShape(open).fill(Color.white.opacity(backingOpacity))
            }
        }
        // Tracked (hit-tested + hover) as a FULL disc out to the wheel's widest
        // reach — deliberately NOT the same hollow shape the fill paints. If the
        // tracked shape had the same hole, sliding from the ring back toward the
        // centre would cross a shape boundary and SwiftUI would report the hover as
        // "ended" — indistinguishable from actually exiting past the outer edge
        // (this was the bug: centre → ring → centre falsely auto-hid the wheel).
        // Making the hole part of the SAME tracked region means `.ended` only ever
        // fires on a genuine outward exit. `innerRadius: 0` makes `Annulus` act as a
        // plain disc; taps that land in the hole still no-op below (`hit(at:)`
        // returns `.hole` there), and real clicks never reach here anyway — AppKit's
        // own ring-only hit-test (`FirstMouseHostingView`) already excludes the hole
        // so they pass through to the app behind.
        .contentShape(Annulus(innerRadius: 0, outerRadius: trackedReach), eoFill: true)
        .onContinuousHover(coordinateSpace: .local) { phase in
            switch phase {
            case .active(let loc):
                // Anywhere within the wheel's reach (band OR hole) counts as "on the
                // wheel". Arm only once the pointer has actually been here, so a
                // wheel clamped near a screen edge — where the cursor can start
                // outside it — doesn't vanish on appear.
                if !enteredRing { enteredRing = true }
                if !pointerOnWheel { pointerOnWheel = true }
                lastHover = loc
                if !hasMoved {
                    if let first = scratch.firstHover {
                        if hypot(loc.x - first.x, loc.y - first.y) > 20 { hasMoved = true }
                    } else {
                        scratch.firstHover = loc
                    }
                }
                if isDonut { donutPointer = loc }
                let past = hypot(loc.x - d / 2, loc.y - d / 2) > layout.outerRadius
                if past != pointerPastMainRing { pointerPastMainRing = past }
                updateAim(at: loc)
                let result = hit(at: loc)
                apply(result)
            case .ended:
                // How far the wheel can reach AT ALL — not how far it happens to
                // reach this instant.
                //
                // Hovering a group means its ring is coming out, so the pointer
                // heading outward is heading somewhere that will be part of the
                // wheel. Asking whether the ring is out YET made the answer depend
                // on a race: push out during the moment between the hover and the
                // ring appearing and the pointer was judged against the first ring's
                // edge, which it had already passed. Judging it against the widest
                // the wheel can ever be has no such moment — and it is the same
                // number the hover tracking itself uses, so "inside the tracked
                // area" and "on the wheel" can no longer disagree.
                let reach = trackedReach
                // Only auto-hide on a GENUINE outward exit: the pointer's last
                // tracked position must be at/past the wheel's outer edge.
                // `onContinuousHover` tracks the whole square frame and ALSO fires
                // `.ended` spuriously while the pointer is still well inside the
                // wheel — notably when the ring is recycled/rebuilt for a new
                // selection (a view/tracking-area teardown, not a real exit).
                // Logging the exit distance proved the split: false exits sit well
                // inside the edge, real ones at or past it.
                //
                // The edge is whatever the wheel reaches NOW. It used to be the main
                // ring's outer radius always, which was right while there was only
                // one ring and wrong the moment a second one opened outside it: with
                // a group open the wheel genuinely reaches ~58 points further, so
                // every spurious exit out there — including one in the transparent
                // seam BETWEEN the rings, two points past the old line — was read as
                // "they left" and took the whole wheel down, mid-reach for a child.
                // Measured: an exit reported at r=117.8 with the submenu open and the
                // pointer not moving.
                // Where the cursor IS, asked of AppKit — not where this view last
                // saw it. Hover only reports on a sample, so the last one before an
                // exit sits up to a frame of travel inside the edge, and a brisk
                // flick away leaves it far enough inside to read as "still here".
                // Measured before this: four exits in thirty-two were misread that
                // way and left the wheel on screen with a frozen highlight until
                // something else replaced it. The fallback is the old guess, for the
                // case where the panel is gone by the time this runs.
                let c = d / 2
                let exitDist = hitRegion?.cursorRadius?()
                    ?? lastHover.map { hypot($0.x - c, $0.y - c) }
                    ?? 0
                let genuineExit = exitDist >= reach
                // A spurious exit changes NOTHING. It used to tear the hover state
                // down and fold the submenu away regardless, and only the auto-hide
                // was gated on this — which is why, once the wheel stopped vanishing,
                // the symptom became "the second ring appears and instantly goes
                // away again": the teardown was still running, and with the ring gone
                // every position past the main ring then read as off the wheel, so it
                // could not come back either. Measured: exits reported at r≈117 with
                // the pointer moving steadily outward and not going anywhere near the
                // real edge at 174.
                guard genuineExit else { break }
                pointerOnWheel = false

                // A real exit, but not acted on yet: nothing is torn down until the
                // grace has run out, so a pointer that overshot and came straight
                // back finds the wheel exactly as it left it — same group open, same
                // child under the cursor.
                hovered = nil
                hoveredChild = nil
                scratch.aim.restart()
                scratch.aimRunParent = nil
                collapseSubmenu()
                if autoHideOnExit && enteredRing { onExitRing() }
            }
        }
        .gesture(SpatialTapGesture(coordinateSpace: .local).onEnded { ev in
            switch hit(at: ev.location) {
            case .child(let i):
                if let open = submenu, open.children.indices.contains(i) {
                    onAction(open.children[i])
                }
            case .parent(let i):
                // A group of kind `.group` runs nothing — tapping it just leaves
                // its ring open. Any other group is an action too: tapping runs it.
                if actions[i].kind != .group { onAction(actions[i]) }
            case .hole, .keep, .outside:
                break
            }
        })
    }

    // MARK: - Donut (3D)

    private var isDonut: Bool {
        if case .donut = skin { return true }
        return false
    }

    /// Everything the donut needs to know about the wheel's state, as one value.
    private var donutTargets: DonutTargets {
        var t = DonutTargets()
        t.pointer = pointerOnWheel ? donutPointer : nil
        if let id = hovered {
            t.hoveredIndex = actions.firstIndex { $0.id == id }
            t.parentSoft = pointerOnSecondRing(of: id)
        }
        t.expanded = expanded
        if let open = submenu {
            t.subMidDegrees = open.midDegrees
            t.subCount = open.children.count
            t.subSpanDegrees = open.plan.span
            t.subFull = open.plan.isFullRing
            if let c = hoveredChild { t.hoveredChild = open.children.firstIndex { $0.id == c } }
        }
        return t
    }

    /// DONUT: a ray-marched ring (and second ring) drawn by Metal, with the icons and
    /// names laid over it at their PROJECTED positions — moved with the tilt, never
    /// skewed by it, so the text stays as crisp as on the flat skins. Glass puts the
    /// system blur underneath, cut to the ring's projected outline.
    private func donutVisuals(dividers: Bool) -> some View {
        let d = canvas
        let dark = isDark
        // The glass itself never goes dark: that is left to the system's adaptive
        // glass underneath, which darkens over dark content by itself. (A dark
        // surface of our own made the ring grey — the user tried every variant.)
        let surfaceDark = false
        // All of it is drawn in a mouse-transparent window under the popup: see
        // `DonutLayerWindow` for why drawing it here would swallow every click in
        // the wheel's square, the hole included.
        let appearance = NSAppearance(named: surfaceDark ? .darkAqua : .aqua)
        let scene = ZStack {
            DonutMotionReader(motion: motion) { m in donutGlass(m, dark: surfaceDark, side: d) }
            DonutRingView(motion: motion, targets: donutTargets,
                          surfaceDark: surfaceDark, pageDark: dark, dividers: dividers,
                          canvas: d, layout: layout, sliceCount: actions.count)
                .frame(width: d, height: d)
            DonutMotionReader(motion: motion) { m in donutGlyphs(m, surfaceDark: surfaceDark) }
        }
        .frame(width: d, height: d)
        // Every bit of motion here is driven frame by frame from `DonutMotion`. The
        // wheel changes its state inside `withAnimation(openSpring)`, and letting
        // SwiftUI animate the same things on top made switching groups leave the
        // previous group's names fading out on the far side of the wheel.
        .transaction { $0.animation = nil }
        return Group {
            if drawsDonutInline {
                DonutInlineLayer(appearance: appearance, content: scene)
            } else {
                DonutLayerWindow(appearance: appearance, content: scene)
            }
        }
        .frame(width: d, height: d)
    }

    /// The glass under the donut, faded with the entrance like the ring above it
    /// (its outline already follows the entrance's radii).
    private func donutGlass(_ m: DonutMotion, dark: Bool, side d: CGFloat) -> some View {
        let f = m.appearFrame
        return donutGlassBackdrop(m.outlinePath(), dark: dark, side: d)
            .mask {
                if let w = f?.washRadius { Self.washMask(radius: w, feather: f?.washFeather ?? 0, side: d) }
                else { Rectangle() }
            }
            .opacity(f?.opacity ?? 1)
    }

    /// What sits under the glass donut's lighting. On macOS 26 the system's own
    /// Liquid Glass, in its ADAPTIVE variant (`.regular`): it looks at what is behind
    /// it and darkens over dark content by itself. Tried against the alternatives on
    /// a half-dark, half-light test page: the clearest variant pinned light was grey
    /// over dark content, following the system's appearance was grey on both halves,
    /// and choosing light/dark from a screenshot of the backdrop was still grey over
    /// dark. Older systems, and toolchains without the macOS 26 SDK, keep the frost.
    @ViewBuilder
    private func donutGlassBackdrop(_ outline: Path, dark: Bool, side d: CGFloat) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            Color.clear
                .frame(width: d, height: d)
                .glassEffect(.regular, in: DonutPathShape(path: outline))
        } else {
            LiquidGlassBlur(dark: dark).frame(width: d, height: d).mask(outline)
        }
        #else
        // The frost follows the SURFACE, not the system: in dark mode the dark frost
        // alone turned the ring grey.
        LiquidGlassBlur(dark: dark).frame(width: d, height: d).mask(outline)
        #endif
    }

    /// The icons and names, laid out FLAT (where the flat wheel would put them) and
    /// then carried onto the tilted ring by one GPU transform per ring — the tube
    /// crest they sit on. Positioning each glyph per frame instead made SwiftUI snap
    /// every icon and every name to the pixel grid on its own: they shimmered while
    /// the ring moved, and a few pixels of mouse travel could step an icon without
    /// its name. Now each ring's glyphs are one flattened layer that moves as one.
    private func donutGlyphs(_ m: DonutMotion, surfaceDark: Bool) -> some View {
        let n = Double(max(actions.count, 1))
        let c = canvas / 2
        func flat(_ a: Double, _ r: Double) -> CGPoint {
            CGPoint(x: c + CGFloat(sin(a) * r), y: c - CGFloat(cos(a) * r))
        }
        // While the entrance plays, the icons follow it (`WheelAppearFrame`).
        let f = m.appearFrame
        return ZStack {
            ZStack {
                ForEach(Array(actions.enumerated()), id: \.element.id) { idx, action in
                    // clockwise from twelve; the spin turns them in from behind
                    let a = (Double(idx) + 0.5) * 2 * .pi / n + (f?.turn ?? 0) * .pi / 180
                    let hot = hovered == action.id
                    donutGlyph(action, hot: hot || isLit(action), soft: hot && pointerOnSecondRing(of: action.id), dark: surfaceDark)
                        .scaleEffect(f?.glyphScale(at: idx) ?? 1)
                        .blur(radius: CGFloat(f?.glyphBlur ?? 0))
                        .opacity((f?.glyphShown(at: idx) ?? 1) * (f?.opacity ?? 1) * shown(action))
                        .position(flat(a, f?.glyphRadius ?? m.tubeCentre))
                }
            }
            .frame(width: canvas, height: canvas)
            .drawingGroup()
            .projectionEffect(m.planeTransform(height: m.crest))

            if let open = submenu, let s = m.sub, !open.children.isEmpty {
                let step = s.span / Double(open.children.count)
                // From the plan, not from `step`: that one grows from nothing as the
                // ring unfolds, and the names would re-truncate on every frame.
                // At the radius the names are drawn at (below), once the ring is out.
                let childLabelWidth = layout.submenuLabelWidth(
                    stepDegrees: open.plan.step,
                    atRadius: layout.submenuMidRadius - layout.submenuThickness / 2 * 0.22)
                ZStack {
                    ForEach(Array(open.children.enumerated()), id: \.element.id) { j, child in
                        let a = s.mid - s.span / 2 + (Double(j) + 0.5) * step
                        donutGlyph(child, hot: hoveredChild == child.id, soft: false, dark: surfaceDark,
                                   labelWidth: childLabelWidth)
                            // A little inside the tube's midline: out on the second ring
                            // the lean carries the names outward the most, and at the
                            // midline they read as sliding off the outer edge.
                            .position(flat(a, s.centre - s.tube * 0.22))
                    }
                }
                .frame(width: canvas, height: canvas)
                .opacity(max(0, (m.unfold - 0.35) / 0.65))
                .drawingGroup()
                .projectionEffect(m.planeTransform(height: s.tube * DonutMotion.squash))
            }
        }
        .frame(width: canvas, height: canvas)
    }

    /// One slice's icon + name, painted like the liquid skin's (dark ink on the light
    /// surfaces, near-white on the dark ones, the brand gradient when hovered).
    /// `dark` is the SURFACE's darkness, not the system's — the light glass keeps its
    /// dark ink in dark mode.
    private func donutGlyph(_ action: PopBarActionConfig, hot: Bool, soft: Bool, dark: Bool,
                            labelWidth: CGFloat? = nil) -> some View {
        VStack(spacing: 2) {
            if layout.showIcons {
                ActionIconView(action, size: 15)
                    .frame(height: 18)
            }
            if layout.showLabels {
                sliceLabel(action, weight: hot ? .bold : .medium, maxWidth: labelWidth)
            }
        }
        .foregroundStyle(donutGlyphStyle(hot: hot, dark: dark).opacity(soft ? 0.55 : 1))
        .shadow(color: dark ? .black.opacity(0.55) : .white.opacity(0.6), radius: dark ? 1.5 : 2)
    }

    /// `glyphStyle`, but keyed on the surface: its hover gradient otherwise follows
    /// the system, and the lifted dark-mode blues wash out on a light surface.
    private func donutGlyphStyle(hot: Bool, dark: Bool) -> AnyShapeStyle {
        guard hot else { return glyphStyle(hot: false, dark: dark) }
        let c: (top: Color, bottom: Color) = dark
            ? (Color(red: 0.376, green: 0.647, blue: 0.980), Color(red: 0.133, green: 0.827, blue: 0.933))
            : (Color(red: 0.145, green: 0.388, blue: 0.922), Color(red: 0.024, green: 0.714, blue: 0.831))
        return AnyShapeStyle(LinearGradient(colors: [c.top, c.bottom], startPoint: .top, endPoint: UnitPoint(x: 0.35, y: 1)))
    }

    // MARK: - Visuals (skin-specific; geometry shared)

    @ViewBuilder
    private var ringVisuals: some View {
        ZStack {
            liquidVisuals   // .donut never gets here (see body)
            // With labels shown, a group says so with a › after its name (see
            // `sliceLabel`); only an icons-only ring still needs the rim tick.
            if !layout.showLabels { submenuTicks } else { openGroupPointer }
        }
    }

    /// While a group's second ring is open, a small triangle on that slice's outer
    /// edge points out at it: "this is where that ring came from". Only the open
    /// group gets one, so it never joins the resting ring.
    @ViewBuilder
    private var openGroupPointer: some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), usesLayerRing {
            layerGroupPointer
        } else {
            swiftUIGroupPointer
        }
        #else
        swiftUIGroupPointer
        #endif
    }

    #if compiler(>=6.2)
    @available(macOS 26.0, *)
    private var layerGroupPointer: some View {
        // The parent stays known while the ring folds away (`submenu` is kept), so
        // the pointer fades out where it was.
        let i = submenu.flatMap { open in actions.firstIndex { $0.id == open.parentID && marksGroup($0) } }
        let color = skin == .liquid ? NSColor(brandGradientColors.top).cgColor : NSColor.controlAccentColor.cgColor
        return RingPointerLayer(visible: expanded && i != nil,
                                degrees: i.map { angles($0).mid.degrees } ?? -90,
                                canvas: canvas, outerRadius: layout.outerRadius, color: color)
            .frame(width: canvas, height: canvas)
    }
    #endif

    @ViewBuilder
    private var swiftUIGroupPointer: some View {
        let d = canvas, o = layout.outerRadius
        if expanded, let id = submenu?.parentID, let i = actions.firstIndex(where: { $0.id == id && marksGroup($0) }) {
            let mid = angles(i).mid.degrees
            let pt = { (deg: Double, r: CGFloat) -> CGPoint in
                let a = deg * .pi / 180
                return CGPoint(x: d / 2 + cos(a) * r, y: d / 2 + sin(a) * r)
            }
            Path { p in
                p.move(to: pt(mid, o - 2))           // tip, just inside the rim
                p.addLine(to: pt(mid - 2.2, o - 7.5))
                p.addLine(to: pt(mid + 2.2, o - 7.5))
                p.closeSubpath()
            }
            .fill(skin == .liquid ? AnyShapeStyle(brandGradientColors.top) : AnyShapeStyle(Color.accentColor))
            .frame(width: d, height: d)
            .transition(.opacity)
        }
    }

    /// A slice's label. A group's name is followed by a ›, the way a macOS menu marks
    /// an item with a submenu: it reads at a glance, it moves with the text so it can
    /// never crowd an arc or edge of the ring, and it takes the hover paint with the
    /// name. The name truncates first; the › always stays.
    @ViewBuilder
    private func sliceLabel(_ action: PopBarActionConfig, weight: Font.Weight,
                            maxWidth: CGFloat? = nil) -> some View {
        HStack(spacing: 1) {
            Text(action.title)
                .lineLimit(1)
                .truncationMode(.tail)
            if marksGroup(action) {
                Text("›").opacity(0.7).layoutPriority(1)
            }
        }
        .font(.system(size: 9, weight: weight))
        .frame(maxWidth: maxWidth ?? layout.labelWidth)
    }

    /// A short mark at the outer edge of every slice that owns children, so it is
    /// visible which slices have a second ring to push out to. Nothing else on the
    /// wheel says so — without it a group looks like a dud action.
    private var submenuTicks: some View {
        let d = canvas
        return ForEach(Array(actions.enumerated()), id: \.element.id) { idx, action in
            if marksGroup(action) {
                let mid = angles(idx).mid.degrees
                let hot = expanded && submenu?.parentID == action.id
                RingSector(startAngle: .degrees(mid - 5.5), endAngle: .degrees(mid + 5.5),
                           innerRadius: layout.outerRadius - 5, outerRadius: layout.outerRadius - 2)
                    // Lit in the brand colour on this skin. Solid, not the gradient: this
                    // shape is framed to the whole canvas, so a gradient would resolve
                    // across the wheel and give each tick a different colour by position.
                    .fill(hot ? (skin == .liquid ? AnyShapeStyle(brandGradientColors.top) : AnyShapeStyle(Color.accentColor))
                              : AnyShapeStyle(tickColor))
                    .frame(width: d, height: d)
            }
        }
    }

    private var tickColor: Color {
        isDark ? Color.white.opacity(0.55)
               : Color(red: 0.10, green: 0.13, blue: 0.20).opacity(0.5)
    }

    /// LIQUID GLASS: on macOS 26+ this is the REAL system Liquid Glass material
    /// (`.glassEffect`) — genuinely translucent/refractive, clipped to a ring. On older
    /// systems it falls back to a hand-rolled translucent frost. Both adapt to the
    /// popup's appearance: dark-navy glyphs on the bright ring in light mode, near-white
    /// glyphs on the dark ring in dark mode. Matches the locked mockup
    /// `docs/popbar-wheel-liquid.html` (which previewed both variants).
    private var liquidVisuals: some View {
        AppearDriver(progress: appearT) { t in liquidVisuals(t) }
    }

    /// The Liquid ring `t` of the way through its entrance (1 = at rest, exactly
    /// the ring as it always was).
    ///
    ///     sweep:  the whole ring is there from the start, but faded out by a soft
    ///             mask that opens clockwise from the first slice's edge (twelve
    ///             o'clock). Neither end of the shown part has an edge: both fade to
    ///             clear (see `SweepReveal`), so there is no straight cut, no line,
    ///             no rim along a cut. No light rides along (tried: it read as a
    ///             white blob that drew the eye). A slice's icon and name come in,
    ///             from a blur, as the end passes its middle
    ///     spin:   the ring's radii grow to size while the dividers and icons turn
    ///             in from half a turn back; each icon turns the other way so it
    ///             stays upright, and they come in one after another
    ///
    /// The glass's SHAPE is always the full ring, so the glass only ever draws its
    /// rim along the ring's own inner and outer circles; the sweep only fades it.
    private func liquidVisuals(_ t: Double) -> some View {
        let d = canvas
        let rest = appear == .none || t == 1   // the spin's spring overshoots past 1 on purpose: that is its settle
        let sweep = !rest && appear == .sweep, spin = !rest && appear == .spin
        let grow: CGFloat = spin ? CGFloat(0.55 + 0.45 * t) : 1
        // Bloom, swell, wash and deal: `t` runs evenly through their length. (The
        // spin is drawn from `t` directly here: `t` is already its spring.)
        let fr = (rest || spin) ? nil : WheelAppearFrame.at(appear, seconds: t * WheelAppearFrame.duration(appear),
                                                  inner: Double(layout.innerRadius), outer: Double(layout.outerRadius))
        let o = fr.map { CGFloat($0.outer) } ?? layout.outerRadius * grow
        let ir = fr.map { CGFloat($0.inner) } ?? layout.innerRadius * grow
        let reveal = SweepReveal(t: min(max(t, 0), 1))
        let turn = spin ? -150 * (1 - t) : 0
        let band = AnyShape(RingShape(innerRadius: ir, outerRadius: o))
        return ZStack {
            ZStack {
                // NO drop shadow: a blurred ellipse behind a circular ring peeked out
                // unevenly and read as an irregular dark outline around the wheel.
                if !(sweep && t < 0.004) { liquidMaterial(in: band, side: o * 2) }

                // Dark mode: the macOS 26 Liquid Glass samples whatever sits behind the
                // popup, so over dark content the ring goes near-black and the glyphs lose
                // all contrast (the reported bug). A controlled dark scrim on the band
                // pins the ring to a predictable dark glass — light glyphs then read on ANY
                // backdrop, not just the one the glass happened to sample. Light mode keeps
                // the bright glass untouched. Masked to the annulus so the hollow centre
                // stays clear.
                if isDark {
                    Annulus(innerRadius: ir, outerRadius: o).fill(Color.black.opacity(LiquidInk.darkScrimOpacity), style: FillStyle(eoFill: true))
                        .frame(width: o * 2, height: o * 2)
                }

                if liquidDividers {
                    liquidDividerLines
                        .scaleEffect(grow)
                        .rotationEffect(.degrees(turn))
                        // Drawn rim to rim of the ring at rest: kept to the band while
                        // it is thinner than that.
                        .mask {
                            if fr != nil {
                                Annulus(innerRadius: ir, outerRadius: o).fill(style: FillStyle(eoFill: true))
                                    .frame(width: o * 2, height: o * 2)
                            } else { Rectangle() }
                        }
                }
            }
            .frame(width: d, height: d)
            .mask {
                if sweep { Rectangle().fill(reveal.gradient(reveal.alpha)).frame(width: d, height: d) }
                else if let w = fr?.washRadius { Self.washMask(radius: w, feather: fr?.washFeather ?? 0, side: d) }
                else { Rectangle() }
            }

            liquidIcons(t: rest ? 1 : reveal.iconProgress, sweep: sweep, spin: spin, grow: grow, turn: turn, frame: fr)
        }
        .frame(width: d, height: d)
        .opacity(fr?.opacity ?? 1)
    }

    /// The wash entrance's soft circle (`WheelAppearFrame.washRadius`), as a mask
    /// `side` points square centred on the ring: shown inside `radius - feather`,
    /// fading to nothing at `radius`.
    static func washMask(radius: Double, feather: Double, side: CGFloat) -> some View {
        let r = max(radius, 0.5), solid = max(radius - feather, 0) / r
        return Rectangle()
            .fill(RadialGradient(gradient: Gradient(stops: [.init(color: .white, location: 0),
                                                            .init(color: .white, location: solid),
                                                            .init(color: .clear, location: 1)]),
                                 center: .center, startRadius: 0, endRadius: CGFloat(r)))
            .frame(width: side, height: side)
    }

    /// The ring material: the real macOS 26 Liquid Glass where available, the frost
    /// fallback otherwise.
    @ViewBuilder
    private func liquidMaterial(in band: AnyShape, side: CGFloat) -> some View {
        let o = side / 2, ir = layout.innerRadius * side / (2 * layout.outerRadius)
        // `.glassEffect` only EXISTS in the macOS 26 SDK (Xcode 26 / Swift 6.2). A
        // runtime `#available` doesn't help the compiler resolve the symbol on older
        // SDKs, so gate it at compile time too — older toolchains build the fallback.
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            // Plain system Liquid Glass clipped to the ring — NO mask hacks (those
            // created the inner/outer lines + fuzzy edge). Whatever edge remains here
            // is the material's own.
            Color.clear
                .frame(width: o * 2, height: o * 2)
                .glassEffect(.regular, in: band)
        } else {
            liquidFrostFallback(o: o, ir: ir).mask(band)
        }
        #else
        liquidFrostFallback(o: o, ir: ir).mask(band)
        #endif
    }

    /// Pre-macOS-26 fallback: a translucent frosted ring with soft gradient depth +
    /// sheen + a masked specular hotspot (no borders).
    private func liquidFrostFallback(o: CGFloat, ir: CGFloat) -> some View {
        let tube = o - ir, mid = (o + ir) / 2
        let dark = isDark
        return ZStack {
            LiquidGlassBlur(dark: dark)
                .frame(width: o * 2, height: o * 2)
                .overlay(Color.white.opacity(dark ? 0.08 : 0.10))
                .mask(Annulus(innerRadius: ir, outerRadius: o).fill(style: FillStyle(eoFill: true)))
            Circle().fill(depthGradient).frame(width: o * 2, height: o * 2)
            Circle().fill(sheenGradient).frame(width: o * 2, height: o * 2)
                .mask(Annulus(innerRadius: ir, outerRadius: o).fill(style: FillStyle(eoFill: true)))
                // Overlay pops highlights on the bright glass; soft-light keeps the
                // dark ring from blowing out (mirrors the mockup's per-theme blend).
                .blendMode(dark ? .softLight : .overlay)
            Circle().fill(RadialGradient(colors: [.white.opacity(dark ? 0.55 : 0.95), .clear],
                                         center: .center, startRadius: 0, endRadius: tube * 0.85))
                .frame(width: tube * 1.7, height: tube * 1.7).blur(radius: 3).opacity(0.85)
                .offset(x: CGFloat(cos(-Double.pi * 0.62)) * mid,
                        y: CGFloat(sin(-Double.pi * 0.62)) * mid)
                .frame(width: o * 2, height: o * 2)
                .mask(Annulus(innerRadius: ir, outerRadius: o).fill(style: FillStyle(eoFill: true)))
        }
    }

    /// Icons + labels. Light mode: dark-navy ink with a soft white halo on the bright
    /// glass. Dark mode: near-white glyphs with a soft dark halo — the mockup's dark
    /// variant — so they stay legible on the system's dark Liquid Glass.
    /// Hairline dividers between the liquid ring's slices — drawn exactly like the
    /// second ring's (`SubmenuDividers`): the same colour and line width, and stopping
    /// a point short of each edge instead of running rim to rim, so the two rings'
    /// dividers read as one design.
    private var liquidDividerLines: some View {
        let n = max(actions.count, 1)
        let step = 360.0 / Double(n)
        return SubmenuDividers(start: -90, step: step, count: n > 1 ? n : 0,
                               innerRadius: layout.innerRadius, outerRadius: layout.outerRadius)
            .stroke(Color.primary.opacity(0.16), lineWidth: 0.75)
            .frame(width: canvas, height: canvas)
    }

    private func liquidIcons(t: Double, sweep: Bool, spin: Bool, grow: CGFloat, turn: Double,
                             frame fr: WheelAppearFrame? = nil) -> some View {
        let d = canvas, mid = fr.map { CGFloat($0.glyphRadius) } ?? layout.midRadius * grow
        let dark = isDark
        let n = Double(max(actions.count, 1))
        return ForEach(Array(actions.enumerated()), id: \.element.id) { idx, action in
            let a = angles(idx)
            let m = (a.mid.degrees + turn) * .pi / 180
            let hot = hovered == action.id || isLit(action)
            // How far this slice's own entrance has got, 0…1.
            let k: Double = {
                if sweep {   // as the middle of the sweep's soft leading end passes the slice's middle
                    let pass = (Double(idx) + 0.5) / n
                    return min(max((t - pass + 0.03) / 0.16, 0), 1)
                }
                if spin {    // one after another
                    let from = 0.12 + Double(idx) * 0.045
                    return min(max((t - from) / 0.35, 0), 1)
                }
                return fr?.glyphShown ?? 1
            }()
            let pop = sweep ? 0.55 + 0.45 * Self.backOut(k) : (spin ? 0.7 + 0.3 * k : (fr?.glyphScale ?? 1))
            VStack(spacing: 2) {
                if layout.showIcons {
                    ActionIconView(action, size: 15)
                        .frame(height: 18)
                }
                if layout.showLabels {
                    // selected = BOLD label (the only text change; non-selected stays medium)
                    sliceLabel(action, weight: hot ? .bold : .medium)
                }
            }
            // While the pointer is out on this slice's second ring, the slice is the
            // open parent rather than the thing under the pointer: a softer tint.
            // Dim the paint, not the view: a view-level opacity also thins the halo
            // below and lets it show through the glyphs.
            .foregroundStyle(glyphStyle(hot: hot, dark: dark)
                .opacity(hot && pointerOnSecondRing(of: action.id) ? 0.55 : 1))
            // Halo lifts the glyphs off the glass: a white glow on the bright ring,
            // a soft dark glow on the dark ring (mirrors the mockup's per-theme
            // text-shadow — light: white .6, dark: black .55).
            .shadow(color: dark ? .black.opacity(0.55) : .white.opacity(0.6),
                    radius: dark ? 1.5 : 2)
            // NO scaleEffect on hover — selecting a slice must NOT enlarge it (per the
            // user). The one below is the entrance only, and is exactly 1 at rest.
            .scaleEffect(pop)
            .blur(radius: sweep ? (1 - k) * 4 : CGFloat(fr?.glyphBlur ?? 0))
            .opacity(k * shown(action))
            .position(x: d / 2 + cos(m) * mid, y: d / 2 + sin(m) * mid)
        }
    }

    /// Ease-out with a small overshoot, 0…1 → 0…1 (a pop that settles).
    private static func backOut(_ x: Double) -> Double {
        let c = 2.0, y = x - 1
        return 1 + (c + 1) * y * y * y + c * y * y
    }

    /// Whether the pointer is out past the main ring while `id`'s second ring is open.
    /// Judged from where the pointer is, not from `hoveredChild`: that is cleared
    /// whenever the pointer crosses a divider or waits out the unfold, which made
    /// the parent's tint flicker between soft and full.
    private func pointerOnSecondRing(of id: String) -> Bool {
        expanded && submenu?.parentID == id && pointerPastMainRing
    }

    /// Glyph paint for the liquid ring, per appearance (`docs/popbar-wheel-liquid.html`
    /// tokens). Resting: dark-navy ink in light mode, near-white in dark mode, so
    /// nothing washes out on the glass. Hovered: QDuo's brand gradient — that, with
    /// the bold label, IS the hover mark on this skin. (A dot used to do the job;
    /// wherever it sat it crowded a label or an arc. The system accent colour came
    /// next, but it follows whatever the user picked in System Settings and does not
    /// always sit well on the cool glass; the brand colours always do.)
    private func glyphStyle(hot: Bool, dark: Bool) -> AnyShapeStyle {
        LiquidInk.glyph(hot: hot, dark: dark)
    }

    private var brandGradient: LinearGradient { LiquidInk.brandGradient(dark: isDark) }

    private var brandGradientColors: (top: Color, bottom: Color) { LiquidInk.brandColors(dark: isDark) }

    private var depthGradient: RadialGradient {
        let o = layout.outerRadius, ir = layout.innerRadius, tube = o - ir, mid = layout.midRadius
        // Cross-section edges + mid highlight, per appearance (mockup `edge`/`edge2`/
        // `midGlow`). Light: cool blue-grey rims. Dark: near-black rims so the tube
        // reads as recessed glass, with a fainter white mid-line.
        let edge  = isDark ? Color(red: 0.03, green: 0.05, blue: 0.09).opacity(0.66)
                           : Color(red: 0.35, green: 0.45, blue: 0.63).opacity(0.30)
        let edge2 = isDark ? Color(red: 0.02, green: 0.04, blue: 0.07).opacity(0.70)
                           : Color(red: 0.31, green: 0.39, blue: 0.59).opacity(0.34)
        let midGlow = Color.white.opacity(isDark ? 0.14 : 0.34)
        return RadialGradient(gradient: Gradient(stops: [
            .init(color: .clear, location: max(0, (ir - 1) / o)),
            .init(color: edge, location: (ir + 1.5) / o),
            .init(color: .clear, location: (ir + tube * 0.34) / o),
            .init(color: midGlow, location: mid / o),
            .init(color: .clear, location: (o - tube * 0.32) / o),
            .init(color: edge2, location: (o - 1) / o),
            .init(color: .clear, location: 1),
        ]), center: .center, startRadius: 0, endRadius: o)
    }

    private var sheenGradient: RadialGradient {
        let o = layout.outerRadius
        // Top-down specular sheen, dimmer in dark mode (mockup: top white .75 → .5).
        return RadialGradient(gradient: Gradient(stops: [
            .init(color: .white.opacity(isDark ? 0.50 : 0.70), location: 0),
            .init(color: .white.opacity(isDark ? 0.06 : 0.10), location: 0.42),
            .init(color: .clear, location: 0.70),
        ]), center: UnitPoint(x: 0.5, y: 0.06), startRadius: 0, endRadius: o * 1.25)
    }

    // MARK: - Geometry (shared by both skins)

    /// What the point `p` (in the view's local space) is over. One resolver for
    /// BOTH rings, so hover, tap and drawing can never disagree.
    private enum WheelHit {
        /// The hollow centre.
        case hole
        /// A slice of the main ring.
        case parent(Int)
        /// A child on the open submenu ring.
        case child(Int)
        /// Still on the wheel, but on no slice — change nothing. This is what keeps
        /// the seam between the two rings, and the empty space past the ends of a
        /// short submenu arc, from slamming the submenu shut under the pointer.
        case keep
        /// Off the wheel entirely.
        case outside
    }

    private func hit(at raw: CGPoint) -> WheelHit {
        // The donut leans toward the pointer, so what is under the pointer is read
        // off the ring the user is looking at — un-projected through the current
        // tilt onto the tube's crest — and only then run through the flat geometry.
        let p = isDonut ? motion.unproject(raw, height: motion.crest) : raw
        let c = canvas / 2
        let dx = p.x - c, dy = p.y - c
        let dist = (dx * dx + dy * dy).squareRoot()

        if dist < layout.innerRadius { return .hole }

        if dist <= layout.outerRadius {
            let n = actions.count
            guard n > 0 else { return .keep }
            let step = 360.0 / Double(n)
            // atan2 here matches the wedge drawing: 0° = +x (right), +clockwise (y-down).
            // Slices start at the top (−90°), so shift the angle by +90 before bucketing.
            var rel = atan2(dy, dx) * 180 / .pi + 90
            rel.formTruncatingRemainder(dividingBy: 360)
            if rel < 0 { rel += 360 }
            return .parent(min(Int(rel / step), n - 1))
        }

        guard expanded, let open = submenu else { return .outside }
        // The transparent seam between the two rings: crossing it on the way out to
        // a child must not read as leaving.
        if dist <= layout.submenuInnerRadius { return .keep }
        if dist <= layout.submenuOuterRadius + layout.overshootSlack {
            // NOT while the ring is still moving. `plan` describes the ring once it
            // has finished unfolding, but for the third of a second it spends
            // growing out — or travelling to another group — the wedges are drawn
            // somewhere else entirely: narrower, tucked further in, and packed
            // around the axis. Answering from the finished plan during that window
            // hands back a child the pointer is nowhere near, and a click then runs
            // THAT action. So the second ring simply isn't live until it has
            // settled; `scheduleSettleCheck` re-asks the moment it is, so a pointer
            // that arrived early and stopped still lights up on its own.
            guard let settled = settledAt, Date() >= settled else { return .keep }
            if openedByItself, !hasMoved { return .keep }
            // Same frame the plan is built in: degrees where −90 is twelve o'clock.
            let degrees = atan2(dy, dx) * 180 / .pi
            if let i = open.plan.index(atDegrees: degrees) { return .child(i) }
            return .keep
        }
        return .outside
    }

    /// How long a single outward sample keeps other slices from stealing the ring.
    /// Renewed by every further outward sample, so it is a grace period, not a
    /// lockout: stop moving, or turn back, and it lapses.
    ///
    /// 0.3s is the same figure `jQuery-menu-aim` uses (its `DELAY`), which is the
    /// implementation of this trick that came out of taking Amazon's mega-menu
    /// apart — so it is a number with some mileage on it rather than a guess.
    private var aimGrace: TimeInterval { 0.3 }

    /// Decide whether the pointer is currently ON ITS WAY to the open ring.
    ///
    /// This is the radial version of the trick Amazon's mega-menu uses (the "aim
    /// triangle"): a submenu sits further out than the thing that opened it, so
    /// reaching a child on the far side of the arc means cutting diagonally across
    /// the slices in between. Judging each slice the moment the pointer touches it
    /// closes the ring under the user's hand, every time, for the crime of taking
    /// the short route.
    ///
    /// A ring makes the test simpler than a rectangle does. Two things together
    /// mean "heading out there": the pointer is getting FURTHER from the centre,
    /// and it is pointed somewhere within the arc's own angular span (plus a little
    /// slack for corner-cutting). While both hold, whatever slice it crosses is
    /// passed through rather than acted on.
    ///
    /// The grace period is the escape hatch, and it is why this cannot trap anyone:
    /// it only ever renews while the pointer keeps moving outward. Pause on another
    /// group, or turn back toward the centre, and it lapses within
    /// `aimGrace` — and a check scheduled for that moment re-reads the position, so
    /// a pointer that stopped does not have to be nudged to take effect.
    private func updateAim(at point: CGPoint) {
        let c = canvas / 2
        let centre = CGPoint(x: c, y: c)
        // Keyed on the open ring rather than done inside `openSubmenu`, because that
        // is called on every hover over an already-open group and no-ops; restarting
        // the run there would restart it on every sample and nothing could ever add
        // up. `expanded` is part of the key because `collapseSubmenu` deliberately
        // KEEPS `submenu` set while the ring folds away.
        let openRing = expanded ? submenu?.parentID : nil
        if scratch.aimRunParent != openRing {
            scratch.aimRunParent = openRing
            scratch.aim.restart()
        }
        let reaching = scratch.aim.isReaching(to: point, at: Date(), centre: centre)

        guard reaching, expanded, let open = submenu else { return }
        // …and aimed at the arc that is actually open, not away from it.
        let degrees = atan2(point.y - c, point.x - c) * 180 / .pi
        guard open.plan.contains(degrees: degrees, tolerance: 12) else { return }

        aimingUntil = Date().addingTimeInterval(aimGrace)
        aimToken &+= 1
        let token = aimToken
        DispatchQueue.main.asyncAfter(deadline: .now() + aimGrace + 0.02) {
            guard aimToken == token, expanded, let point = lastHover else {
                return
            }
            apply(hit(at: point))
        }
    }

    /// Whether a hover on `id` should be ignored because the pointer is only
    /// passing over it on its way to the open ring.
    private func isPassingThrough(_ id: String) -> Bool {
        guard expanded, let open = submenu, open.parentID != id else { return false }
        guard let until = aimingUntil else { return false }
        return Date() < until
    }

    /// Apply a hover result to the two highlight states + the submenu.
    private func apply(_ result: WheelHit) {
        if openedByItself, applyWhileOpen(result) { return }
        switch result {
        case .parent(let i):
            guard actions.indices.contains(i) else { return }
            let action = actions[i]
            onPointAtSuggestions(action.hasSuggestion)
            // Cutting the corner toward a child: this slice is on the way, not the
            // destination. Leave everything as it is.
            if isPassingThrough(action.id) {
                return
            }
            if hovered != action.id { hovered = action.id }
            if hoveredChild != nil { hoveredChild = nil }
            if action.hasChildren {
                openSubmenu(for: action, at: i)
            } else {
                collapseSubmenu()
            }
        case .child(let i):
            guard let open = submenu, open.children.indices.contains(i) else { return }
            let id = open.children[i].id
            if hoveredChild != id { hoveredChild = id }
        case .keep:
            if hoveredChild != nil { hoveredChild = nil }
        case .hole, .outside:
            if hovered != nil { hovered = nil }
            if hoveredChild != nil { hoveredChild = nil }
            collapseSubmenu()
        }
    }

    /// The pointer while the recommendations are out by themselves. False: the
    /// usual rules apply.
    ///
    ///     in the centre, on an ordinary action → they stay; the action lights up
    ///     on another group                     → they stay while the pointer is
    ///                                            passing; after it rested there for
    ///                                            a moment that group takes the ring
    ///     on "Recommended" or its actions      → as usual
    private func applyWhileOpen(_ result: WheelHit) -> Bool {
        guard let group = submenu?.parentID else { return false }
        switch result {
        case .parent(let i):
            guard actions.indices.contains(i), actions[i].id != group else { restingOn = nil; return false }
            let action = actions[i]
            onPointAtSuggestions(false)
            if hovered != action.id { hovered = action.id }
            if hoveredChild != nil { hoveredChild = nil }
            guard action.hasChildren else { restingOn = nil; return true }
            guard restingOn != action.id else { return true }
            restingOn = action.id
            let token = ringResetToken
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
                guard ringResetToken == token, openedByItself, restingOn == action.id, let point = lastHover,
                      case .parent(i) = hit(at: point) else { return }
                openedByItself = false
                restingOn = nil
                openSubmenu(for: action, at: i)
            }
            return true
        case .child:
            restingOn = nil
            onPointAtSuggestions(true)
            if hovered != group { hovered = group }
            return false
        case .hole, .keep, .outside:
            restingOn = nil
            onPointAtSuggestions(false)
            if hovered != nil { hovered = nil }
            if hoveredChild != nil { hoveredChild = nil }
            return true
        }
    }

    /// Unfold the recommendations without being pointed at.
    private func openByItself(_ cue: SuggestionCue) {
        guard cue.opens, let group = cue.group, group.hasChildren else { return }
        // Another group is open under the pointer: that is what is wanted.
        if expanded, let open = submenu, open.parentID != group.id { return }
        openedByItself = true
        openSubmenu(for: group, mid: middle(of: cue.index, count: cue.count))
    }

    private func openSubmenu(for action: PopBarActionConfig, at index: Int) {
        openSubmenu(for: action, mid: angles(index).mid.degrees)
    }

    private func openSubmenu(for action: PopBarActionConfig, mid target: Double) {
        // Tell AppKit the wheel now occupies the wider disc, so a click on a child
        // lands on us instead of falling through to the app behind.
        hitRegion?.outerRadius = layout.submenuOuterRadius

        if expanded, let current = submenu {
            // Already out: travel to the new group the SHORT way round.
            let next = makeSubmenu(action, mid: current.midDegrees + shortWay(from: current.midDegrees, to: target))
            if submenu != next {
                moveRing { submenu = next }
                armSettle()
            }
            return
        }

        // Still visibly folding away at the previous group (the pointer crossed a
        // plain slice on its way here and the spring has not settled): carry the
        // ring ACROSS rather than snapping the leftover to the new axis, which would
        // read as it teleporting mid-fade.
        if let current = submenu, let at = collapsedAt,
           Date().timeIntervalSince(at) < 0.35, !current.children.isEmpty {
            let next = makeSubmenu(action, mid: current.midDegrees + shortWay(from: current.midDegrees, to: target))
            openToken &+= 1
            moveRing {
                submenu = next
                expanded = true
            }
            armSettle()
            return
        }

        // Folded and settled: put it in place FIRST — invisible, zero width, already
        // on this slice's axis — and unfold on the NEXT pass. Doing both at once
        // would make the ring travel from wherever the last group was while it
        // grew, so it would appear to slide in from across the wheel.
        let next = makeSubmenu(action, mid: target)
        if submenu != next { submenu = next }
        openToken &+= 1
        let token = openToken
        DispatchQueue.main.async {
            // Cancelled if the pointer moved off (collapse bumps the token) or moved
            // to a different group (which schedules its own).
            guard openToken == token, let open = submenu, !open.children.isEmpty else { return }
            moveRing { expanded = true }
            armSettle()
        }
    }

    /// How long the ring keeps moving after it is told to. The spring is
    /// `response: 0.36, dampingFraction: 0.9`, which is done well inside this.
    private var settleDelay: TimeInterval { 0.45 }

    /// Mark the ring as "still moving", then re-run the hit test once it isn't.
    ///
    /// The second half matters: hover only reports when the pointer MOVES, so
    /// someone who pushed out onto a child early and stopped there would sit on an
    /// unlit wedge until they jiggled the mouse.
    private func armSettle() {
        openToken &+= 1
        let token = openToken
        settledAt = Date().addingTimeInterval(settleDelay)
        DispatchQueue.main.asyncAfter(deadline: .now() + settleDelay + 0.02) {
            guard openToken == token, expanded, let point = lastHover else {
                return
            }
            apply(hit(at: point))
        }
    }

    /// Signed turn from `from` to `to`, always the shorter way round (±180° at most).
    ///
    /// The result is ADDED to the current axis rather than replacing it, which keeps
    /// the angle "unwrapped" — it may run past ±180. That is the whole point:
    /// SwiftUI interpolates the raw number, so handing it a wrapped angle (e.g. 258
    /// when the ring sits at −6) would make the ring travel 264° the wrong way round
    /// instead of 96° the short way.
    ///
    /// Shortest-turn matches the hand, not just the maths: a straight pointer move
    /// between two slices is a chord, and a chord always subtends the MINOR arc, so
    /// the angle it sweeps is the short way round by construction.
    private func shortWay(from: Double, to: Double) -> Double {
        var delta = (to - from).truncatingRemainder(dividingBy: 360)
        if delta > 180 { delta -= 360 }
        if delta < -180 { delta += 360 }
        return delta
    }

    private func makeSubmenu(_ action: PopBarActionConfig, mid: Double) -> OpenSubmenu {
        OpenSubmenu(parentID: action.id,
                    midDegrees: mid,
                    children: action.children,
                    plan: SubmenuPlan(count: action.children.count,
                                      midDegrees: mid,
                                      stepDegrees: layout.submenuStepDegrees(count: action.children.count)))
    }

    /// Fold the submenu shut. `submenu` is deliberately KEPT: the ring animates back
    /// under the main ring, and clearing it here would make it vanish instead.
    private func collapseSubmenu() {
        openedByItself = false
        restingOn = nil
        openToken &+= 1   // cancel an open that was scheduled for the next pass
        if expanded {
            collapsedAt = Date()
            moveRing { expanded = false }
        }
        settledAt = nil
        aimingUntil = nil
        aimToken &+= 1    // cancel an aim re-check scheduled for a ring that is now shut
        hitRegion?.outerRadius = 0
    }

    /// Angular span of slice `i`: equal divisions starting at the top (−90°), going
    /// clockwise (SwiftUI's y-down space). `mid` is where its icon/label sits.
    private func angles(_ i: Int) -> (start: Angle, end: Angle, mid: Angle) {
        let n = max(actions.count, 1)
        let step = 360.0 / Double(n)
        let base = -90.0 + Double(i) * step
        let g = gapDegrees(step)
        return (.degrees(base + g / 2), .degrees(base + step - g / 2), .degrees(base + step / 2))
    }

    /// The middle of slice `index` of `count`, as `angles` has it.
    private func middle(of index: Int, count: Int) -> Double {
        -90 + (Double(index) + 0.5) * 360 / Double(max(count, 1))
    }

    /// Clamp the gap so it can never exceed the slice itself (avoids inverted wedges
    /// at large gap + many slices).
    private func gapDegrees(_ step: Double) -> Double {
        min(layout.gapDegrees, step * 0.8)
    }

    // MARK: - Submenu ring (second level)

    /// The submenu on screen: which slice opened it, the axis it is centred on, and
    /// the children to draw. Held by value so the ring can finish folding shut after
    /// the pointer has already moved somewhere else.
    struct OpenSubmenu: Equatable {
        var parentID: String
        var midDegrees: Double
        var children: [PopBarActionConfig]
        var plan: SubmenuPlan
    }

    /// "Recommended" counts with nothing in it: something may come, and the
    /// ring must not change its size for it.
    private var hasSubmenus: Bool { actions.contains { $0.hasChildren || $0.isSuggestGroup } }

    /// Whether a slice says that it has others inside it. The recommendations next
    /// to the first one are its equals, not its contents: with a › on "Translate"
    /// the other one looked like a part of it (user 2027-01-01).
    private func marksGroup(_ action: PopBarActionConfig) -> Bool { action.hasChildren && !action.hasSuggestion }

    /// "Recommended" is lit with something in it, and pale with nothing.
    private func isLit(_ action: PopBarActionConfig) -> Bool { action.hasSuggestion }
    private func shown(_ action: PopBarActionConfig) -> Double { action.isSuggestGroup && !action.hasSuggestion ? 0.35 : 1 }

    /// The square the wheel draws into — wide enough for the submenu whenever any
    /// action owns one (see `WheelLayout.expandedDiameter` for why it is not resized
    /// on the fly).
    private var canvas: CGFloat { hasSubmenus ? layout.expandedDiameter : layout.diameter }

    /// How far hover tracking reaches. Always the full disc when submenus exist, so
    /// pushing out from a slice onto its children never crosses a tracking boundary.
    private var trackedReach: CGFloat {
        hasSubmenus ? layout.submenuOuterRadius + layout.overshootSlack : layout.outerRadius
    }

    /// The spring the second ring moves with. One value, read by both SwiftUI (the
    /// state changes) and the Core Animation ring (which runs it ahead of time).
    private static let ringSpring = RingSpring(response: 0.36, dampingFraction: 0.9)
    private var openSpring: Animation {
        .spring(response: Self.ringSpring.response, dampingFraction: Self.ringSpring.dampingFraction)
    }

    /// Whether the second ring (and the open group's pointer) are drawn by Core
    /// Animation: macOS 26 and later, every skin but the 3D one.
    private var usesLayerRing: Bool {
        guard !isDonut else { return false }
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) { return true }
        #endif
        return false
    }

    /// Change the second ring's state. The SwiftUI ring needs that inside
    /// `withAnimation`; the Core Animation ring must NOT get it, because SwiftUI
    /// would then animate everything else that reads this state too — the
    /// invisible click backing, the pointer — and an animation of anything at all
    /// makes SwiftUI redraw the whole wheel on every frame.
    private func moveRing(_ change: () -> Void) {
        if usesLayerRing { change() } else { withAnimation(openSpring, change) }
    }

    /// The arc at its fully-open size. Used ONLY to paint the invisible click
    /// backing, which deliberately does not animate: the ring must be clickable the
    /// moment it starts coming out, and at `backingOpacity` there is nothing to see.
    private func submenuShape(_ open: OpenSubmenu) -> RoundedRingSector {
        RoundedRingSector(startAngle: open.plan.start,
                          endAngle: open.plan.start + open.plan.span,
                          innerRadius: layout.submenuInnerRadius,
                          outerRadius: layout.submenuOuterRadius,
                          cornerRadius: layout.submenuCorner)
    }

    /// The second ring.
    ///
    /// ALWAYS present, even with nothing open, and that is deliberate: SwiftUI can
    /// only animate `unfold` up from 0 if the view already existed at 0. Inserting
    /// it into the hierarchy already-open would pop straight to full size with no
    /// animation at all.
    @ViewBuilder
    private var submenuVisuals: some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            submenuLayerVisuals
        } else {
            submenuSwiftUIVisuals
        }
        #else
        submenuSwiftUIVisuals
        #endif
    }

    #if compiler(>=6.2)
    /// macOS 26+: the second ring drawn by Core Animation (`SubmenuRingLayer`), so
    /// its motion costs the main thread nothing per frame.
    @available(macOS 26.0, *)
    private var submenuLayerVisuals: some View {
        let open = submenu
        let plan = open?.plan
        let dark = isDark
        let spec = SubmenuRingSpec(
            unfold: expanded ? 1 : 0,
            span: expanded ? (plan?.span ?? 0) : 0,
            mid: open?.midDegrees ?? -90,
            items: open?.children.map {
                SubmenuItem($0)
            } ?? [],
            isFullRing: plan?.isFullRing ?? false,
            canvas: canvas,
            ringOuterRadius: layout.outerRadius,
            seam: layout.submenuSeam,
            thickness: layout.submenuThickness,
            corner: layout.submenuCorner,
            showIcons: layout.showIcons,
            showLabels: layout.showLabels,
            labelWidth: layout.submenuLabelWidth(stepDegrees: plan?.step ?? layout.submenuStepDegrees),
            hoveredIndex: open.flatMap { hoveredChildIndex($0) },
            dark: dark,
            glyphShadow: skin == .liquid,
            resetToken: ringResetToken,
            prewarm: actions.filter { $0.hasChildren }.map { a in
                let step = layout.submenuStepDegrees(count: a.children.count)
                let plan = SubmenuPlan(count: a.children.count, midDegrees: 0, stepDegrees: step)
                return SubmenuPrewarmGroup(
                    items: a.children.map {
                        SubmenuItem($0)
                    },
                    labelWidth: layout.submenuLabelWidth(stepDegrees: plan.step))
            })
        return SubmenuRingLayer(
            spec: spec,
            spring: Self.ringSpring,
            dividerColor: Self.resolvedPrimary(dark: dark, opacity: skin == .liquid ? 0.16 : 0.12),
            glyphColor: { hot in childGlyphColor(hot: hot, dark: dark) },
            glyphShadow: skin == .liquid ? (dark ? .black.opacity(0.55) : .white.opacity(0.6)) : nil)
            .frame(width: canvas, height: canvas)
    }
    #endif

    /// `Color.primary.opacity(opacity)` as a fixed colour for one appearance —
    /// Core Animation has no notion of a colour that follows the appearance.
    private static func resolvedPrimary(dark: Bool, opacity: Double) -> CGColor {
        var out = CGColor(gray: dark ? 1 : 0, alpha: opacity)
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            if let c = NSColor.labelColor.usingColorSpace(.sRGB) {
                out = c.withAlphaComponent(c.alphaComponent * opacity).cgColor
            }
        }
        return out
    }

    /// Before macOS 26: the SwiftUI ring, as it always was.
    private var submenuSwiftUIVisuals: some View {
        let open = submenu
        let plan = open?.plan
        return SubmenuRing(
            unfold: expanded ? 1 : 0,
            span: expanded ? (plan?.span ?? 0) : 0,
            mid: open?.midDegrees ?? -90,
            items: open?.children.map {
                SubmenuItem($0)
            } ?? [],
            isFullRing: plan?.isFullRing ?? false,
            canvas: canvas,
            ringOuterRadius: layout.outerRadius,
            seam: layout.submenuSeam,
            thickness: layout.submenuThickness,
            corner: layout.submenuCorner,
            showIcons: layout.showIcons,
            showLabels: layout.showLabels,
            labelWidth: layout.submenuLabelWidth(stepDegrees: plan?.step ?? layout.submenuStepDegrees),
            hoveredIndex: open.flatMap { hoveredChildIndex($0) },
            highlight: submenuHighlightStyle,
            dividerColor: Color.primary.opacity(skin == .liquid ? 0.16 : 0.12),
            glyphColor: { hot in childGlyphColor(hot: hot, dark: isDark) },
            glyphShadow: skin == .liquid ? (isDark ? .black.opacity(0.55) : .white.opacity(0.6)) : nil,
            material: { shape in submenuMaterial(shape) }
        )
    }

    private var submenuHighlightStyle: SubmenuHighlight {
        .glyphTint   // the child's icon + label take the tint (childGlyphColor)
    }

    @ViewBuilder
    private func submenuMaterial(_ shape: RoundedRingSector) -> some View {
        ZStack {
            submenuLiquidMaterial(shape)
            if isDark {
                // Same reason as the main ring: macOS 26 Liquid Glass samples the
                // backdrop, so over dark content it goes near-black and the glyphs
                // lose contrast. A controlled scrim pins it to predictable glass.
                shape.fill(Color.black.opacity(LiquidInk.darkScrimOpacity))
            }
        }
    }

    /// The real macOS 26 Liquid Glass clipped to the arc where available, the same
    /// frost fallback the main ring uses otherwise. Gated at COMPILE time as well as
    /// at runtime: `.glassEffect` only exists in the macOS 26 SDK.
    @ViewBuilder
    private func submenuLiquidMaterial(_ shape: RoundedRingSector) -> some View {
        let d = canvas
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            Color.clear
                .frame(width: d, height: d)
                .glassEffect(.regular, in: shape)
        } else {
            submenuFrost(shape)
        }
        #else
        submenuFrost(shape)
        #endif
    }

    private func submenuFrost(_ shape: RoundedRingSector) -> some View {
        let d = canvas
        return LiquidGlassBlur(dark: isDark)
            .frame(width: d, height: d)
            .overlay(Color.white.opacity(isDark ? 0.08 : 0.10))
            .mask(shape.fill())
    }

    private func childGlyphColor(hot: Bool, dark: Bool) -> AnyShapeStyle {
        glyphStyle(hot: hot, dark: dark)
    }

    private func hoveredChildIndex(_ open: OpenSubmenu) -> Int? {
        guard let id = hoveredChild else { return nil }
        return open.children.firstIndex { $0.id == id }
    }
}

/// The frosted material for the liquid-glass ring (pre-macOS-26 fallback). Pins the
/// appearance to `.aqua` in light mode / `.darkAqua` in dark mode so the frost matches
/// the popup's appearance — the locked mockup defines both — while still blurring
/// whatever is behind the popup.
private struct LiquidGlassBlur: NSViewRepresentable {
    var dark: Bool = false
    private var pinned: NSAppearance? { NSAppearance(named: dark ? .darkAqua : .aqua) }
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .popover
        v.blendingMode = .behindWindow
        v.state = .active
        v.appearance = pinned
        v.wantsLayer = true
        v.layer?.masksToBounds = true
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        v.appearance = pinned
    }
}

/// A fixed path as a `Shape`, for APIs that want one (the donut's projected outline).
private struct DonutPathShape: Shape {
    let path: Path
    func path(in rect: CGRect) -> Path { path }
}

/// The hover handler's memory between samples. A class on purpose: the wheel holds
/// it in `@State` only to keep the same instance, and writing into it is invisible
/// to SwiftUI, which is the point — it changes on every mouse movement.
final class HoverScratch {
    var aim = WheelAim.Tracker()
    /// Which group's ring `aim` is measuring against, so the run can restart
    /// whenever that changes.
    var aimRunParent: String?
    var lastHover: CGPoint?
    /// Where the pointer was first seen over this ring.
    var firstHover: CGPoint?
}
