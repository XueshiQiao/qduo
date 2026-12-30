import SwiftUI
import XCTest

/// The result panel stops following a growing answer once the user scrolls it.
/// The windows here are never shown and the scroll events are handed straight to
/// the scroll view, so the real mouse is not touched.
@MainActor
final class UserScrollWatcherTests: XCTestCase {

    private final class State: ObservableObject {
        @Published var lines = 60
        var userScrolled = 0
    }

    /// The same arrangement as the result panel: a watcher behind the content, and
    /// a scroll to the bottom whenever the content changes.
    private struct Page: View {
        @ObservedObject var state: State
        var body: some View {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(0..<state.lines, id: \.self) { Text("line \($0)").frame(height: 20) }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(UserScrollWatcher { state.userScrolled += 1 })
                }
                .frame(width: 300, height: 130)
                .onChange(of: state.lines) { _ in
                    guard state.userScrolled == 0 else { return }
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
        }
    }

    private var window: NSWindow?

    override func tearDown() async throws { window = nil }

    private func makePage(lines: Int) throws -> (State, NSScrollView) {
        let state = State()
        state.lines = lines
        let host = NSHostingView(rootView: Page(state: state))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 130),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        self.window = window
        settle()
        return (state, try XCTUnwrap(Self.scrollView(in: host)))
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        if let found = view as? NSScrollView { return found }
        return view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }

    private func settle(_ seconds: TimeInterval = 0.2) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    /// One turn of a plain mouse wheel, given to the scroll view directly.
    private func turnWheel(_ scrollView: NSScrollView, by points: Int32) throws {
        let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                          wheel1: points, wheel2: 0, wheel3: 0))
        scrollView.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: event)))
        settle()
    }

    private func distanceToBottom(_ scrollView: NSScrollView) -> CGFloat {
        (scrollView.documentView?.frame.height ?? 0) - scrollView.contentView.bounds.maxY
    }

    func testTheAppsOwnScrollingIsNotTheUsers() throws {
        let (state, scrollView) = try makePage(lines: 60)
        state.lines = 80
        settle()
        XCTAssertEqual(distanceToBottom(scrollView), 0, accuracy: 2, "follows the growing text")
        XCTAssertEqual(state.userScrolled, 0)
    }

    func testASmallScrollStopsTheFollowing() throws {
        let (state, scrollView) = try makePage(lines: 60)
        state.lines = 80
        settle()
        try turnWheel(scrollView, by: 5)
        XCTAssertGreaterThan(state.userScrolled, 0, "a few points are enough")
        let kept = scrollView.contentView.bounds.minY
        state.lines = 120
        settle()
        XCTAssertEqual(scrollView.contentView.bounds.minY, kept, accuracy: 1, "the page stays where the user put it")
        XCTAssertGreaterThan(distanceToBottom(scrollView), 700)
    }

    func testAScrollOverTextThatFitsDoesNotCount() throws {
        let (state, scrollView) = try makePage(lines: 3)
        try turnWheel(scrollView, by: 5)
        XCTAssertEqual(state.userScrolled, 0)
    }

    func testTheTrackpadAndTheScrollerCount() throws {
        let (state, scrollView) = try makePage(lines: 60)
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
        XCTAssertEqual(state.userScrolled, 1)
    }

    func testAnotherScrollViewDoesNotCount() throws {
        let (state, _) = try makePage(lines: 60)
        NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: NSScrollView())
        XCTAssertEqual(state.userScrolled, 0)
    }
}
