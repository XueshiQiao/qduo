import AppKit

/// Facts the input monitor records on the main thread and the background
/// watchers read: which app is in front, and when the user last pressed ⌘C or
/// right-clicked (so a clipboard change can be tied to the action behind it).
final class Shared {
    static let shared = Shared()
    private let lock = NSLock()
    private var _front = "?"
    private var _lastCopyKey: (Date, String)?
    private var _lastRightClick: (Date, String)?

    var front: String { lock.withLock { _front } }
    func setFront(_ s: String) { lock.withLock { _front = s } }
    func copyKeyPressed() { let f = front; lock.withLock { _lastCopyKey = (Date(), f) } }
    func rightClicked() { let f = front; lock.withLock { _lastRightClick = (Date(), f) } }

    /// "⌘C 812.3ms ago in Chrome; right-click 2.1s ago in Chrome"
    var recentActions: String {
        lock.withLock {
            func ago(_ e: (Date, String)?) -> String {
                guard let (d, app) = e else { return "never" }
                return "\(ms(since: d)) ago in \(app)"
            }
            return "last ⌘C: \(ago(_lastCopyKey)); last right-click: \(ago(_lastRightClick))"
        }
    }

    static func describe(_ app: NSRunningApplication?) -> String {
        guard let app else { return "<none>" }
        return "\(app.localizedName ?? "?") (\(app.bundleIdentifier ?? "no bundle id"), pid \(app.processIdentifier))"
    }
}

/// Which app owns the topmost normal window under a screen point. Uses the
/// window list (owner name and pid need no screen-recording permission).
/// `point` is in Cocoa coordinates. Background thread only.
func windowOwner(at point: CGPoint, primaryHeight: CGFloat) -> String {
    let flipped = CGPoint(x: point.x, y: primaryHeight - point.y)
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    for w in list {
        guard let b = w[kCGWindowBounds as String] as? [String: CGFloat],
              let layer = w[kCGWindowLayer as String] as? Int else { continue }
        let r = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
        guard r.contains(flipped) else { continue }
        let owner = w[kCGWindowOwnerName as String] as? String ?? "?"
        let pid = w[kCGWindowOwnerPID as String] as? Int ?? -1
        if layer != 0 { continue }  // skip menus, overlays, our own circle
        return "\(owner) (pid \(pid), window \(Int(r.width))x\(Int(r.height)))"
    }
    return "<no normal window>"
}

// MARK: - Clipboard

/// Polls the general clipboard every 100ms on a background queue (macOS sends
/// no notification for clipboard changes) and dumps it whenever it changes.
final class ClipboardWatcher {
    private let queue = DispatchQueue(label: "probe.clipboard")
    private var timer: DispatchSourceTimer?
    private var lastCount = 0
    private var serial = 0

    func start() {
        queue.async { [self] in
            lastCount = NSPasteboard.general.changeCount
            log("clip", "watching the clipboard, starting changeCount=\(lastCount)")
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 0.1, repeating: 0.1)
            t.setEventHandler { [self] in tick() }
            t.resume()
            timer = t
        }
    }

    private func tick() {
        let count = NSPasteboard.general.changeCount
        guard count != lastCount else { return }
        let skipped = count - lastCount - 1
        lastCount = count
        serial += 1
        log("clip", "════ CLIPBOARD CHANGED #\(serial) → changeCount=\(count)\(skipped > 0 ? " (\(skipped) changes in between were missed)" : "")")
        log("clip", "  frontmost app: \(Shared.shared.front)")
        log("clip", "  \(Shared.shared.recentActions)")
        Dumper.dump(.general, tag: "clip", savePrefix: "clip\(serial)")
    }
}

// MARK: - Drag

/// Detects a drag session that starts anywhere on screen and, if it carries an
/// image, shows the small drop circle next to the pointer.
///
/// Detection: when the left button goes down we note the drag pasteboard's
/// changeCount; the app that starts a drag writes to that pasteboard, so a
/// change while the button is still down means "a drag started". Two signals
/// look for it and the log says which one saw it first: every global
/// mouse-dragged event, and a 30ms poll that runs while the button is down (in
/// case global events stop arriving once the system drag loop takes over).
final class DragWatcher {
    private let queue = DispatchQueue(label: "probe.drag")
    private let dragPB = NSPasteboard(name: .drag)
    private var poll: DispatchSourceTimer?
    private var gesture: Gesture?
    private var serial = 0

    /// Main thread: show the circle near this Cocoa point.
    var showCircle: ((CGPoint, Int) -> Void)?
    /// Main thread: the button came up; gesture number.
    var gestureEnded: ((Int) -> Void)?

    private struct Gesture {
        let number: Int
        let downAt: Date
        let downPoint: CGPoint
        let countAtDown: Int
        var draggedEvents = 0
        var maxDistance: CGFloat = 0
        var lastPoint: CGPoint
        var detected = false
        var ended = false
    }

    // Called on the main thread by the input monitor; all work hops to `queue`.

    func mouseDown(at p: CGPoint, primaryHeight: CGFloat) {
        let front = Shared.shared.front
        queue.async { [self] in
            serial += 1
            let count = dragPB.changeCount
            gesture = Gesture(number: serial, downAt: Date(), downPoint: p, countAtDown: count, lastPoint: p)
            log("drag", "── mouse down #\(serial) at (\(Int(p.x)),\(Int(p.y))), drag pasteboard changeCount=\(count), frontmost: \(front), window under pointer: \(windowOwner(at: p, primaryHeight: primaryHeight))")
            startPolling()
        }
    }

    func mouseDragged(to p: CGPoint) {
        queue.async { [self] in
            guard var g = gesture, !g.ended else { return }
            g.draggedEvents += 1
            g.lastPoint = p
            g.maxDistance = max(g.maxDistance, hypot(p.x - g.downPoint.x, p.y - g.downPoint.y))
            if g.draggedEvents == 1 { log("drag", "  first global mouse-dragged event \(ms(since: g.downAt)) after mouse down") }
            gesture = g
            check(via: "mouse-dragged event #\(g.draggedEvents)")
        }
    }

    func mouseUp(at p: CGPoint) {
        queue.async { [self] in end(via: "global mouse-up event", at: p) }
    }

    private func startPolling() {
        poll?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.03, repeating: 0.03)
        t.setEventHandler { [self] in
            if NSEvent.pressedMouseButtons & 1 == 0 {
                end(via: "poll saw the left button released", at: NSEvent.mouseLocation)
                return
            }
            check(via: "30ms poll")
        }
        t.resume()
        poll = t
    }

    private func check(via signal: String) {
        guard var g = gesture, !g.detected, !g.ended else { return }
        let count = dragPB.changeCount
        guard count != g.countAtDown else { return }
        g.detected = true
        gesture = g
        log("drag", "════ DRAG SESSION #\(g.number) detected by \(signal), \(ms(since: g.downAt)) after mouse down, pointer moved \(Int(g.maxDistance))pt (\(g.draggedEvents) dragged events so far), drag pasteboard changeCount \(g.countAtDown)→\(count)")
        let guessStart = Date()
        let (isImage, reason) = Dumper.quickGuess(dragPB)
        log("drag", "  quick guess from type names: image=\(isImage) — \(reason) (took \(ms(since: guessStart)))")
        if isImage {
            let n = g.number
            let downAt = g.downAt
            DispatchQueue.main.async { [self] in
                showCircle?(NSEvent.mouseLocation, n)
                log("drag", "  drop circle shown \(ms(since: downAt)) after mouse down")
            }
        } else {
            log("drag", "  not an image drag — circle NOT shown")
        }
        // The full dump reads every type while the drag is still going on. No
        // files are saved here; a drop saves what it receives.
        Dumper.dump(dragPB, tag: "drag", savePrefix: nil)
    }

    private func end(via signal: String, at p: CGPoint) {
        guard var g = gesture, !g.ended else { return }
        g.ended = true
        gesture = g
        poll?.cancel()
        poll = nil
        if g.detected || g.maxDistance > 3 {
            log("drag", "── gesture #\(g.number) ended (\(signal)) after \(ms(since: g.downAt)) at (\(Int(p.x)),\(Int(p.y))), moved max \(Int(g.maxDistance))pt, \(g.draggedEvents) global dragged events, drag session \(g.detected ? "WAS" : "was NOT") detected")
        }
        let n = g.number
        DispatchQueue.main.async { [self] in gestureEnded?(n) }
    }
}
