import AppKit
import ApplicationServices

// Image probe: logs, in detail, what macOS hands over when the user copies an
// image, drags an image, or points at an image and presses ⌃⌥I — in Chrome,
// WeChat, Mail or anywhere else. Its findings decide how QDuo will pick up
// images. Run it with scripts/image-probe.sh; see Tools/ImageProbe/README.md.

let args = CommandLine.arguments
func argument(_ name: String) -> String? {
    args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
}

guard let out = argument("--out") else {
    FileHandle.standardError.write(Data("usage: image-probe --out <folder> [--selftest]\n".utf8))
    exit(2)
}
ProbeLog.shared = try ProbeLog(dir: URL(fileURLWithPath: out, isDirectory: true))
// AppKit reports exceptions it swallows (for example inside a drop callback)
// on stderr; keep them next to the log instead of losing them in the terminal.
// This file is NOT masked — check it with a filter before reading it back.
freopen(URL(fileURLWithPath: out).appendingPathComponent("stderr.log").path, "a", stderr)

if args.contains("--selftest") {
    exit(SelfTest.run() ? 0 : 1)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

// MARK: - Environment

let pi = ProcessInfo.processInfo
log("env", "image probe started, pid \(pi.processIdentifier), macOS \(pi.operatingSystemVersionString)")
log("env", "log folder: \(Redact.path(out))")
log("env", "accessibility trusted: \(AXIsProcessTrusted()) (needed for global mouse/key events and ⌃⌥I)")
log("env", "screen recording allowed: \(CGPreflightScreenCaptureAccess()) (not used; only reported)")
for (i, s) in NSScreen.screens.enumerated() {
    log("env", "screen \(i): frame \(Int(s.frame.minX)),\(Int(s.frame.minY)) \(Int(s.frame.width))x\(Int(s.frame.height)) scale \(s.backingScaleFactor)x")
}
Shared.shared.setFront(Shared.describe(NSWorkspace.shared.frontmostApplication))
log("env", "frontmost app: \(Shared.shared.front)")

// MARK: - Wiring

let clipboard = ClipboardWatcher()
let drags = DragWatcher()
let circle = DropCircle()
drags.showCircle = { point, gesture in circle.show(near: point, gesture: gesture) }
drags.gestureEnded = { gesture in circle.gestureEnded(gesture) }

NSWorkspace.shared.notificationCenter.addObserver(
    forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
) { note in
    let running = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
    Shared.shared.setFront(Shared.describe(running))
    log("app", "frontmost app is now \(Shared.shared.front)")
}

// Global monitors run on the main thread; each handler only records the event
// and hands work to a background queue. Typed keys are never logged — only ⌘C
// and the ⌃⌥I probe key are recognised.
let primaryHeight = NSScreen.screens.first?.frame.maxY ?? 0
let monitor = NSEvent.addGlobalMonitorForEvents(
    matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .keyDown]
) { e in
    let p = NSEvent.mouseLocation
    switch e.type {
    case .leftMouseDown: drags.mouseDown(at: p, primaryHeight: primaryHeight)
    case .leftMouseDragged: drags.mouseDragged(to: p)
    case .leftMouseUp: drags.mouseUp(at: p)
    case .rightMouseDown:
        Shared.shared.rightClicked()
        log("input", "right-click at (\(Int(p.x)),\(Int(p.y))) in \(Shared.shared.front)")
    case .keyDown:
        let mods = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if e.keyCode == 8, mods == .command {  // C
            Shared.shared.copyKeyPressed()
            log("input", "⌘C pressed in \(Shared.shared.front)")
        } else if e.keyCode == 34, mods == [.control, .option] {  // I
            PointProbe.trigger()
        }
    default: break
    }
}
log("env", "global event monitor installed: \(monitor != nil)")
clipboard.start()

// MARK: - Shutdown

var signalSources: [DispatchSourceSignal] = []
for sig in [SIGINT, SIGTERM] {
    signal(sig, SIG_IGN)
    let s = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    s.setEventHandler {
        log("env", "stopping (signal \(sig))")
        ProbeLog.shared.flush()
        exit(0)
    }
    s.resume()
    signalSources.append(s)
}

log("env", """
ready. Try in each app: (1) copy an image (right-click > Copy Image, or ⌘C), \
(2) drag an image and drop it on the small circle that appears, \
(3) point at an image and press ⌃⌥I. Stop with Ctrl-C.
""")
app.run()
