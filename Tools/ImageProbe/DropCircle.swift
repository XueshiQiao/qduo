import AppKit
import UniformTypeIdentifiers

/// The small circle that appears beside the pointer when an image drag starts.
/// Dropping the image on it is where QDuo would open the full ring; here it
/// logs everything the drop hands over, saves the files, and shows a
/// checkmark for two seconds.
///
/// It is TWO windows, because one window cannot be both on top of the dragged
/// picture and a place to drop it:
/// - the disc window sits one level above the system's dragging level, so the
///   picture that follows the pointer does not cover the circle. It ignores the
///   mouse; the second test run showed a window at that level never receives
///   drag events at all.
/// - the target window sits at the old level, under the dragged picture, at the
///   same centre and larger than the circle, so a drop near the circle counts.
///   It is almost fully transparent (fully transparent pixels let drags fall
///   through to the window behind).
/// Neither window becomes key or active, so the app the drag came from stays in
/// front for the whole drag.
final class DropCircle {
    static let diameter: CGFloat = 52
    /// Side of the invisible square that accepts the drop.
    static let targetSide: CGFloat = 120
    /// Where the circle's centre sits relative to the pointer: up and to the
    /// right, so it is near but not under the pointer and does not block a drop
    /// the user meant for something else.
    static let offset = CGVector(dx: 56, dy: 44)

    private let discPanel: NSPanel
    let disc: DiscView
    private let targetPanel: NSPanel
    private let view: CircleView
    private var shownFor = 0
    private var shownAt = Date()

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
        view = CircleView(frame: NSRect(origin: .zero, size: targetSize))
        targetPanel.contentView = view
        view.owner = self
    }

    private static func makePanel(size: NSSize) -> NSPanel {
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.hidesOnDeactivate = false
        return p
    }

    var gesture: Int { shownFor }
    var sinceShown: String { ms(since: shownAt) }

    func show(near pointer: CGPoint, gesture: Int) {
        shownFor = gesture
        shownAt = Date()
        view.state = .idle
        var centre = CGPoint(x: pointer.x + Self.offset.dx, y: pointer.y + Self.offset.dy)
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) {
            let f = screen.visibleFrame
            let half = Self.targetSide / 2
            centre.x = min(max(centre.x, f.minX + half), f.maxX - half)
            centre.y = min(max(centre.y, f.minY + half), f.maxY - half)
        }
        for panel in [targetPanel, discPanel] {
            let size = panel.frame.size
            panel.setFrameOrigin(CGPoint(x: centre.x - size.width / 2, y: centre.y - size.height / 2))
            panel.orderFrontRegardless()
        }
        log("circle", "shown for gesture #\(gesture), centre at (\(Int(centre.x)),\(Int(centre.y))), pointer at (\(Int(pointer.x)),\(Int(pointer.y))); disc level \(discPanel.level.rawValue), drop target level \(targetPanel.level.rawValue) \(Int(Self.targetSide))x\(Int(Self.targetSide))pt")
    }

    private func hide() {
        targetPanel.orderOut(nil)
        discPanel.orderOut(nil)
    }

    /// The drag ended. If nothing was dropped on the circle, hide it now; if a
    /// drop is being handled, the drop hides it after the checkmark.
    func gestureEnded(_ gesture: Int) {
        guard gesture == shownFor, targetPanel.isVisible else { return }
        // The drop callback and the mouse-up arrive in either order; wait a
        // moment so a drop that is about to arrive is not cut off.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [self] in
            guard gesture == shownFor, targetPanel.isVisible, view.state != .dropped else { return }
            log("circle", "gesture #\(gesture) ended without a drop on the circle (circle was up \(sinceShown)) — hidden")
            hide()
        }
    }

    /// How long the checkmark stays after a drop before the circle goes away.
    static let checkmarkSeconds: TimeInterval = 2

    func hideAfterDrop() {
        let gesture = shownFor
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.checkmarkSeconds) { [self] in
            // A newer drag may already have reused the circle.
            guard gesture == shownFor else { return }
            hide()
            view.state = .idle
            log("circle", "checkmark shown for \(Int(Self.checkmarkSeconds))s — circle hidden")
        }
    }
}

enum DropState { case idle, hovering, dropped }

/// Draws the circle; dark when waiting, accent colour while a drag is over the
/// drop target, green with a checkmark after a drop.
final class DiscView: NSView {
    var state = DropState.idle { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let d = DropCircle.diameter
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

/// The invisible drop target. Its state is mirrored onto the disc.
private final class CircleView: NSView {
    weak var owner: DropCircle?
    var state = DropState.idle { didSet { owner?.disc.state = state } }

    private static let promiseQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "probe.promises"
        return q
    }()
    private static var dropSerial = 0
    private static let analysis = DispatchQueue(label: "probe.drop")

    override init(frame: NSRect) {
        super.init(frame: frame)
        var types: [NSPasteboard.PasteboardType] = NSFilePromiseReceiver.readableDraggedTypes.map { .init($0) }
        types += [.fileURL, .URL, .tiff, .png, .html, .string, .rtf,
                  .init("public.jpeg"), .init("public.image"), .init("NSFilenamesPboardType")]
        registerForDraggedTypes(types)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Almost transparent, not fully: a fully transparent window lets the drag
    /// fall through to whatever is behind it.
    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0, alpha: 0.02).setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }

    // MARK: - Dragging destination

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        state = .hovering
        let types = (sender.draggingPasteboard.types ?? []).map(\.rawValue)
        log("circle", "drag ENTERED the circle \(owner?.sinceShown ?? "?") after it appeared; source operations=\(sender.draggingSourceOperationMask.rawValue) items=\(sender.numberOfValidItemsForDrop) types=\(types.count)")
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        if state == .hovering { state = .idle }
        log("circle", "drag LEFT the circle without dropping")
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }

    /// AppKit only allows reading the file promises inside this callback, so
    /// the list of types and the promise objects are read here on the main
    /// thread — the one exception to "no pasteboard reads on main" in this
    /// tool. Everything else (the full dump, writing the files) runs in the
    /// background after this returns.
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        state = .dropped
        Self.dropSerial += 1
        let n = Self.dropSerial
        let droppedAt = Date()
        let pb = sender.draggingPasteboard
        let receivers = pb.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver] ?? []
        log("circle", "════ DROP #\(n) on the circle (circle was up \(owner?.sinceShown ?? "?")) — \(receivers.count) file promise(s); main thread spent \(ms(since: droppedAt)) reading them")
        log("circle", "  → here QDuo would open the full ring")

        // Hide-timer and full dump first: in the first test run Chrome's drops
        // logged the promise and then nothing at all — no dump, no file, the
        // checkmark stuck — which points at the promise call below raising an
        // exception that AppKit swallowed. Doing these first means a failure
        // there can no longer take them down; stderr now goes to stderr.log.
        owner?.hideAfterDrop()
        Self.analysis.async {
            Dumper.dump(pb, tag: "drop", savePrefix: "drop\(n)")
        }

        let dest = ProbeLog.shared.filesDir.appendingPathComponent("drop\(n)-promised", isDirectory: true)
        if !receivers.isEmpty {
            try? FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        }
        for (i, r) in receivers.enumerated() {
            log("circle", "  promise[\(i)] types=\(r.fileTypes) — calling receivePromisedFiles")
            r.receivePromisedFiles(atDestination: dest, options: [:], operationQueue: Self.promiseQueue) { url, error in
                if let error {
                    log("circle", "  promise[\(i)] FAILED after \(ms(since: droppedAt)): \(error.localizedDescription)")
                } else {
                    let (desc, _) = Dumper.fileInfo(url)
                    log("circle", "  promise[\(i)] file arrived \(ms(since: droppedAt)) after the drop: \(desc)")
                }
            }
            log("circle", "  promise[\(i)] receivePromisedFiles returned; waiting for the app to write the file")
        }
        return true
    }
}
