import ApplicationServices
import CoreGraphics
import Foundation

/// Whose window a selection gesture actually landed on (issue #37).
///
/// A drag that looks like a text selection is not always one in the frontmost
/// app. A screenshot tool's region overlay is a window of ANOTHER app floating
/// over everything, and it takes the drag WITHOUT becoming frontmost — the app
/// underneath (Chrome, say) stays frontmost. Treating that drag as a selection in
/// Chrome pressed ⌘C there, backed up the clipboard, and — when the screenshot
/// tool wrote its picture during the 400 ms wait — mistook that write for the
/// copy and restored the backup over it: the screenshot was silently lost (seen
/// 2026-12-17: most "capture and copy" runs over Chrome ended with the previous
/// clipboard back). The system screenshot UI never reaches the global monitor,
/// which is why the same drag in other screenshot tools went unnoticed.
///
/// So a drag on another app's window never presses ⌘C (see `decide`). The
/// selection is still read the other ways when the keyboard focus has left the
/// frontmost app — typing in Spotlight, Alfred or Raycast, panels that never
/// become frontmost — and not at all while the focus stays in the frontmost app
/// (a screenshot overlay that does not take it), where it would only find
/// whatever is still selected there from before.
enum GestureTarget {
    /// The pid of the window `windowID` belongs to, or nil if the window server no
    /// longer knows it. A window-server round trip: call it off the main thread.
    static func ownerPID(ofWindow windowID: CGWindowID) -> pid_t? {
        guard windowID != 0,
              let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
              let info = list.first,
              let pid = info[kCGWindowOwnerPID as String] as? Int
        else { return nil }
        return pid_t(pid)
    }

    /// True when the gesture's mouse-down landed on a window of an app that is
    /// neither frontmost nor QDuo itself: there is no selection in the frontmost
    /// app to read. Unknown owner or frontmost (nil) → false, so a failed lookup
    /// never costs a real selection.
    static func landedOnAnotherApp(windowOwner: pid_t?, frontmost: pid_t?, ourselves: pid_t) -> Bool {
        guard let windowOwner, let frontmost else { return false }
        return windowOwner != frontmost && windowOwner != ourselves
    }

    /// What a selection gesture may do, given whose window it landed on and
    /// where the keyboard focus is.
    enum Decision: Equatable {
        /// An ordinary selection in the frontmost app (or nothing is known).
        case read
        /// On another app's window with the focus there too (Spotlight): read
        /// it, but never press ⌘C.
        case readWithoutCopy
        /// On another app's window with the focus still in the frontmost app (a
        /// screenshot overlay): there is nothing of this drag's to read.
        case ignore
    }

    static func decide(windowOwner: pid_t?, frontmost: pid_t?, ourselves: pid_t, focusOwner: pid_t?) -> Decision {
        guard landedOnAnotherApp(windowOwner: windowOwner, frontmost: frontmost, ourselves: ourselves) else {
            return .read
        }
        return focusOwner == frontmost ? .ignore : .readWithoutCopy
    }

    /// The pid of the app the focused element belongs to (local, no IPC).
    static func focusOwner(_ element: AXUIElement?) -> pid_t? {
        guard let element else { return nil }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid > 0 else { return nil }
        return pid
    }
}
