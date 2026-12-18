import AppKit

/// Notices a drag that starts anywhere on screen and says whether it carries
/// an image.
///
/// How: at each left-button press the drag pasteboard's change count is noted;
/// the app that starts a drag writes to that pasteboard, so a change while the
/// button is still down means a drag has begun. Measured: 21–320ms after the
/// press, with the pointer moved 2–11pt. Two signals look for the change,
/// because each one was first in some of the measured drags: every global
/// mouse-dragged event, and a 30ms poll while the button is down.
///
/// Its own global monitor, separate from `GlobalInputMonitor`, so the
/// experiment can be switched on and off without touching the selection path.
/// The monitor's handler runs on the main thread and only hands the event to
/// `queue`; every pasteboard read happens there.
final class DragSessionWatcher {

    private static let log = FileLog("PopBar.ImageDrop")

    /// Main thread: an image drag began; its gesture number.
    var onImageDrag: ((Int) -> Void)?
    /// Main thread: the button that started gesture `n` came up.
    var onGestureEnded: ((Int) -> Void)?

    private var monitor: Any?
    var isRunning: Bool { monitor != nil }

    // Everything below is touched on `queue` only.
    private let queue = DispatchQueue(label: "qduo.imagedrop.watch")
    private let dragPasteboard = NSPasteboard(name: .drag)
    private var poll: DispatchSourceTimer?
    private var gesture: Gesture?
    private var serial = 0

    private struct Gesture {
        let number: Int
        let downAt: Date
        let countAtDown: Int
        let app: String
        var detected = false
        var ended = false
    }

    // MARK: - Lifecycle (main thread)

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            self?.handle(event)
        }
        Self.log.info("drag watcher started")
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        queue.async { [self] in
            poll?.cancel()
            poll = nil
            gesture = nil
        }
        Self.log.info("drag watcher stopped")
    }

    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }

    private func handle(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?"
            queue.async { [self] in began(app: app) }
        case .leftMouseDragged:
            queue.async { [self] in check(via: "dragged event") }
        case .leftMouseUp:
            queue.async { [self] in end(via: "mouse-up event") }
        default:
            break
        }
    }

    // MARK: - Detection (queue)

    private func began(app: String) {
        serial += 1
        gesture = Gesture(number: serial, downAt: Date(), countAtDown: dragPasteboard.changeCount, app: app)
        poll?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.03, repeating: 0.03)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            if NSEvent.pressedMouseButtons & 1 == 0 {
                self.end(via: "poll saw the button up")
            } else {
                self.check(via: "30ms poll")
            }
        }
        timer.resume()
        poll = timer
    }

    private func check(via signal: String) {
        guard var g = gesture, !g.detected, !g.ended else { return }
        let count = dragPasteboard.changeCount
        guard count != g.countAtDown else { return }
        g.detected = true
        gesture = g
        // Once seen, the poll only has to notice the button coming up.
        let pb = dragPasteboard
        let types = (pb.types ?? []).map(\.rawValue)
        let decision = ImageDragClassifier.classify(types: types) { type in
            (pb.pasteboardItems ?? []).compactMap { $0.string(forType: .init(type)) }
        }
        Self.log.info("drag #\(g.number) from \(g.app) seen by \(signal) \(Int(Date().timeIntervalSince(g.downAt) * 1000))ms after the press, drag pasteboard \(g.countAtDown)→\(count) — image: \(decision.isImage) (\(decision.reason))")
        Self.log.info("drag #\(g.number) types (\(types.count)): \(types.joined(separator: ", "))")
        guard decision.isImage else { return }
        let n = g.number
        DispatchQueue.main.async { [weak self] in self?.onImageDrag?(n) }
        // Development: everything the drag offers while it is still going on,
        // into the log and to disk (after the circle is already on its way).
        ImageDropDump.dump(pb, label: "drag\(n)")
    }

    private func end(via signal: String) {
        guard var g = gesture, !g.ended else { return }
        g.ended = true
        gesture = g
        poll?.cancel()
        poll = nil
        guard g.detected else { return }
        Self.log.info("drag #\(g.number) ended (\(signal)) \(Int(Date().timeIntervalSince(g.downAt) * 1000))ms after the press")
        let n = g.number
        DispatchQueue.main.async { [weak self] in self?.onGestureEnded?(n) }
    }
}
