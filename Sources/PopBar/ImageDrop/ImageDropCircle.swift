import AppKit

/// The small circle shown beside the pointer while an image is dragged. Drop
/// the image on it: it turns green with a checkmark, and goes away as soon as
/// the popup for the image opens at the same spot (at the latest after two
/// seconds).
///
/// Two windows, because one cannot be both on top of the dragged picture and a
/// place to drop it (measured, `docs/image-input.md`):
/// - the disc sits one level above the system's dragging level, so the picture
///   that follows the pointer does not cover it. It ignores the mouse — a window
///   at that level never receives drag events anyway;
/// - the drop target sits below the dragging level, at the same centre, larger
///   than the disc so a drop near it counts, and almost fully transparent (a
///   fully transparent window lets the drag fall through to the window behind).
///
/// Neither window becomes key or active: the app the drag came from stays in
/// front throughout. Main thread only.
final class ImageDropCircle {

    static let diameter: CGFloat = 52
    /// Side of the invisible square that accepts the drop.
    static let targetSide: CGFloat = 120
    /// The circle's centre relative to the pointer: up and to the right, near
    /// but not under it, so a drop meant for something else is not in the way.
    static let offset = CGVector(dx: 56, dy: 44)
    /// How long the checkmark stays after a drop.
    static let checkmarkSeconds: TimeInterval = 2

    /// The user dropped something on the circle. Called inside AppKit's drop
    /// callback: the pasteboard, and any file promises on it, are only handed
    /// over there.
    var onDrop: ((NSPasteboard, [NSFilePromiseReceiver]) -> Void)?

    private let discPanel: NSPanel
    private let disc: DiscView
    private let targetPanel: NSPanel
    private let target: DropTargetView
    /// The drag gesture the circle is showing for; a later one takes it over.
    private var gesture = 0
    private var shownAt = Date()
    private var sinceShown: String { "\(Int(Date().timeIntervalSince(shownAt) * 1000))ms" }
    /// Where the circle is on screen (global Cocoa coordinates). The popup for a
    /// dropped image opens here.
    private(set) var centre = CGPoint.zero

    private static let log = FileLog("PopBar.ImageDrop")

    init() {
        let discSize = NSSize(width: Self.diameter + 16, height: Self.diameter + 16)
        discPanel = Self.makePanel(size: discSize)
        discPanel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.draggingWindow)) + 1)
        discPanel.ignoresMouseEvents = true
        disc = DiscView(frame: NSRect(origin: .zero, size: discSize))
        discPanel.contentView = disc

        let targetSize = NSSize(width: Self.targetSide, height: Self.targetSide)
        targetPanel = Self.makePanel(size: targetSize)
        targetPanel.level = .popUpMenu
        target = DropTargetView(frame: NSRect(origin: .zero, size: targetSize))
        targetPanel.contentView = target

        target.onState = { [weak self] state in
            guard let self else { return }
            // Values captured now: the log builds its message later, on its own queue.
            let before = self.disc.state, n = self.gesture, since = self.sinceShown
            if state != before, state != .idle || before == .hovering {
                Self.log.info("circle for drag #\(n): \(before) → \(state) (\(since) after it appeared)")
            }
            self.disc.state = state
        }
        target.onDrop = { [weak self] pb, promises in
            guard let self else { return }
            // Timer first: in the probe, asking Chrome for its file promise inside
            // this callback raised an exception that AppKit swallowed, and nothing
            // after it ran — the checkmark stayed up for good.
            self.hideAfterCheckmark()
            self.onDrop?(pb, promises)
        }
    }

    private static func makePanel(size: NSSize) -> NSPanel {
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        return p
    }

    func show(near pointer: CGPoint, gesture: Int) {
        self.gesture = gesture
        target.state = .idle
        var centre = CGPoint(x: pointer.x + Self.offset.dx, y: pointer.y + Self.offset.dy)
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) {
            let f = screen.visibleFrame
            let half = Self.targetSide / 2
            centre.x = min(max(centre.x, f.minX + half), f.maxX - half)
            centre.y = min(max(centre.y, f.minY + half), f.maxY - half)
        }
        self.centre = centre
        for panel in [targetPanel, discPanel] {
            let size = panel.frame.size
            panel.setFrameOrigin(CGPoint(x: centre.x - size.width / 2, y: centre.y - size.height / 2))
            panel.orderFrontRegardless()
        }
        shownAt = Date()
        Self.log.info("circle shown for drag #\(gesture) at (\(Int(centre.x)),\(Int(centre.y))), pointer (\(Int(pointer.x)),\(Int(pointer.y)))")
    }

    /// The drag ended. Without a drop on the circle, it goes away; after a drop
    /// the checkmark timer hides it.
    func gestureEnded(_ gesture: Int) {
        guard gesture == self.gesture, targetPanel.isVisible else { return }
        // The drop callback and the button coming up arrive in either order;
        // wait a moment so a drop about to arrive is not cut off.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [self] in
            guard gesture == self.gesture, targetPanel.isVisible, target.state != .dropped else { return }
            Self.log.info("drag #\(gesture) ended without a drop on the circle (circle was up \(sinceShown)) — hidden")
            hide()
        }
    }

    func hide() {
        targetPanel.orderOut(nil)
        discPanel.orderOut(nil)
        target.state = .idle
    }

    private func hideAfterCheckmark() {
        let shownFor = gesture
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.checkmarkSeconds) { [self] in
            // A newer drag may already be using the circle.
            guard shownFor == gesture else { return }
            hide()
        }
    }
}

enum ImageDropState { case idle, hovering, dropped }

/// Dark while waiting, accent colour while a drag is over the drop target,
/// green with a checkmark after a drop.
private final class DiscView: NSView {
    var state = ImageDropState.idle { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let d = ImageDropCircle.diameter
        let r = NSRect(x: (bounds.width - d) / 2, y: (bounds.height - d) / 2, width: d, height: d)
        let fill: NSColor = switch state {
        case .idle: NSColor(white: 0.12, alpha: 0.82)
        case .hovering: NSColor.controlAccentColor.withAlphaComponent(0.95)
        case .dropped: NSColor.systemGreen.withAlphaComponent(0.95)
        }
        fill.setFill()
        NSBezierPath(ovalIn: r).fill()
        NSColor(white: 1, alpha: 0.35).setStroke()
        let ring = NSBezierPath(ovalIn: r.insetBy(dx: 0.5, dy: 0.5))
        ring.lineWidth = 1
        ring.stroke()
        let symbol = state == .dropped ? "checkmark" : "photo.badge.plus"
        if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 20, weight: .medium).applying(.init(paletteColors: [.white, .white]))) {
            let s = img.size
            img.draw(in: NSRect(x: bounds.midX - s.width / 2, y: bounds.midY - s.height / 2, width: s.width, height: s.height))
        }
    }
}

/// The invisible square that accepts the drop.
private final class DropTargetView: NSView {
    var onState: ((ImageDropState) -> Void)?
    var onDrop: ((NSPasteboard, [NSFilePromiseReceiver]) -> Void)?
    var state = ImageDropState.idle { didSet { onState?(state) } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        var types: [NSPasteboard.PasteboardType] = NSFilePromiseReceiver.readableDraggedTypes.map { .init($0) }
        types += [.fileURL, .tiff, .png, .init("public.jpeg"), .init("public.image")]
        registerForDraggedTypes(types)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Almost transparent, not fully: see `ImageDropCircle`.
    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0, alpha: 0.02).setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if state != .dropped { state = .hovering }
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        if state == .hovering { state = .idle }
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }

    /// AppKit hands a drop over only inside this callback, so the file promises
    /// are read here on the main thread, and only when the drop offers no file
    /// and no image bytes (then a promise is all there is). This and the type
    /// list are the only pasteboard reads on the main thread; the image itself
    /// is read in the background.
    private static let log = FileLog("PopBar.ImageDrop")

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let started = Date()
        state = .dropped
        let pb = sender.draggingPasteboard
        let types = (pb.types ?? []).map(\.rawValue)
        let direct = types.contains(ImageDragClassifier.fileURLType) || types.contains(where: ImageDragClassifier.isImageType)
        let promises = direct ? [] : (pb.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver] ?? [])
        Self.log.info("drop callback: \(types.count) types, file or image bytes present: \(direct), promises read: \(promises.count), main thread spent \(Int(Date().timeIntervalSince(started) * 1000))ms")
        onDrop?(pb, promises)
        return true
    }
}
