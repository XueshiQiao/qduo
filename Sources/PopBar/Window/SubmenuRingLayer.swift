import AppKit
import QuartzCore
import SwiftUI

// The wheel's SECOND ring, drawn with Core Animation instead of SwiftUI.
//
// Why this exists (docs/investigation-wheel-submenu-lag.md): the SwiftUI version
// (`SubmenuRing`) is an `Animatable` view, so SwiftUI re-ran its whole body on the
// main thread on every frame of the unfold — a new glass shape for `.glassEffect`
// to resolve, every child's label laid out and drawn again, the lot. On a 144 Hz
// screen that took about 7 ms a frame against a 6.9 ms budget, and the ring
// stuttered.
//
// Here the main thread works ONCE per movement, not once per frame:
//
//     when the ring is told to move (open, fold, travel to another group):
//         read where every number is right now, and how fast it is moving
//         run the same spring SwiftUI would have run, ahead of time, and write
//             down a keyframe every 1/120 s until it settles
//         hand those keyframes to Core Animation and return
//     every frame after that:
//         the render server interpolates the keyframes; the app does nothing
//
// The glass is the system's own (`NSGlassEffectView`), cut to the ring by a
// `CAShapeLayer` mask whose path is one of those keyframed values. Every path is
// built with the SAME number of points, so Core Animation can interpolate between
// any two of them smoothly.
//
// What is drawn is worked out from the same three numbers as before — `unfold`
// (0 folded under the main ring, 1 fully out), `span` (the arc's angular width) and
// `mid` (the axis it is centred on) — with the same geometry, so the picture at
// any instant matches the SwiftUI ring's.

/// Everything the second ring needs to draw itself, as one value. The wheel builds
/// it on every pass; the view only does work when something in it changed.
struct SubmenuRingSpec: Equatable {
    var unfold: Double
    var span: Double
    var mid: Double
    var items: [SubmenuItem]
    var isFullRing: Bool

    var canvas: CGFloat
    var ringOuterRadius: CGFloat
    var seam: CGFloat
    var thickness: CGFloat
    var corner: CGFloat

    var showIcons: Bool
    var showLabels: Bool
    var labelWidth: CGFloat
    var hoveredIndex: Int?
    var dark: Bool
    /// Whether the glyphs carry the liquid skin's halo.
    var glyphShadow: Bool

    /// Bumped by the wheel whenever it starts fresh (a new popup). A change means
    /// "be where the numbers say, now": the last popup's ring must not fold away
    /// as the new one comes in.
    var resetToken: Int
    /// Every group's children, so their pictures can be drawn ahead of time while
    /// nothing else is happening, instead of on the first hover over the group.
    var prewarm: [SubmenuPrewarmGroup]
}

/// One group's children and the label width they are drawn at.
struct SubmenuPrewarmGroup: Equatable {
    var items: [SubmenuItem]
    var labelWidth: CGFloat
}

#if compiler(>=6.2)

/// SwiftUI wrapper. Reads whether the change came in an animated transaction; the
/// spring itself is the view's own copy of the wheel's.
@available(macOS 26.0, *)
struct SubmenuRingLayer: NSViewRepresentable {
    var spec: SubmenuRingSpec
    var spring: RingSpring
    var dividerColor: CGColor
    var glyphColor: (Bool) -> AnyShapeStyle
    var glyphShadow: Color?

    func makeNSView(context: Context) -> SubmenuRingLayerView {
        let v = SubmenuRingLayerView(frame: CGRect(x: 0, y: 0, width: spec.canvas, height: spec.canvas))
        v.glyphColor = glyphColor
        v.glyphShadow = glyphShadow
        v.apply(spec, spring: spring, dividerColor: dividerColor)
        return v
    }

    func updateNSView(_ v: SubmenuRingLayerView, context: Context) {
        v.glyphColor = glyphColor
        v.glyphShadow = glyphShadow
        v.apply(spec, spring: spring, dividerColor: dividerColor)
    }
}

/// The view itself. Never takes a click or a hover: everything interactive stays
/// on the wheel's own SwiftUI surface.
@available(macOS 26.0, *)
final class SubmenuRingLayerView: NSView {

    var glyphColor: (Bool) -> AnyShapeStyle = { _ in AnyShapeStyle(Color.primary) }
    var glyphShadow: Color?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// The glass and the dark-mode scrim, cut to the ring by `outline`.
    private let ringBox = FlippedView()
    private let glass = NSGlassEffectView()
    private let scrim = NSView()
    private let outline = CAShapeLayer()
    /// Dividers and glyphs: a layer-hosting view, so its sublayers are ours.
    private let overlayBox = FlippedView()
    private let overlay = CALayer()
    private let dividers = CAShapeLayer()
    private var glyphLayers: [CALayer] = []

    private var spec: SubmenuRingSpec?
    private var spring = RingSpring()

    /// Each animated number's motion: where it was at `t0`, how fast, and where
    /// it is heading. Enough to say where it is at any later moment.
    private struct Channel {
        var x0: Double
        var v0: Double
        var target: Double
        func at(_ t: Double, _ s: RingSpring) -> (x: Double, v: Double) {
            s.state(from: x0, velocity: v0, to: target, after: max(t, 0))
        }
    }
    private var unfold = Channel(x0: 0, v0: 0, target: 0)
    private var span = Channel(x0: 0, v0: 0, target: 0)
    private var mid = Channel(x0: -90, v0: 0, target: -90)
    private var t0: CFTimeInterval = 0
    private var motionToken = 0

    private struct GlyphKey: Hashable {
        var item: SubmenuItem.Key
        var hot: Bool
        var dark: Bool
        var shadow: Bool
        var showIcons: Bool
        var showLabels: Bool
        var labelWidth: CGFloat
        var scale: CGFloat
    }
    /// Pictures of children already drawn, shared by every popup for the life of
    /// the app: drawing one takes a millisecond or two of main thread, which is
    /// too much to spend while the ring is unfolding.
    private static var glyphCache: [GlyphKey: CGImage] = [:]
    /// Children still to be drawn ahead of time, and whether that is under way.
    private var warmQueue: [(item: SubmenuItem, hot: Bool, labelWidth: CGFloat)] = []
    private var warming = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true

        ringBox.frame = bounds
        ringBox.autoresizingMask = [.width, .height]
        ringBox.wantsLayer = true
        addSubview(ringBox)

        glass.style = .regular
        glass.frame = ringBox.bounds
        glass.autoresizingMask = [.width, .height]
        ringBox.addSubview(glass)

        scrim.frame = ringBox.bounds
        scrim.autoresizingMask = [.width, .height]
        scrim.wantsLayer = true
        scrim.layer?.backgroundColor = NSColor.black.withAlphaComponent(LiquidInk.darkScrimOpacity).cgColor
        ringBox.addSubview(scrim)

        outline.fillColor = NSColor.black.cgColor
        ringBox.layer?.mask = outline

        overlayBox.frame = bounds
        overlayBox.autoresizingMask = [.width, .height]
        overlayBox.layer = overlay           // layer-HOSTING: set before wantsLayer
        overlayBox.wantsLayer = true
        overlay.isGeometryFlipped = true
        addSubview(overlayBox)

        dividers.fillColor = nil
        dividers.lineWidth = 0.75
        overlay.addSublayer(dividers)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        // The mask and the overlay's sublayers are not resized by AppKit.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outline.frame = ringBox.bounds
        dividers.frame = overlay.bounds
        CATransaction.commit()
    }

    // MARK: - Applying a new state

    /// Take a new state. Whether to move there or jump there is decided here, not
    /// read off the SwiftUI transaction: the wheel changes this ring's state without
    /// `withAnimation`, because any SwiftUI animation — even of something invisible —
    /// makes SwiftUI redraw on every frame, which is the cost this view exists to
    /// remove.
    ///
    ///     no previous state, or the wheel started fresh  → jump
    ///     folded (or folding) before and still folded    → jump: moving a ring that
    ///                                                      is not out is invisible,
    ///                                                      and it must not slide in
    ///                                                      from the last group later
    ///     anything else                                  → move, with the spring
    func apply(_ new: SubmenuRingSpec, spring newSpring: RingSpring, dividerColor: CGColor) {
        let old = spec
        guard new != old || dividerColor != dividers.strokeColor else { return }
        spec = new
        spring = newSpring
        let animated: Bool = {
            guard let old, old.resetToken == new.resetToken else { return false }
            return !(old.unfold == 0 && new.unfold == 0)
        }()
        if old?.prewarm != new.prewarm { scheduleWarmUp(new) }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        if frame.size != CGSize(width: new.canvas, height: new.canvas) {
            setFrameSize(CGSize(width: new.canvas, height: new.canvas))
        }
        outline.frame = CGRect(x: 0, y: 0, width: new.canvas, height: new.canvas)
        dividers.frame = outline.frame
        dividers.strokeColor = dividerColor
        scrim.isHidden = !new.dark

        let itemsChanged = old.map { $0.items != new.items || $0.showIcons != new.showIcons
            || $0.showLabels != new.showLabels || $0.labelWidth != new.labelWidth || $0.dark != new.dark } ?? true
        if itemsChanged { rebuildGlyphs(new) }
        else if old?.hoveredIndex != new.hoveredIndex { refreshHover(new) }

        let moved = old.map { $0.unfold != new.unfold || $0.span != new.span || $0.mid != new.mid
            || $0.canvas != new.canvas || $0.ringOuterRadius != new.ringOuterRadius
            || $0.seam != new.seam || $0.thickness != new.thickness || $0.corner != new.corner
            || $0.isFullRing != new.isFullRing } ?? true
        if moved || itemsChanged || old?.resetToken != new.resetToken {
            retarget(new, animated: animated)
        }
    }

    /// Start every number moving toward `new`'s, carrying on from wherever and
    /// however fast it is moving now — or jump there, when not animated.
    private func retarget(_ new: SubmenuRingSpec, animated: Bool) {
        let now = CACurrentMediaTime()
        let el = now - t0
        let u = unfold.at(el, spring), s = span.at(el, spring), m = mid.at(el, spring)
        t0 = now
        if animated {
            unfold = Channel(x0: u.x, v0: u.v, target: new.unfold)
            span = Channel(x0: s.x, v0: s.v, target: new.span)
            mid = Channel(x0: m.x, v0: m.v, target: new.mid)
        } else {
            unfold = Channel(x0: new.unfold, v0: 0, target: new.unfold)
            span = Channel(x0: new.span, v0: 0, target: new.span)
            mid = Channel(x0: new.mid, v0: 0, target: new.mid)
        }
        installMotion(new)
    }

    /// Write the keyframes for the current motion and hand them to Core Animation.
    private func installMotion(_ spec: SubmenuRingSpec) {
        let duration = max(
            spring.settleTime(from: unfold.x0, velocity: unfold.v0, to: unfold.target, epsilon: 0.0005),
            spring.settleTime(from: span.x0, velocity: span.v0, to: span.target, epsilon: 0.02),
            spring.settleTime(from: mid.x0, velocity: mid.v0, to: mid.target, epsilon: 0.02))

        let allLayers: [CALayer] = [outline, dividers, overlay, ringBox.layer].compactMap { $0 } + glyphLayers
        for l in allLayers { l.removeAnimation(forKey: "ring") }

        motionToken &+= 1
        let token = motionToken
        let visibleAtEnd = unfold.target > 0.0005
        isHidden = false

        // The resting picture, as model values: what stays once the motion ends.
        let rest = snapshot(spec, unfold: unfold.target, span: span.target, mid: mid.target)
        setModel(rest)

        guard duration > 0.0005 else {
            if !visibleAtEnd { isHidden = true }
            return
        }

        let dt = 1.0 / 120
        let steps = max(Int((duration / dt).rounded(.up)), 1)
        var frames: [Frame] = []
        frames.reserveCapacity(steps + 1)
        for k in 0...steps {
            let t = duration * Double(k) / Double(steps)
            frames.append(snapshot(spec,
                                unfold: unfold.at(t, spring).x,
                                span: span.at(t, spring).x,
                                mid: mid.at(t, spring).x))
        }

        func add(_ layer: CALayer?, _ keyPath: String, _ values: [Any]) {
            guard let layer else { return }
            let a = CAKeyframeAnimation(keyPath: keyPath)
            a.values = values
            a.duration = duration
            a.calculationMode = .linear
            a.beginTime = layer.convertTime(t0, from: nil)
            a.fillMode = .backwards
            layer.add(a, forKey: "ring")
        }
        add(outline, "path", frames.map { $0.outline })
        add(dividers, "path", frames.map { $0.dividers })
        add(ringBox.layer, "opacity", frames.map { $0.opacity })
        add(overlay, "opacity", frames.map { $0.opacity })
        for (i, g) in glyphLayers.enumerated() {
            let pos = CAKeyframeAnimation(keyPath: "position")
            pos.values = frames.map { NSValue(point: $0.glyphs[i]) }
            let sc = CAKeyframeAnimation(keyPath: "transform.scale")
            sc.values = frames.map { $0.glyphScale }
            let group = CAAnimationGroup()
            group.animations = [pos, sc]
            for a in [pos, sc] { a.duration = duration; a.calculationMode = .linear }
            group.duration = duration
            group.beginTime = g.convertTime(t0, from: nil)
            group.fillMode = .backwards
            g.add(group, forKey: "ring")
        }

        if !visibleAtEnd {
            // Nothing to see once it has folded away: stop the glass compositing.
            DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.02) { [weak self] in
                guard let self, self.motionToken == token else { return }
                self.isHidden = true
            }
        }
    }

    // MARK: - One instant of the ring

    private struct Frame {
        var outline: CGPath
        var dividers: CGPath
        var opacity: Double
        var glyphs: [CGPoint]
        var glyphScale: Double
    }

    /// The ring at one instant, from its three numbers. Mirrors `SubmenuRing`.
    private func snapshot(_ spec: SubmenuRingSpec, unfold u: Double, span sp: Double, mid md: Double) -> Frame {
        let c = CGPoint(x: spec.canvas / 2, y: spec.canvas / 2)
        let tuck = CGFloat(1 - u) * (spec.seam + spec.thickness)
        let inner = spec.ringOuterRadius + spec.seam - tuck
        let outer = inner + spec.thickness
        let start = md - sp / 2
        let n = spec.items.count
        let step = n == 0 ? 0 : sp / Double(n)

        let path = RingSectorOutline.path(center: c, startDegrees: start, endDegrees: md + sp / 2,
                                          innerRadius: inner, outerRadius: outer, corner: spec.corner)

        let lines = CGMutablePath()
        let count = n > 1 ? (spec.isFullRing ? n : n - 1) : 0
        if count > 0, outer > inner {
            for i in 1...count {
                let a = (start + Double(i) * step) * .pi / 180
                lines.move(to: CGPoint(x: c.x + (inner + 1) * CGFloat(cos(a)), y: c.y + (inner + 1) * CGFloat(sin(a))))
                lines.addLine(to: CGPoint(x: c.x + (outer - 1) * CGFloat(cos(a)), y: c.y + (outer - 1) * CGFloat(sin(a))))
            }
        }

        let midR = (inner + outer) / 2
        let glyphs = (0..<n).map { i -> CGPoint in
            let a = (start + (Double(i) + 0.5) * step) * .pi / 180
            return CGPoint(x: c.x + CGFloat(cos(a)) * midR, y: c.y + CGFloat(sin(a)) * midR)
        }
        return Frame(outline: path, dividers: lines, opacity: min(max(u, 0), 1),
                     glyphs: glyphs, glyphScale: 0.92 + 0.08 * u)
    }

    private func setModel(_ f: Frame) {
        outline.path = f.outline
        dividers.path = f.dividers
        ringBox.layer?.opacity = Float(f.opacity)
        overlay.opacity = Float(f.opacity)
        for (i, g) in glyphLayers.enumerated() where i < f.glyphs.count {
            g.position = f.glyphs[i]
            g.setValue(f.glyphScale, forKeyPath: "transform.scale")
        }
    }

    // MARK: - Glyphs (icon + name of each child)

    private var backingScale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    private func rebuildGlyphs(_ spec: SubmenuRingSpec) {
        for g in glyphLayers { g.removeFromSuperlayer() }
        glyphLayers = spec.items.enumerated().map { i, item in
            let l = CALayer()
            l.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "transform": NSNull()]
            setGlyph(l, item: item, hot: i == spec.hoveredIndex, spec: spec)
            overlay.addSublayer(l)
            return l
        }
    }

    private func refreshHover(_ spec: SubmenuRingSpec) {
        for (i, l) in glyphLayers.enumerated() where i < spec.items.count {
            setGlyph(l, item: spec.items[i], hot: i == spec.hoveredIndex, spec: spec)
        }
    }

    private func setGlyph(_ layer: CALayer, item: SubmenuItem, hot: Bool, spec: SubmenuRingSpec) {
        let scale = backingScale
        guard let image = glyph(item, hot: hot, labelWidth: spec.labelWidth, spec: spec, scale: scale) else {
            layer.contents = nil
            return
        }
        layer.contents = image
        layer.contentsScale = scale
        layer.bounds = CGRect(x: 0, y: 0, width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
    }

    private func glyph(_ item: SubmenuItem, hot: Bool, labelWidth: CGFloat,
                       spec: SubmenuRingSpec, scale: CGFloat) -> CGImage? {
        let key = GlyphKey(item: item.key, hot: hot, dark: spec.dark, shadow: spec.glyphShadow,
                           showIcons: spec.showIcons, showLabels: spec.showLabels,
                           labelWidth: labelWidth, scale: scale)
        if let cached = Self.glyphCache[key] { return cached }
        let image = renderGlyph(item, hot: hot, labelWidth: labelWidth, spec: spec, scale: scale)
        if Self.glyphCache.count > 600 { Self.glyphCache.removeAll() }
        if let image { Self.glyphCache[key] = image }
        return image
    }

    /// Draw every group's children ahead of time, one per pass of the main run
    /// loop, starting once the wheel's entrance is over: a millisecond or two at a
    /// time never costs a frame, where a whole group at once on the first hover did.
    private func scheduleWarmUp(_ spec: SubmenuRingSpec) {
        warmQueue = spec.prewarm.flatMap { g in g.items.map { ($0, false, g.labelWidth) } }
            + spec.prewarm.flatMap { g in g.items.map { ($0, true, g.labelWidth) } }
        guard !warming, !warmQueue.isEmpty else { return }
        warming = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.warmNext() }
    }

    private func warmNext() {
        guard let spec, !warmQueue.isEmpty else { warming = false; return }
        let next = warmQueue.removeFirst()
        _ = glyph(next.item, hot: next.hot, labelWidth: next.labelWidth, spec: spec, scale: backingScale)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.004) { [weak self] in self?.warmNext() }
    }

    /// The child's icon and name, drawn once into a picture — the same SwiftUI views
    /// the old ring drew on every frame.
    @MainActor
    private func renderGlyph(_ item: SubmenuItem, hot: Bool, labelWidth: CGFloat,
                             spec: SubmenuRingSpec, scale: CGFloat) -> CGImage? {
        let shadow = spec.glyphShadow ? glyphShadow : nil
        let content = VStack(spacing: 2) {
            if spec.showIcons {
                ActionIconView(symbol: item.symbol, image: item.image, size: 13, badge: item.badge)
                    .frame(height: 16)
            }
            if spec.showLabels {
                Text(item.title)
                    .font(.system(size: 9, weight: hot ? .semibold : .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: labelWidth)
            }
        }
        .foregroundStyle(glyphColor(hot))
        .shadow(color: shadow ?? .clear, radius: shadow == nil ? 0 : 2)
        .padding(5)
        .environment(\.colorScheme, spec.dark ? .dark : .light)

        let r = ImageRenderer(content: content)
        r.scale = scale
        return r.cgImage
    }
}

/// The small triangle on the open group's slice that points out at its second
/// ring. Drawn by Core Animation for the same reason as the ring: its fade used to
/// be a SwiftUI transition, and one SwiftUI animation anywhere makes the whole
/// wheel redraw on every frame of it.
@available(macOS 26.0, *)
struct RingPointerLayer: NSViewRepresentable {
    var visible: Bool
    /// The slice's bisector, degrees, −90 at twelve o'clock.
    var degrees: Double
    var canvas: CGFloat
    var outerRadius: CGFloat
    var color: CGColor

    func makeNSView(context: Context) -> RingPointerView { RingPointerView() }
    func updateNSView(_ v: RingPointerView, context: Context) {
        v.update(visible: visible, degrees: degrees, canvas: canvas, outerRadius: outerRadius, color: color)
    }
}

@available(macOS 26.0, *)
final class RingPointerView: NSView {
    private let shape = CAShapeLayer()
    private var shown = false
    private var key: [Double] = []

    init() {
        super.init(frame: .zero)
        layer = CALayer()
        wantsLayer = true
        layer?.isGeometryFlipped = true
        shape.opacity = 0
        layer?.addSublayer(shape)
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    /// y-down like the rest of the wheel. AppKit sets a hosted layer's flip from
    /// this, overriding `isGeometryFlipped`; without it the triangle was drawn
    /// mirrored top to bottom, on the slice opposite the open one.
    override var isFlipped: Bool { true }

    func update(visible: Bool, degrees: Double, canvas d: CGFloat, outerRadius o: CGFloat, color: CGColor) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        shape.frame = CGRect(x: 0, y: 0, width: d, height: d)
        shape.fillColor = color
        let newKey = [degrees, Double(d), Double(o)]
        if newKey != key {
            key = newKey
            func pt(_ deg: Double, _ r: CGFloat) -> CGPoint {
                let a = deg * .pi / 180
                return CGPoint(x: d / 2 + CGFloat(cos(a)) * r, y: d / 2 + CGFloat(sin(a)) * r)
            }
            let p = CGMutablePath()
            p.move(to: pt(degrees, o - 2))           // tip, just inside the rim
            p.addLine(to: pt(degrees - 2.2, o - 7.5))
            p.addLine(to: pt(degrees + 2.2, o - 7.5))
            p.closeSubpath()
            shape.path = p
        }
        guard visible != shown else { return }
        shown = visible
        let from = shape.presentation()?.opacity ?? shape.opacity
        let to: Float = visible ? 1 : 0
        shape.opacity = to
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = from
        a.toValue = to
        a.duration = 0.25
        a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        shape.add(a, forKey: "fade")
    }
}

/// A plain flipped container, so the ring's y-down geometry needs no conversion.
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

#endif

extension SubmenuItem {
    /// What a drawn glyph depends on, for the picture cache.
    struct Key: Hashable {
        var title: String
        var symbol: String
        var image: String?
        var badge: ActionIconView.Badge?
    }
    var key: Key { Key(title: title, symbol: symbol, image: image, badge: badge) }
}
