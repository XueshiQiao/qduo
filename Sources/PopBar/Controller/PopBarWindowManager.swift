import AppKit

/// Owns every PopBar window and is the single source of truth for which windows
/// exist (issue #13). There is exactly ONE transient (unpinned, recycled-per-
/// selection) window plus a set of PINNED windows that each live until their own
/// close button.
///
/// Ownership model:
///  - `transient` — the active popup for the latest selection. Recycled in place
///    on each new selection. Auto-dismiss (outside click) targets ONLY this one.
///  - `pinned` — windows the user pinned. Pinning "graduates" the current
///    transient into this set (it stays on screen with its content/stream intact)
///    and a FRESH transient is created for the next selection.
///
/// All per-window state (selection text, streaming/cancellation generations,
/// in-flight action `Task`) lives on each `PopBarSession` (its placement lives on
/// the session's `PopBarPanel`), so a new selection recycling the transient can
/// never cancel a pinned window's stream.
///
/// Main-thread only by convention (all callers invoke on main).
final class PopBarWindowManager {

    private static let log = FileLog("PopBar.Windows")

    private let llm: LLMService

    /// The single, shared mini-browser used by every session's web-preview action.
    private let webPreview = WebPreviewController()

    /// The single, shared Quick Look window used by every session's preview action.
    private let quickLook = QuickLookController()

    /// The active, unpinned popup. Always present; recreated after a pin graduates
    /// the previous one.
    private var transient: PopBarSession
    /// Pinned windows, each self-contained. Kept strongly here; releasing a session
    /// (removing it from this array, after `teardown` + `panel.hide`) deallocates
    /// its `NSPanel`.
    private var pinned: [PopBarSession] = []
    /// Windows that were pinned and then un-pinned, and ones left with an answer
    /// typed into them (`setTypedAside`). Un-pinning only drops the pin:
    /// the window stays up, and from then on closes like the transient does — an
    /// outside click or its close button.
    private var loose: [PopBarSession] = []
    /// A window's Pause action was used. Set by the controller.
    var onPause: (() -> Void)?
    /// A window's Settings action was used. Set by the controller.
    var onOpenSettings: (() -> Void)?

    /// How far to nudge a new transient when a pinned window already sits at ~the
    /// same anchor, so stacked windows don't perfectly overlap (issue #13).
    private let stackOffset: CGFloat = 26
    private let overlapRadius: CGFloat = 24

    init(llm: LLMService) {
        self.llm = llm
        transient = PopBarSession(llm: llm)
        wireTransient()
    }

    // MARK: - Queries (used by the controller's trigger/dismiss logic)

    /// The transient popup is currently up and showing its action buttons (safe to
    /// refresh the captured selection under it in place).
    var transientIsShowingActions: Bool {
        transient.isVisible && transient.isShowingActions
    }

    /// The transient popup is visible and not pinned — the only window an outside
    /// click should auto-dismiss (pinned windows persist until their own close).
    var transientIsVisibleUnpinned: Bool {
        transient.isVisible && !transient.isPinned
    }

    #if DEBUG
    var transientForSelfTest: PopBarSession { transient }
    #endif

    /// Something an outside click should close: the transient, or an un-pinned window.
    var hasDismissableWindow: Bool { transientIsVisibleUnpinned || !loose.isEmpty }

    // MARK: - Selection → show (transient)

    /// Refresh the transient window's captured selection in place (double→triple-
    /// click growing the same selection). No hide/reposition → no flicker, so the
    /// window's anchor is left untouched (it stays where it was placed).
    ///
    /// The text changes at once; then every `when` is worked out again for it. A
    /// word grown into a line may be a different kind of text, and the ring would
    /// otherwise keep the actions that suited the word. The ring is only touched
    /// when the answer differs.
    func refreshTransientSelection(text: String, url: URL?, source: SelectionSource?, element: AXUIElement? = nil,
                                   actions: [PopBarActionConfig], origin: HistoryOrigin? = nil, linked: LinkedText? = nil) {
        guard transient.isShowingActions else { return }
        transient.refreshSelection(text: text, url: url, source: source, element: element, origin: origin,
                                   linked: linked, all: actions)
        let session = transient
        WhenGate.shared.resolve(actions, text: text, appBundleID: origin?.appBundleID,
                                linkHint: url != nil || !(linked?.urls.isEmpty ?? true),
                                isEditable: source?.isEditable,
                                request: SuggestEngine.shared.request(for: actions)) { [weak session] shown, worked in
            guard let session, session.isShowingActions else { return }
            session.refreshActions(shown, worked: worked)
        }
    }

    /// Show (or recycle) the transient window for a new selection. Works regardless
    /// of how many pinned windows exist.
    /// `applyConditions`: hide the actions whose `when` says no for this
    /// selection (docs/plugin-system.html, section 9). Worked out off the main
    /// thread within 30 ms; the popup appears when the answer is in. Without
    /// any `when` it appears at once, as before.
    func showTransient(text: String, url: URL?, source: SelectionSource? = nil, element: AXUIElement? = nil,
                       anchor: CGPoint, actions: [PopBarActionConfig], origin: HistoryOrigin? = nil,
                       linked: LinkedText? = nil, applyConditions: Bool = true) {
        setTypedAside()
        let present: ([PopBarActionConfig], SuggestWorked?) -> Void = { [weak self] shown, worked in
            guard let self else { return }
            // The stacking nudge is worked out from the capsule's geometry (bottom-center a
            // little above the anchor). The wheel is centred ON its anchor instead, and
            // should stay on the pointer, so it is never nudged.
            let placed = PopBarPreferences.style.isWheel ? anchor : self.offsetAwayFromPinned(anchor)
            self.transient.show(text: text, url: url, source: source, element: element, anchor: placed, actions: shown,
                                origin: origin, linked: linked, worked: worked, all: actions)
            PopupCounter.count(text: text, origin: origin, recommended: worked?.fittingIDs ?? [])
        }
        guard applyConditions else {
            WhenGate.shared.invalidate()
            return present(actions, nil)
        }
        WhenGate.shared.resolve(actions, text: text, appBundleID: origin?.appBundleID,
                                linkHint: url != nil || !(linked?.urls.isEmpty ?? true),
                                isEditable: source?.isEditable,
                                request: SuggestEngine.shared.request(for: actions), show: present)
    }

    /// Show the transient window for text that came with a request to run one
    /// action on it (a URL from another app), and run that action in it.
    func showTransientAndRun(_ action: PopBarActionConfig, text: String, anchor: CGPoint,
                             actions: [PopBarActionConfig], origin: HistoryOrigin?) {
        showTransient(text: text, url: nil, anchor: anchor, actions: actions, origin: origin, applyConditions: false)
        // On the next turn of the main queue, not now: the panel places itself
        // and comes to the front in a block it has just queued there. Running
        // first would let the result measure itself against the panel's OLD
        // frame (a popup at the previous one's position), and an action that
        // closes the popup (Copy) would be followed by that block bringing it
        // back. Queued after it, the action runs on a placed, visible panel.
        let session = transient
        DispatchQueue.main.async {
            guard session.isShowingActions else { return }   // dismissed in between
            session.runAction(action)
        }
    }

    /// Dismiss the transient window (outside click / auto-dismiss). Pinned windows
    /// are untouched.
    func dismissTransient() {
        WhenGate.shared.invalidate()
        transient.hide()
    }

    /// A click outside every popup: the transient goes, and so does every
    /// un-pinned window. Pinned ones stay, and so does one with an answer typed
    /// into it: a click on the page it is about must not throw that away.
    /// `isScroll`: one that asks for text stays even while nothing is typed.
    func dismissOnOutsideClick(isScroll: Bool = false) {
        WhenGate.shared.invalidate()
        setTypedAside()
        if !(isScroll && transient.asksForText) { transient.hide() }
        for session in loose where !session.holdsTypedText && !(isScroll && session.asksForText) { closeLoose(session) }
    }

    /// The transient is recycled for the next selection, so one with an answer
    /// typed into it goes among the un-pinned windows, which closes it like them
    /// once the answer is sent.
    private func setTypedAside() {
        guard transient.holdsTypedText else { return }
        let typed = transient
        rewireAsPinned(typed)
        wireAsLoose(typed)
        loose.append(typed)
        Self.log.info("set a window with typed text aside")
        transient = PopBarSession(llm: llm)
        wireTransient()
    }

    // MARK: - Broadcast (settings live updates)

    func setAutoExpandHeight(_ on: Bool) {
        transient.setAutoExpandHeight(on)
        for session in pinned { session.setAutoExpandHeight(on) }
    }

    func setResultFontSize(_ size: Double) {
        transient.setResultFontSize(size)
        for session in pinned { session.setResultFontSize(size) }
    }

    func setWheelLayout(_ layout: WheelLayout) {
        transient.setWheelLayout(layout)
        for session in pinned { session.setWheelLayout(layout) }
    }

    func setCapsuleSizes(icon: Double, label: Double) {
        transient.setCapsuleSizes(icon: icon, label: label)
        for session in pinned { session.setCapsuleSizes(icon: icon, label: label) }
    }

    // MARK: - Lifecycle

    /// Hide & release everything (controller stop / tool shutdown).
    func closeAll() {
        WhenGate.shared.invalidate()
        transient.hide()
        for session in pinned {
            session.teardown()
            session.panel.hide()
        }
        pinned.removeAll()
        for session in loose {
            session.teardown()
            session.panel.hide()
        }
        loose.removeAll()
        webPreview.close()
        quickLook.close()
    }

    // MARK: - Pin promotion & close

    /// Wire the transient session's panel callbacks. The transient's pin button
    /// GRADUATES it into the pinned set and spins up a fresh transient.
    private func wireTransient() {
        let session = transient
        session.panel.model.onAction = { [weak session] action in session?.runAction(action) }
        // Wheel styles only: when the pointer leaves the ring (and the user's auto-hide
        // setting is on), dismiss the transient — same as an outside click would. Guard
        // on "still showing the ring": clicking an action removes the wheel view, which
        // ALSO fires the hover's `.ended`; without this guard that stray event would
        // dismiss the result panel we just opened (the auto-hide must not touch results).
        session.panel.model.onExitRing = { [weak self, weak session] in
            guard let session, session.isShowingActions else { return }
            self?.dismissTransient()
        }
        // Copying never closes a window — pinned, un-pinned or transient.
        session.panel.model.onCopyResult = { [weak session] text, markdown in
            session?.copyResult(text, markdown: markdown)
        }
        session.panel.model.onReplaceResult = { [weak session] text, markdown in
            session?.replaceResult(text, markdown: markdown)
        }
        session.panel.model.onClose = { [weak self] in self?.dismissTransient() }
        session.panel.model.onTogglePin = { [weak self] in self?.pinTransient() }
        // A `.none` outcome (e.g. the Copy action) closes the transient.
        session.onDismissOutcome = { [weak self] in self?.dismissTransient() }
        // The web-preview action opens the shared mini-browser.
        session.onWebPreview = { [weak self] url in self?.webPreview.open(url) }
        // The Quick Look action opens the shared preview window.
        session.onQuickLook = { [weak self] url in self?.quickLook.open(url) }
        session.onPause = { [weak self] in self?.onPause?() }
        session.onOpenSettings = { [weak self] in self?.onOpenSettings?() }
    }

    /// Promote the current transient into the pinned set and create a fresh
    /// transient for the next selection. The graduated window keeps its content and
    /// any in-flight stream untouched.
    private func pinTransient() {
        let graduated = transient
        graduated.panel.setPinned(true)
        rewireAsPinned(graduated)
        pinned.append(graduated)
        let count = pinned.count
        Self.log.info("pinned a window — now \(count) pinned")

        // Fresh transient for the next selection.
        transient = PopBarSession(llm: llm)
        wireTransient()
    }

    /// Re-point a graduated session's panel callbacks at itself, so its close / pin
    /// / copy act on THIS window only and never on the (new) transient.
    private func rewireAsPinned(_ session: PopBarSession) {
        session.panel.model.onAction = { [weak session] action in session?.runAction(action) }
        // Copying keeps the window open, as it does everywhere.
        session.panel.model.onCopyResult = { [weak session] text, markdown in
            session?.copyResult(text, markdown: markdown)
        }
        session.panel.model.onReplaceResult = { [weak session] text, markdown in
            session?.replaceResult(text, markdown: markdown)
        }
        session.panel.model.onClose = { [weak self, weak session] in
            guard let session else { return }
            self?.closePinned(session)
        }
        // Un-pinning only drops the pin; the window stays where it is (see `loose`).
        session.panel.model.onTogglePin = { [weak self, weak session] in
            guard let session else { return }
            self?.unpin(session)
        }
        session.onDismissOutcome = { [weak self, weak session] in
            guard let session else { return }
            self?.closePinned(session)
        }
        session.onWebPreview = { [weak self] url in self?.webPreview.open(url) }
        // The Quick Look action opens the shared preview window.
        session.onQuickLook = { [weak self] url in self?.quickLook.open(url) }
        session.onPause = { [weak self] in self?.onPause?() }
        session.onOpenSettings = { [weak self] in self?.onOpenSettings?() }
    }

    /// Drop a pinned window's pin without closing it.
    private func unpin(_ session: PopBarSession) {
        guard let index = pinned.firstIndex(where: { $0 === session }) else { return }
        pinned.remove(at: index)
        session.panel.setPinned(false)
        loose.append(session)
        wireAsLoose(session)
        Self.log.info("unpinned a window — \(self.pinned.count) pinned, \(self.loose.count) unpinned open")
    }

    private func wireAsLoose(_ session: PopBarSession) {
        session.panel.model.onClose = { [weak self, weak session] in
            guard let session else { return }
            self?.closeLoose(session)
        }
        session.panel.model.onTogglePin = { [weak self, weak session] in
            guard let self, let session, let i = self.loose.firstIndex(where: { $0 === session }) else { return }
            self.loose.remove(at: i)
            session.panel.setPinned(true)
            self.rewireAsPinned(session)
            self.pinned.append(session)
        }
        session.onDismissOutcome = { [weak self, weak session] in
            guard let session else { return }
            self?.closeLoose(session)
        }
    }

    private func closeLoose(_ session: PopBarSession) {
        guard let index = loose.firstIndex(where: { $0 === session }) else { return }
        session.teardown()
        session.panel.hide()
        loose.remove(at: index)
    }

    /// Close one pinned window: cancel its stream, hide it, and drop our strong
    /// reference so its `NSPanel` deallocates. Other pinned windows are untouched.
    private func closePinned(_ session: PopBarSession) {
        guard let index = pinned.firstIndex(where: { $0 === session }) else { return }
        session.teardown()
        session.panel.hide()
        pinned.remove(at: index)
        let count = pinned.count
        Self.log.info("closed a pinned window — now \(count) pinned")
    }

    // MARK: - Stacking

    /// If a pinned window already sits at ~the same spot the new transient would
    /// land, nudge the transient diagonally so the two don't perfectly overlap.
    ///
    /// `PopBarPanel.show(at:)` places a fresh popup with its bottom-center just
    /// above the selection anchor (`clampedOrigin`: bottom-center ≈ `(anchor.x,
    /// anchor.y + 12)`). So we compare the prospective transient's bottom-center to
    /// each pinned window's ACTUAL current bottom-center (the SAME geometric
    /// reference, and one that tracks user drags — issue #11/#13) rather than
    /// mixing a raw anchor with a window center. We offset the bottom-center, then
    /// convert back to the equivalent anchor for `show(at:)`.
    private func offsetAwayFromPinned(_ anchor: CGPoint) -> CGPoint {
        let anchorLift: CGFloat = 12   // matches clampedOrigin's `anchor.y + 12`
        let pinnedBottoms = pinned.map { $0.currentBottomCenter }
        var bottom = CGPoint(x: anchor.x, y: anchor.y + anchorLift)
        var guardCount = 0
        while pinnedBottoms.contains(where: { hypot($0.x - bottom.x, $0.y - bottom.y) < overlapRadius }),
              guardCount < pinnedBottoms.count + 1 {
            bottom.x += stackOffset
            bottom.y -= stackOffset
            guardCount += 1
        }
        return CGPoint(x: bottom.x, y: bottom.y - anchorLift)
    }
}
