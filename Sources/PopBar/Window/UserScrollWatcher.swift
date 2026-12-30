import AppKit
import SwiftUI

/// Says when the USER scrolls the scroll view this view sits in — never when the
/// app scrolls it. Put it in the background of the scroll view's content.
///
/// The result panel follows a growing answer at its bottom until the user
/// scrolls; from then on it leaves the page where the user put it.
///
/// AppKit's live-scroll notifications make exactly this distinction: they are
/// posted for the trackpad, the mouse wheel and the scroller, and not for a
/// scroll made in code. SwiftUI's own `onScrollPhaseChange` needs macOS 15.
struct UserScrollWatcher: NSViewRepresentable {
    let onUserScroll: () -> Void

    func makeNSView(context: Context) -> UserScrollProbe {
        let probe = UserScrollProbe()
        probe.onUserScroll = onUserScroll
        return probe
    }

    func updateNSView(_ probe: UserScrollProbe, context: Context) {
        probe.onUserScroll = onUserScroll
    }
}

final class UserScrollProbe: NSView {
    var onUserScroll: (() -> Void)?
    private weak var watched: NSScrollView?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        watch(window == nil ? nil : enclosingScrollView)
    }

    /// Never in the way of a click or a text selection.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func watch(_ scrollView: NSScrollView?) {
        guard scrollView !== watched else { return }
        let center = NotificationCenter.default
        // `willStart` comes before the first movement of a trackpad scroll or a
        // drag of the scroller; a plain mouse wheel only posts `didLiveScroll`.
        let names = [NSScrollView.willStartLiveScrollNotification, NSScrollView.didLiveScrollNotification]
        if let watched { names.forEach { center.removeObserver(self, name: $0, object: watched) } }
        watched = scrollView
        guard let scrollView else { return }
        for name in names {
            center.addObserver(self, selector: #selector(userScrolled(_:)), name: name, object: scrollView)
        }
    }

    @objc private func userScrolled(_ note: Notification) {
        guard let scrollView = watched, let content = scrollView.documentView else { return }
        // A swipe over an answer that still fits moves nothing, so it does not
        // count: the panel goes on following once the answer outgrows it.
        guard content.frame.height > scrollView.contentView.bounds.height + 1 else { return }
        onUserScroll?()
    }
}
