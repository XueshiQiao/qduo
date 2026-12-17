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
}
