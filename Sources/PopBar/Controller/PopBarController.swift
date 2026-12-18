import AppKit

/// The app-lifetime coordinator that wires the layers together: it listens for
/// selection gestures (trigger), resolves the selected text (selection), and asks
/// the window manager to show / recycle the capsule. Per-window concerns (which
/// windows exist, pin promotion, each window's action/stream lifecycle) live in
/// `PopBarWindowManager` + `PopBarSession`, so multiple pinned windows can coexist
/// and a new selection never disturbs a pinned window (issue #13).
///
/// Main-thread only by convention (like `GuardianReaper`): `NSEvent` monitor
/// callbacks, SwiftUI callbacks, and `activate()` all arrive on main. The one
/// piece that runs off-main is the resolver `Task`, which hops back to main
/// before touching any window.
final class PopBarController {

    private static let log = FileLog("PopBar")

    private let resolver: SelectionResolver
    private let monitor: GlobalInputMonitor
    private let windows: PopBarWindowManager
    private let llm: LLMService
    private let actionStore: ActionStore
    /// The screenshot-OCR front-step (hotkey → drag-select → OCR → capsule). Reuses
    /// this controller's window manager + actions; its lifecycle is independent of the
    /// selection monitor (see `startOCRIfEnabled`).
    private let ocr: ScreenOCRController

    /// Screen point the transient capsule's CURRENT selection is anchored to (the
    /// selection's raw mouse-up location), used to suppress flicker from a
    /// double→triple-click re-trigger. Kept here (not on the window) because the
    /// window's own anchor may be offset to avoid overlapping a pinned window.
    private var lastAnchor: CGPoint = .zero
    /// How close a new trigger must be to the current capsule to be treated as
    /// the same selection (keep it, don't re-read/re-show).
    private let sameSelectionRadius: CGFloat = 40
    /// Drag events since the last mouse-down. A popup kept open through a multi-
    /// click press is closed once that press turns into a drag.
    private var dragsSincePress = 0
    /// How many drag events make a press a drag — the same number
    /// `DragSelectGesture` is given, so a hand that shakes during a click closes
    /// nothing.
    private static let dragThreshold = 3
    /// The popup hotkey (issue #4), registered while `popupHotKeyEnabled` is on.
    /// A key combination or a double tap of one modifier.
    private var popupHotKey: HotKeyRegistration?
    /// The combo `popupHotKey` is registered for, so a changed config is told
    /// from an unchanged one (`reconcilePopupHotKey`).
    private var popupHotKeyTrigger: HotKeyTrigger?
    private var resolveTask: Task<Void, Never>?
    /// Bumped per trigger so a slow/canceled resolve can't act on the panel after
    /// a newer trigger has taken over — and per mouse-down, so a read still running
    /// when the next press begins shows nothing (`handleDismiss`). A scroll or a
    /// key-down does not bump it. The read itself is left to finish: cancelling it
    /// part-way could skip the clipboard restore after a simulated ⌘C.
    private var resolveGeneration = 0
    /// A popup's Pause action was used. The store answers it, because the paused
    /// state is the store's: it persists it and the menu bar and sidebar show it.
    var onPauseRequested: (() -> Void)?
    /// A popup's Settings action was used. The menu bar controller answers it,
    /// since it owns the settings window.
    var onSettingsRequested: (() -> Void)?
    /// The clipboard-input experiment: the popup hotkey with nothing selected
    /// opens the ring on what was copied last (`ClipboardInputSetting`).
    private lazy var clipboardInput = ClipboardInputController(windows: windows, actionStore: actionStore)
    /// The image-drop experiment (`ImageDropSetting`): live only while the popup
    /// is (not paused, monitor running) and the switch is on.
    private lazy var imageDrop = ImageDropController(windows: windows, actionStore: actionStore) { [weak self] in
        PopBarPreferences.popupEnabled && (self?.monitor.isRunning ?? false)
    }

    init(llm: LLMService, actionStore: ActionStore) {
        self.llm = llm
        self.actionStore = actionStore
        self.windows = PopBarWindowManager(llm: llm)
        self.ocr = ScreenOCRController(windows: windows, actionStore: actionStore)
        let accessibility = AccessibilityStrategy()
        let clipboardCopy = ClipboardCopyStrategy()
        resolver = SelectionResolver(strategies: [
            // Listed apps only (Chrome): readable, but the text is taken from a ⌘C
            CopyFirstStrategy(accessibility: accessibility, copy: clipboardCopy.copyAndRead),
            accessibility,             // fast, side-effect-free; preferred
            CopyOnSelectStrategy(),    // terminals (OTTY) that copy-on-select; reads the clipboard directly
            clipboardCopy,             // fallback for browsers / Electron / custom views
        ])
        monitor = GlobalInputMonitor(gestures: [
            DragSelectGesture(dragThreshold: Self.dragThreshold),
            DoubleClickGesture(),
        ])
        windows.onPause = { [weak self] in self?.onPauseRequested?() }
        windows.onOpenSettings = { [weak self] in self?.onSettingsRequested?() }
        monitor.onTrigger = { [weak self] in self?.handleTrigger() }
        monitor.onDismiss = { [weak self] event in self?.handleDismiss(event) }
    }

    /// Whether the global input monitor is on. It runs whenever the popup can
    /// open from a selection OR from the popup hotkey — see `wantsMonitor`.
    var isRunning: Bool { monitor.isRunning }

    /// The monitor is needed while paused too if the popup hotkey is on: it keeps
    /// the clipboard baseline at each mouse-down that the terminal read path
    /// compares against (`CopyOnSelectStrategy`), and it closes a popup the
    /// hotkey opened when the user clicks elsewhere. It only watches — a paused
    /// app still never reads a selection by itself (see `handleTrigger`).
    private var wantsMonitor: Bool {
        PopBarPreferences.popupEnabled || PopBarPreferences.popupHotKeyEnabled
    }

    // MARK: - Lifecycle (call on main)

    /// Start monitoring, unless the Accessibility permission is missing — without
    /// it there is nothing to monitor with — or the user paused the popup.
    ///
    /// A paused app sits in the menu bar doing nothing, so it must never look like
    /// the app doing something: the menu bar icon and the settings sidebar both
    /// say "paused" for as long as it is.
    ///
    /// `prompt: false` skips the system's Accessibility dialog: on a first launch
    /// the onboarding guide explains the permission first and asks from its own
    /// button, and the system shows that dialog only once per app.
    func startIfPermitted(prompt: Bool = true) {
        guard AccessibilityAuthorizer.isTrusted else {
            Self.log.info("not trusted for Accessibility yet — \(prompt ? "asking" : "not asking yet"), starting once granted")
            if prompt { AccessibilityAuthorizer.prompt() }
            return
        }
        start()
    }

    /// Start global monitoring. No-op without the Accessibility permission, and
    /// while paused with no popup hotkey — every start path comes through here, so
    /// this one check is what keeps a pause from being undone by a permission
    /// refresh.
    func start() {
        defer { imageDrop.reconcile(); clipboardInput.reconcile() }
        guard !monitor.isRunning else { return }
        guard wantsMonitor else {
            Self.log.info("paused — not starting")
            return
        }
        guard AccessibilityAuthorizer.isTrusted else {
            Self.log.warn("no Accessibility permission — not starting")
            return
        }
        monitor.start()
        Self.log.info("started\(PopBarPreferences.popupEnabled ? "" : " (paused; watching for the popup hotkey)")")
    }

    /// Close every popup and drop any read in flight, then keep the monitor only
    /// if the popup hotkey still needs it. What a pause does, and what turning
    /// the hotkey off while paused does.
    func stop() {
        defer { imageDrop.reconcile() }
        resolveTask?.cancel()
        resolveGeneration &+= 1
        windows.closeAll()
        if wantsMonitor {
            Self.log.info("paused — monitor kept for the popup hotkey")
            return
        }
        monitor.stop()
        // OCR is deliberately NOT stopped here: its lifecycle is independent of the
        // selection monitor, so disabling the selection popup must not kill the OCR
        // hotkey. Full OCR teardown happens via `stopScreenOCR()` on tool shutdown.
        Self.log.info("stopped")
    }

    #if DEBUG
    /// Debug: `--image-drop-check <path>` — see `ImageDropController.debugCheck`.
    func checkImageDrop(file url: URL) { imageDrop.debugCheck(file: url) }
    func checkImageDrop(pasteboard name: String) { imageDrop.debugCheck(pasteboard: name) }
    func checkClipboardInput(renderTo folder: URL) { clipboardInput.debugCheck(renderTo: folder) }
    #endif

    // MARK: - Screenshot OCR (independent front-step)

    /// Register the screenshot-OCR hotkey if the user opted in. Independent of the
    /// selection monitor — a key combination needs Screen Recording, not
    /// Accessibility, so it starts even when the selection popup is off. A double
    /// tap also needs Accessibility to be heard in other apps.
    func startOCRIfEnabled() { ocr.reconcile() }

    /// Make the registered OCR hotkey match the config: off, or the recorded
    /// one. Launch, the settings switch and a replaced config all come here.
    /// Returns false when it is on and could not be registered (taken).
    @discardableResult
    func reconcileScreenOCR() -> Bool { ocr.reconcile() }

    /// Unregister the OCR hotkey.
    func stopScreenOCR() { ocr.stop() }

    /// Start a screenshot-OCR capture right now, without the hotkey. The menu bar
    /// uses this: the hotkey is the fast path, but it should not be the ONLY path
    /// — a combo can be taken by another app, and then the feature is unreachable.
    func triggerScreenOCR() { ocr.triggerCapture() }

    /// Persist + re-register the OCR hotkey. Returns false if the new one is taken
    /// (the previous one is kept registered so the user is never left without one).
    @discardableResult
    func setScreenOCRHotKey(_ trigger: HotKeyTrigger) -> Bool { ocr.setHotKey(trigger) }

    /// Whether the OCR global hotkey is currently registered (may be false even when
    /// `screenOCREnabled` is true, if the combo was taken at launch).
    var screenOCRIsRegistered: Bool { ocr.isEnabled }

    /// Stop everything, the monitor included (app shutdown).
    func shutdown() {
        resolveTask?.cancel()
        resolveGeneration &+= 1
        monitor.stop()
        windows.closeAll()
        popupHotKey?.invalidate()
        popupHotKey = nil
        popupHotKeyTrigger = nil
    }

    // MARK: - Popup hotkey (issue #4)

    /// Register the popup hotkey if the user turned it on and recorded one (app
    /// launch). Needs no permission to register; reading the selection when it is
    /// pressed needs Accessibility, like every read.
    func startPopupHotKeyIfEnabled() { reconcilePopupHotKey() }

    /// Whether the popup hotkey is registered right now. False while it is off,
    /// while none is recorded, and when the recorded combo is taken.
    var popupHotKeyIsRegistered: Bool { popupHotKey != nil }

    /// Make the registered popup hotkey match the config — off, or the recorded
    /// combo — and the input monitor with it. The ONE place the hotkey is
    /// registered or dropped: launch, the settings switch, recording a new
    /// combo and a replaced config all come here.
    ///
    /// Returns false when it is on and nothing is registered: the combo is
    /// taken, or none is recorded yet (which the settings page shows as
    /// "record one" rather than as an error).
    @discardableResult
    func reconcilePopupHotKey() -> Bool {
        let enabled = PopBarPreferences.popupHotKeyEnabled
        let wanted = enabled ? PopBarPreferences.popupHotKey : nil
        if wanted != popupHotKeyTrigger || (wanted != nil && popupHotKey == nil) {
            popupHotKey?.invalidate()
            popupHotKey = nil
            popupHotKeyTrigger = nil
            if let wanted {
                popupHotKey = HotKeyRegistrar.register(wanted) { [weak self] in self?.handlePopupHotKey() }
                if popupHotKey != nil {
                    popupHotKeyTrigger = wanted
                    Self.log.info("popup hotkey registered: \(wanted.display)")
                } else {
                    Self.log.warn("failed to register popup hotkey \(wanted.display) — likely taken")
                }
            } else if enabled {
                Self.log.info("popup hotkey on, but none recorded yet")
            }
        }
        // Paused, the monitor runs only for the hotkey: needed now, or no
        // longer. Open windows stay.
        if wantsMonitor { start() } else { monitor.stop() }
        return !enabled || popupHotKey != nil
    }

    /// Record a new popup hotkey. Returns false — keeping the previous one,
    /// registered and in the config — when the new one is taken.
    @discardableResult
    func setPopupHotKey(_ trigger: HotKeyTrigger) -> Bool {
        let previous = PopBarPreferences.popupHotKey
        PopBarPreferences.popupHotKey = trigger
        guard PopBarPreferences.popupHotKeyEnabled else { return true }
        if reconcilePopupHotKey() {
            Self.log.info("popup hotkey set: \(trigger.display)")
            return true
        }
        Self.log.warn("popup hotkey \(trigger.display) is taken — keeping the previous one")
        PopBarPreferences.popupHotKey = previous
        reconcilePopupHotKey()
        return false
    }

    private func handlePopupHotKey() {
        Self.log.debug("popup hotkey pressed")
        guard AccessibilityAuthorizer.isTrusted else {
            Self.log.warn("popup hotkey pressed without the Accessibility permission — nothing can be read")
            return
        }
        handleTrigger(.hotKey)
    }

    // MARK: - Trigger → resolve → show

    /// What opened the popup. The two share ONE read path; they differ only in
    /// which of the "do not open here" checks apply. See `docs/popup-hotkey.html`.
    private enum TriggerSource {
        /// A selection gesture (drag, double / triple click): the popup opening by
        /// itself. Stopped by the pause, excluded apps and the ignore rules.
        case gesture
        /// The popup hotkey: pressed on purpose, so none of those apply.
        case hotKey
    }

    private func handleTrigger(_ source: TriggerSource = .gesture) {
        // Paused: the popup does not open by itself, and the selection is not even
        // read — reading can press ⌘C for the user, which a paused app must not do.
        // Checked here, before anything else, and not later when showing.
        if source == .gesture, !PopBarPreferences.popupEnabled { return }
        // `frontmostApplication` can momentarily return nil; fall back to the
        // menu-bar-owning app so the Electron AX-enable + self-skip still work.
        let front = NSWorkspace.shared.frontmostApplication
            ?? NSWorkspace.shared.menuBarOwningApplication
        // Never read our own UI. (The one exception, the onboarding guide's sample
        // text, does not come through here — see `showForOnboardingSample`.)
        if front?.bundleIdentifier == Bundle.main.bundleIdentifier {
            // The hotkey with QDuo itself in front — its settings window, or no
            // window at all after that window closed, until another app is
            // clicked. Its own UI is never read, but what was copied can still be
            // opened (the clipboard-input experiment).
            if source == .hotKey, clipboardInput.isEnabled {
                Self.log.debug("trigger (hotkey) — QDuo itself is in front: its own UI is not read, opening on the clipboard")
                resolveTask?.cancel()
                resolveGeneration &+= 1
                clipboardInput.open(anchor: NSEvent.mouseLocation, front: front)
                return
            }
            Self.log.debug("trigger (\(source == .gesture ? "selection" : "hotkey")) ignored — the app in front is QDuo itself")
            return
        }
        // Apps the user excluded in Settings: selecting there never opens the popup.
        // Case-insensitive: the list is hand-editable, and bundle IDs are too.
        if source == .gesture, let id = front?.bundleIdentifier,
           PopBarPreferences.excludedApps.contains(where: { $0.caseInsensitiveCompare(id) == .orderedSame }) {
            Self.log.debug("trigger ignored — \(id) is excluded")
            // A read still running for an earlier selection must not land on top
            // of the excluded app, and neither may a popup left from before.
            resolveTask?.cancel()
            resolveGeneration &+= 1
            windows.dismissTransient()
            return
        }
        // The drag landed on ANOTHER app's window (a screenshot tool's region
        // overlay floating over the frontmost app): nothing is selected in the
        // frontmost app, and pressing ⌘C there would race that tool's own clipboard
        // write (see `GestureTarget`).
        let windowOwner = monitor.gestureStartWindowOwnerPID
        if source == .gesture,
           GestureTarget.landedOnAnotherApp(windowOwner: windowOwner,
                                            frontmost: front?.processIdentifier,
                                            ourselves: ProcessInfo.processInfo.processIdentifier) {
            Self.log.debug("trigger ignored — the drag was on another app's window (pid \(windowOwner ?? 0)), not on the frontmost \(front?.bundleIdentifier ?? "?")")
            resolveTask?.cancel()
            resolveGeneration &+= 1
            windows.dismissTransient()
            return
        }
        // Places the popup should stay away from (a browser's address bar, the
        // user's own rules). Read here; matched off the main thread below, since
        // it asks the other app over accessibility.
        let ignoreRules = source == .gesture ? PopBarPreferences.activeIgnoreRules : []
        let frontID = front?.bundleIdentifier

        // A gesture ends where the mouse was released. A hotkey has no gesture, so
        // the popup opens at the pointer — never at the selection: the ring is
        // reached with the mouse, and opening it away from the pointer means a
        // long move across other apps (which can dismiss it), or the pointer
        // already resting on a sub-ring slot and opening that submenu.
        let loc = source == .gesture ? monitor.lastMouseUpLocation : NSEvent.mouseLocation
        // Same spot + the transient already showing its actions → this is a
        // re-trigger for the SAME selection growing (e.g. double-click then triple-
        // click). We re-read so the action uses the LATEST selection (the whole
        // line), but we update the captured text *in place* — no hide/reposition —
        // so the window stays put and doesn't flicker. Pinned windows are never the
        // target of a re-trigger; the transient is.
        let inPlace = source == .gesture
            && windows.transientIsShowingActions
            && hypot(loc.x - lastAnchor.x, loc.y - lastAnchor.y) < sameSelectionRadius

        // Only resolve the associated link when a web-preview action is actually on
        // the wheel — otherwise the strategies attach no material and `LinkResolver`
        // never runs, so the feature costs nothing when it isn't in use.
        let resolvesLinks = actionStore.actions.contains {
            $0.kind == .webPreview || $0.children.contains { $0.kind == .webPreview }
        }
        // AX's global origin is the top-left of the PRIMARY display — the one at Cocoa
        // origin (0,0). `NSScreen.screens.first` is NOT guaranteed to be that screen,
        // so pick the origin-zero one explicitly; its height is the correct flip
        // reference for a cursor on ANY display (including vertically-offset
        // secondaries), since the flip `primaryHeight - cocoaY` is anchored there.
        // Captured on the main thread so `LinkResolver` can flip off-main.
        let flipHeight = (NSScreen.screens.first { $0.frame.origin == .zero } ?? NSScreen.main)?.frame.maxY ?? 0
        let context = SelectionContext(
            frontmostApp: front,
            mouseLocation: loc,
            clipboardChangeCountAtGestureStart: monitor.gestureStartClipboardChangeCount,
            resolvesLinks: resolvesLinks,
            allowsSimulatedCopy: PopBarPreferences.simulateCopy,
            isTerminalApp: frontID.map { id in
                PopBarPreferences.terminalApps.contains { $0.caseInsensitiveCompare(id) == .orderedSame }
            } ?? false,
            prefersSimulatedCopy: frontID.map { id in
                PopBarPreferences.copyFirstApps.contains { $0.caseInsensitiveCompare(id) == .orderedSame }
            } ?? false)
        Self.log.debug("trigger (\(source == .gesture ? "selection" : "hotkey")) — front=\(front?.bundleIdentifier ?? front?.localizedName ?? "nil") inPlace=\(inPlace) resolvesLinks=\(resolvesLinks)")

        let isHotKey = source == .hotKey
        let origin = HistoryOrigin(trigger: isHotKey ? .hotkey : .selection, app: front)
        // Captured here, on the main thread, for the read below.
        let clipboardInput = isHotKey && self.clipboardInput.isEnabled ? self.clipboardInput : nil
        resolveTask?.cancel()
        resolveGeneration &+= 1
        let generation = resolveGeneration
        resolveTask = Task { [weak self] in
            guard let self else { return }
            // The element the selection is in: what ignore rules match and what
            // the Inspect action reports.
            let focused = AXSelectionProbe.focusedElement()
            if Task.isCancelled { return }
            if let focused, !ignoreRules.isEmpty,
               let rule = SelectionIgnoreRules.match(focused, bundleID: frontID, rules: ignoreRules) {
                if Task.isCancelled { return }
                await MainActor.run {
                    guard generation == self.resolveGeneration else { return }
                    self.resolveGeneration &+= 1
                    Self.log.debug("trigger ignored — \(rule.name)")
                    // Growing the same selection in place leaves its popup be,
                    // as a failed in-place read does.
                    if !inPlace { self.windows.dismissTransient() }
                }
                return
            }
            let result = await self.resolver.resolve(context)
            if Task.isCancelled { return }
            // Resolve the associated link at trigger time (off-main), only when a
            // web-preview action is on the wheel. The URL is consumed lazily — the
            // preview window only opens if the user taps the web-preview action.
            var url: URL?
            if resolvesLinks, let result, !result.text.isEmpty {
                let probe = LinkProbe(text: result.text, mouseLocation: loc, screenFlipHeight: flipHeight,
                                      focusedElement: result.focusedElement, html: result.htmlData, rtf: result.rtfData,
                                      pointerIsOnSelection: !isHotKey)
                url = LinkResolver.resolve(probe).url
            }
            // The selection with its links, when the app copied HTML (a browser).
            let linked = result.flatMap { r in r.htmlData.flatMap { LinkedText.fromHTML($0, plain: r.text) } }
            // Where the text came from, for putting a result back in its place.
            // Read here, off the main thread, like the link: it is one or two AX
            // calls against the app that owns the selection.
            let source = SelectionSource.capture(element: result?.sourceElement, pid: context.pid, via: result?.via)
            // The hotkey right after a copy, the copied text still selected: the
            // clipboard card goes with the popup (ClipboardInputController).
            let card = result.flatMap { r in r.text.isEmpty ? nil : clipboardInput?.cardIfJustCopied(r.text) }
            if Task.isCancelled { return }
            await MainActor.run {
                // A pause (or shutdown) bumps the generation, so a read that was
                // still running when it happened is dropped here.
                guard generation == self.resolveGeneration else { return }
                guard let result, !result.text.isEmpty else {
                    // The hotkey with nothing selected: what was copied last.
                    if isHotKey, self.clipboardInput.isEnabled {
                        self.clipboardInput.open(anchor: loc, front: front)
                        return
                    }
                    if !inPlace { self.windows.dismissTransient() }   // don't tear down on an in-place refresh miss
                    return
                }
                if inPlace {
                    // Only refresh the captured text; the window doesn't move, so
                    // its placed anchor stays put. `lastAnchor` still tracks the raw
                    // selection location for the NEXT re-trigger's proximity check.
                    self.lastAnchor = loc
                    self.windows.refreshTransientSelection(text: result.text, url: url, source: source, element: focused,
                                                           origin: origin, linked: linked)
                } else {
                    self.lastAnchor = loc
                    self.windows.showTransient(text: result.text, url: url, source: source, element: focused, anchor: loc,
                                               actions: self.actionStore.actions, origin: origin, linked: linked,
                                               card: card)
                }
            }
        }
    }

    private func handleDismiss(_ event: InputEvent) {
        switch event {
        case .mouseDown:
            dragsSincePress = 0
            // A selection still being read belongs to the gesture before this
            // press: drop it, or its popup would open while the button is down.
            resolveGeneration &+= 1
        case .otherMouseDown:
            // A right-click (issue #36): the selection still being read would
            // open its popup over the menu this click is opening. Drop it.
            resolveGeneration &+= 1
        case .mouseDragged:
            // Only the drag's start closes anything, and only once per press.
            dragsSincePress += 1
            guard dragsSincePress == Self.dragThreshold else { return }
        default:
            break
        }
        // Only the transient (unpinned) window auto-dismisses; pinned windows
        // persist until their own close button.
        guard windows.hasDismissableWindow else { return }
        // A multi-click continuation (e.g. double-click then an accidental triple)
        // shouldn't dismiss — that would hide then immediately reshow (flicker).
        // Dragging with that press is different: the selection is being grown
        // under the popup, so the drag (above) does close it (issue #13).
        if case let .mouseDown(nsEvent) = event, nsEvent.clickCount >= 2 { return }
        windows.dismissOnOutsideClick()
    }

    // MARK: - Run an action from a URL (issue #15)

    /// Another app opened `<scheme>://run/<name>?text=…`. Runs that one action on
    /// that text, in a popup at the pointer — if, and only if, the user turned
    /// the URL on for an action of that name. Works while paused and whatever
    /// app is in front, like the popup hotkey: it was asked for.
    ///
    /// There is no selection behind the text, so an action whose result would
    /// replace or follow the selection has nowhere to write it; the session
    /// handles that as it does for any text it cannot write back.
    ///
    /// Main thread only (AppKit delivers opened URLs there).
    func handleURL(_ url: URL) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard url.scheme?.lowercased() == Brand.urlScheme.lowercased() else { return }
        let pointer = NSEvent.mouseLocation
        guard let request = ActionURL.parse(url, scheme: Brand.urlScheme) else {
            Self.log.info("URL ignored — not <scheme>://run/<name>")
            RegionToast.show(String(format: L("popbar.url.error.malformed"), Brand.urlScheme), atGlobalCocoa: pointer)
            return
        }
        guard let action = ActionURL.action(named: request.name, in: actionStore.actions) else {
            // Privacy: the name is the caller's, the text never logged.
            Self.log.info("URL ignored — no action is callable as '\(request.name)'")
            RegionToast.show(String(format: L("popbar.url.error.unknown"), request.name), atGlobalCocoa: pointer)
            return
        }
        let text = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            RegionToast.show(L("popbar.url.error.noText"), atGlobalCocoa: pointer)
            return
        }
        guard text.count <= ActionURL.maxTextLength else {
            Self.log.info("URL ignored — \(text.count) char(s) is over the limit")
            RegionToast.show(L("popbar.url.error.tooLong"), atGlobalCocoa: pointer)
            return
        }
        Self.log.info("URL runs '\(request.name)' (\(action.kind.rawValue)) on \(text.count) char(s)")
        // A selection still being read must not land on top of this.
        resolveTask?.cancel()
        resolveGeneration &+= 1
        lastAnchor = pointer
        windows.showTransientAndRun(action, text: text, anchor: pointer, actions: actionStore.actions,
                                    origin: HistoryOrigin(trigger: .url, app: nil))
    }

    // MARK: - Onboarding sample

    /// Show the popup for text selected in the onboarding guide's "Try it" sample.
    ///
    /// This is the single exception to "never read our own UI", and it is narrow
    /// by construction: the global monitor never sees clicks in our own windows,
    /// so nothing here is triggered by a gesture. Only the sample text view calls
    /// this, handing over the text it knows is selected — no selection strategy
    /// runs and no other window of ours can reach it.
    func showForOnboardingSample(text: String, anchor: CGPoint) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        resolveTask?.cancel()
        resolveGeneration &+= 1
        lastAnchor = anchor
        windows.showTransient(text: trimmed, url: nil, anchor: anchor, actions: actionStore.actions)
        Self.log.debug("onboarding sample popup — \(trimmed.count) chars")
    }

    // MARK: - Preview (verification affordance)

    /// Show the popup at screen center with sample text — used by the
    /// `--popbar-preview` launch flag. Lets the UI be seen (and filmed) without
    /// performing a real system-wide selection. The General page has its own
    /// preview drawn in the page (`PopBarStylePreview`) and never calls this.
    func showPreview() {
        let anchor = previewAnchor()
        lastAnchor = anchor
        windows.showTransient(text: L("popbar.preview.sample"), url: nil, anchor: anchor, actions: actionStore.actions)
        // The anchor is worth logging: the preview is meant to land dead centre of
        // one screen, and "which screen" is the only thing that can be surprising.
        Self.log.info("showing preview capsule at \(anchor)")
    }

    /// Anchor the preview popup dead centre of the screen the settings window is
    /// on — the same spot every time, on the display being looked at.
    ///
    /// It used to sit BESIDE the window (right if there was room, else left) so it
    /// never covered the sliders being dragged. Centring gives that up on purpose:
    /// a preview that lands in the same place every time is one that can be
    /// filmed, and the window can always be moved aside while tuning.
    ///
    /// `NSWindow.screen` is the display holding most of the window, and is nil for
    /// a window that is minimised or off screen — hence the fall back to the main
    /// display, which also covers the preview being fired with no window at all.
    private func previewAnchor() -> CGPoint {
        // `NSScreen.main` is the screen with the key window, and this app can
        // easily have no window at all — it is a menu-bar app, and the preview can
        // be fired from a launch flag before anything is on screen. Falling
        // through to `.zero` put the popup in the bottom-left corner of the
        // primary display instead of the middle of anything.
        let window = NSApp.mainWindow ?? NSApp.keyWindow
        let screen = window?.screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let f = screen?.frame else { return .zero }
        return CGPoint(x: f.midX, y: f.midY)
    }

    /// Push a live auto-expand preference change (from settings) onto every open
    /// window so an already-open result honors it without waiting for the next popup.
    func setAutoExpandHeight(_ on: Bool) {
        windows.setAutoExpandHeight(on)
    }

    /// Push a live result-font-size change (from settings) onto every open window so
    /// an already-open result re-renders at the new size (issue #14).
    func setResultFontSize(_ size: Double) {
        windows.setResultFontSize(size)
    }

    /// Push a live wheel-geometry change (from the settings sliders) onto any popup
    /// that is showing its ring, so it follows the slider in place. Popups shown
    /// later read the geometry at show time anyway.
    func updateShowingWheel() {
        windows.setWheelLayout(PopBarPreferences.ring(PopBarPreferences.style).layout)
    }

    /// The same for the capsule's icon / caption sizes: a showing bar re-fits to
    /// its new button size in place.
    func updateShowingCapsule() {
        windows.setCapsuleSizes(icon: PopBarPreferences.capsuleIconSize,
                                label: PopBarPreferences.capsuleLabelSize)
    }

    /// Dismiss the sample popup — used when the onboarding guide moves on or
    /// closes, so its sample isn't left orphaned over the rest of the app.
    func dismissPreview() {
        windows.dismissTransient()
    }
}
