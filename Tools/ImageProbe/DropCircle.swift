import AppKit
import UniformTypeIdentifiers

/// The small circle that appears beside the pointer when an image drag starts.
/// Dropping the image on it is where QDuo would open the full ring; here it
/// logs everything the drop hands over, saves the files, and flashes green.
///
/// The panel never becomes key or active, so the app the drag came from stays
/// in front for the whole drag.
final class DropCircle {
    static let diameter: CGFloat = 52
    /// Where the circle's centre sits relative to the pointer: up and to the
    /// right, so it is near but not under the pointer and does not block a drop
    /// the user meant for something else.
    static let offset = CGVector(dx: 56, dy: 44)

    private let panel: NSPanel
    private let view: CircleView
    private var shownFor = 0
    private var shownAt = Date()

    init() {
        let size = NSSize(width: Self.diameter + 16, height: Self.diameter + 16)
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // The picture that follows the pointer during a drag lives in a window
        // at the system's dragging level; one above it keeps the circle visible
        // instead of hidden under a large dragged image.
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.draggingWindow)) + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        view = CircleView(frame: NSRect(origin: .zero, size: size))
        panel.contentView = view
        view.owner = self
    }

    var gesture: Int { shownFor }
    var sinceShown: String { ms(since: shownAt) }

    func show(near pointer: CGPoint, gesture: Int) {
        shownFor = gesture
        shownAt = Date()
        view.state = .idle
        let size = panel.frame.size
        var origin = CGPoint(x: pointer.x + Self.offset.dx - size.width / 2,
                             y: pointer.y + Self.offset.dy - size.height / 2)
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) {
            let f = screen.visibleFrame
            origin.x = min(max(origin.x, f.minX), f.maxX - size.width)
            origin.y = min(max(origin.y, f.minY), f.maxY - size.height)
        }
        panel.setFrameOrigin(origin)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        log("circle", "shown for gesture #\(gesture), centre at (\(Int(origin.x + size.width / 2)),\(Int(origin.y + size.height / 2))), pointer at (\(Int(pointer.x)),\(Int(pointer.y)))")
    }

    /// The drag ended. If nothing was dropped on the circle, hide it now; if a
    /// drop is being handled, the drop hides it after its green flash.
    func gestureEnded(_ gesture: Int) {
        guard gesture == shownFor, panel.isVisible else { return }
        // The drop callback and the mouse-up arrive in either order; wait a
        // moment so a drop that is about to arrive is not cut off.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [self] in
            guard gesture == shownFor, panel.isVisible, view.state != .dropped else { return }
            log("circle", "gesture #\(gesture) ended without a drop on the circle (circle was up \(sinceShown)) — hidden")
            panel.orderOut(nil)
        }
    }

    /// How long the checkmark stays after a drop before the circle goes away.
    static let checkmarkSeconds: TimeInterval = 2

    func hideAfterDrop() {
        let gesture = shownFor
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.checkmarkSeconds) { [self] in
            // A newer drag may already have reused the circle.
            guard gesture == shownFor else { return }
            panel.orderOut(nil)
            view.state = .idle
            log("circle", "checkmark shown for \(Int(Self.checkmarkSeconds))s — circle hidden")
        }
    }
}

private final class CircleView: NSView {
    enum State { case idle, hovering, dropped }
    weak var owner: DropCircle?
    var state = State.idle { didSet { needsDisplay = true } }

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
