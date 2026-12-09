import SwiftUI
import AppKit

/// UI model for the PopBar settings page. Plain main-thread `ObservableObject`
/// (same shape as the other tools' stores). Bridges the settings UI to the
/// long-lived `PopBarController`.
final class PopBarStore: ObservableObject {

    // Every value below that mirrors a setting is filled in by `loadValues()`,
    // and only there — at launch and again when the config is replaced. The
    // initial values here are never shown; a value `loadValues()` forgot would
    // be wrong from the first launch on, where it gets noticed.
    @Published var autoExpandHeight = false
    @Published var resultFontSize: Double = 0
    @Published var readingHighlight: ReadingHighlightStyle = .pill
    @Published var style: PopBarStyle = .capsule
    @Published var wheelOuterRadius: Double = 0
    @Published var wheelInnerRadius: Double = 0
    @Published var wheelShowIcons = false
    @Published var wheelShowLabels = false
    @Published var wheelAutoHideOnExit = false
    @Published var wheelDonutDividers = false
    @Published var wheelLiquidDividers = false
    @Published var wheelAppear: WheelAppear = .sweep
    @Published var wheelAppearSpeed: Double = 1
    @Published var wheelSubSeam: Double = 0
    @Published var wheelSubThickness: Double = 0
    @Published var wheelSubItemWidth: Double = 0
    @Published var capsuleIconSize: Double = 0
    @Published var capsuleLabelSize: Double = 0
    @Published var capsuleBorder = false
    @Published private(set) var isTrusted = false
    /// False while paused. See `PopBarPreferences.popupEnabled`.
    @Published private(set) var popupEnabled = true
    @Published private(set) var simulateCopy = false
    @Published private(set) var ignoreAddressBars = false
    @Published private(set) var excludedApps: [String] = []
    @Published private(set) var terminalApps: [String] = []
    @Published private(set) var copyFirstApps: [String] = []

    // Popup hotkey (issue #4)
    @Published private(set) var popupHotKeyEnabled = false
    /// Nil until one is recorded — there is no default shortcut.
    @Published private(set) var popupHotKey: HotKeyTrigger?
    /// Whether the popup hotkey is actually registered right now (false while
    /// off, while none is recorded, or when the combo is taken).
    @Published private(set) var popupHotKeyRegistered = false

    // Screenshot OCR
    @Published var screenOCREnabled = false
    @Published var screenOCRAutoCopy = false
    @Published var screenOCRHotKey: HotKeyTrigger = .combo(.defaultScreenOCR)
    @Published private(set) var isScreenRecordingAuthorized = false
    /// Whether the OCR hotkey is actually registered right now — can be false even when
    /// `screenOCREnabled` is true (e.g. the stored combo was taken at launch).
    @Published private(set) var screenOCRRegistered = false

    private let controller: PopBarController

    init(controller: PopBarController) {
        self.controller = controller
        loadValues()
        // Nothing to start or stop yet: `AppState.activate` starts the monitor
        // and registers the hotkeys right after this, from the same settings.
        popupEnabled = PopBarPreferences.popupEnabled
        isTrusted = AccessibilityAuthorizer.isTrusted
        isScreenRecordingAuthorized = ScreenRecordingAuthorizer.isAuthorized
        popupHotKeyRegistered = controller.popupHotKeyIsRegistered
        screenOCRRegistered = controller.screenOCRIsRegistered
        // Deferred a turn: pausing closes every popup window, and the request
        // arrives from inside one of them while it is still handling the tap.
        // Already paused is possible — the OCR popup and the sample popup
        // still open while paused — and then the tap must still close them.
        controller.onPauseRequested = { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                if self.popupEnabled { self.setPopupEnabled(false) } else { self.controller.stop() }
            }
        }
    }

    // MARK: - In line with the config

    /// Read every setting this model mirrors out of the config. The ONE list of
    /// them: the initializer and `syncFromConfig()` both call it. `popupEnabled`
    /// is not here — changing it starts or stops the monitor (`syncPause`).
    private func loadValues() {
        func set<T: Equatable>(_ keyPath: ReferenceWritableKeyPath<PopBarStore, T>, _ value: T) {
            // Only what differs, so a reload that changed nothing here does not
            // make the settings window redraw.
            if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
        }
        set(\.autoExpandHeight, PopBarPreferences.autoExpandHeight)
        set(\.resultFontSize, PopBarPreferences.resultFontSize)
        set(\.readingHighlight, PopBarPreferences.readingHighlight)
        set(\.style, PopBarPreferences.style)
        // Each ring style has its own knobs: these are the SELECTED style's.
        let ring = PopBarPreferences.ring(PopBarPreferences.style)
        set(\.wheelOuterRadius, ring.outerRadius)
        set(\.wheelInnerRadius, ring.innerRadius)
        set(\.wheelShowIcons, ring.showIcons)
        set(\.wheelShowLabels, ring.showLabels)
        set(\.wheelAutoHideOnExit, ring.autoHideOnExit)
        set(\.wheelSubSeam, ring.subSeam)
        set(\.wheelSubThickness, ring.subThickness)
        set(\.wheelSubItemWidth, ring.subItemWidth)
        set(\.wheelDonutDividers, PopBarPreferences.wheelDonutDividers)
        set(\.wheelLiquidDividers, PopBarPreferences.wheelLiquidDividers)
        set(\.wheelAppear, PopBarPreferences.wheelAppear)
        set(\.wheelAppearSpeed, PopBarPreferences.wheelAppearSpeed)
        set(\.capsuleIconSize, PopBarPreferences.capsuleIconSize)
        set(\.capsuleLabelSize, PopBarPreferences.capsuleLabelSize)
        set(\.capsuleBorder, PopBarPreferences.capsuleBorder)
        set(\.simulateCopy, PopBarPreferences.simulateCopy)
        set(\.ignoreAddressBars, PopBarPreferences.ignoreAddressBars)
        set(\.excludedApps, PopBarPreferences.excludedApps)
        set(\.terminalApps, PopBarPreferences.terminalApps)
        set(\.copyFirstApps, PopBarPreferences.copyFirstApps)
        set(\.popupHotKeyEnabled, PopBarPreferences.popupHotKeyEnabled)
        set(\.popupHotKey, PopBarPreferences.popupHotKey)
        set(\.screenOCREnabled, PopBarPreferences.screenOCREnabled)
        set(\.screenOCRAutoCopy, PopBarPreferences.screenOCRAutoCopy)
        set(\.screenOCRHotKey, PopBarPreferences.screenOCRHotKey)
    }

    /// Bring this model, the popups on screen and what is registered with the
    /// system in line with the config, after the whole config was replaced
    /// (`cli apply`, `cli reload`). Nothing restarts.
    ///
    /// The steps that register or start something are the same ones the
    /// settings window and the launch use: `syncPause`, and the controller's
    /// `reconcilePopupHotKey` / `reconcileScreenOCR`.
    func syncFromConfig() {
        loadValues()
        // A popup that is already open follows; none is opened.
        controller.setAutoExpandHeight(autoExpandHeight)
        controller.setResultFontSize(resultFontSize)
        controller.updateShowingWheel()
        controller.updateShowingCapsule()
        syncPause()
        controller.reconcilePopupHotKey()
        popupHotKeyRegistered = controller.popupHotKeyIsRegistered
        controller.reconcileScreenOCR()
        screenOCRRegistered = controller.screenOCRIsRegistered
    }

    /// Pause or resume to match the config. Pausing closes anything showing and
    /// stops the popup opening on a selection (the popup hotkey, if on, still
    /// works); resuming starts again if permitted.
    private func syncPause() {
        let on = PopBarPreferences.popupEnabled
        guard on != popupEnabled else { return }
        popupEnabled = on
        if on { controller.start() } else { controller.stop() }
    }

    /// Toggle whether the result panel auto-grows its height to fit content.
    /// Persisted in PopBar's own prefs; the controller pushes it to a live panel
    /// so an already-open result honors the change immediately.
    func setAutoExpandHeight(_ on: Bool) {
        autoExpandHeight = on
        PopBarPreferences.autoExpandHeight = on
        controller.setAutoExpandHeight(on)
    }

    /// Set the result Markdown's base font size (issue #14). Persisted in PopBar's
    /// own prefs; the controller pushes it to every live panel so an already-open
    /// result re-renders at the new size immediately. Mirrors `setAutoExpandHeight`.
    func setReadingHighlight(_ style: ReadingHighlightStyle) {
        readingHighlight = style
        PopBarPreferences.readingHighlight = style
    }

    func setResultFontSize(_ size: Double) {
        resultFontSize = size
        PopBarPreferences.resultFontSize = size
        controller.setResultFontSize(size)
    }

    /// Re-check the Accessibility grant (the user may toggle it in System
    /// Settings while we run); start monitoring if it just became available.
    func refreshTrust() {
        let trusted = AccessibilityAuthorizer.isTrusted
        let wasTrusted = isTrusted
        if trusted != isTrusted { isTrusted = trusted }
        // Granted while we were running: start straight away, so the app works
        // the moment the switch is flipped in System Settings rather than after a
        // relaunch. `start()` itself declines while paused.
        if trusted && !controller.isRunning {
            controller.start()
        }
        // Without authorization, key events sent to other apps are not delivered.
        // After authorization an already installed monitor is not guaranteed to
        // start receiving events, so re-install. Only when trust goes from
        // false to true: doing it on every poll would drop a press that landed
        // between the remove and the add.
        if trusted && !wasTrusted {
            ModifierDoubleTapMonitor.shared.reinstallGlobalMonitor()
        }
        // The Screen Recording grant can also change in System Settings while we run;
        // reflect it so the OCR permission row auto-hides once it's granted.
        let screenRec = ScreenRecordingAuthorizer.isAuthorized
        if screenRec != isScreenRecordingAuthorized { isScreenRecordingAuthorized = screenRec }
        let reg = controller.screenOCRIsRegistered
        if reg != screenOCRRegistered { screenOCRRegistered = reg }
        let popupReg = controller.popupHotKeyIsRegistered
        if popupReg != popupHotKeyRegistered { popupHotKeyRegistered = popupReg }
    }

    /// Switch the popup's presentation style. Persisted in PopBar's own prefs; the
    /// General page's preview follows it, and the next popup reads it at show time.
    func setStyle(_ s: PopBarStyle) {
        if s != style { Analytics.trackPreferenceChanged(key: "popup_style", value: s.rawValue) }
        style = s
        PopBarPreferences.style = s
        reloadStyleSettings()   // each ring style has its own knobs
    }

    /// The settings controls below show the SELECTED style's own values.
    private var ring: PopBarPreferences.RingPrefs { PopBarPreferences.ring(style) }

    /// Re-read every per-style value for the selected style (after a switch or a reset).
    private func reloadStyleSettings() {
        let r = ring
        wheelOuterRadius = r.outerRadius
        wheelInnerRadius = r.innerRadius
        wheelShowIcons = r.showIcons
        wheelShowLabels = r.showLabels
        wheelAutoHideOnExit = r.autoHideOnExit
        wheelSubSeam = r.subSeam
        wheelSubThickness = r.subThickness
        wheelSubItemWidth = r.subItemWidth
        wheelDonutDividers = PopBarPreferences.wheelDonutDividers
        wheelLiquidDividers = PopBarPreferences.wheelLiquidDividers
        wheelAppear = PopBarPreferences.wheelAppear
        wheelAppearSpeed = PopBarPreferences.wheelAppearSpeed
        capsuleIconSize = PopBarPreferences.capsuleIconSize
        capsuleLabelSize = PopBarPreferences.capsuleLabelSize
        capsuleBorder = PopBarPreferences.capsuleBorder
    }

    /// Put the selected style's own settings back to their defaults.
    func resetStyleSettings() {
        PopBarPreferences.resetStyleSettings(style)
        reloadStyleSettings()
        controller.updateShowingWheel()
        controller.updateShowingCapsule()
    }

    /// Capsule icon / caption sizes. Shown live in the preview and any showing bar.
    func setCapsuleIconSize(_ v: Double) {
        capsuleIconSize = v
        PopBarPreferences.capsuleIconSize = v
        controller.updateShowingCapsule()
    }
    func setCapsuleBorder(_ on: Bool) {
        capsuleBorder = on
        PopBarPreferences.capsuleBorder = on
    }
    func setCapsuleLabelSize(_ v: Double) {
        capsuleLabelSize = v
        PopBarPreferences.capsuleLabelSize = v
        controller.updateShowingCapsule()
    }

    /// Ring geometry / content settings of the selected ring style. Persisted;
    /// the next popup / Preview reads them at show time. Inner is kept at least
    /// `wheelMinThickness` below outer so the ring stays valid.
    func setWheelOuterRadius(_ r: Double) {
        wheelOuterRadius = r
        ring.outerRadius = r
        if wheelInnerRadius > r - PopBarPreferences.wheelMinThickness {
            setWheelInnerRadius(r - PopBarPreferences.wheelMinThickness)
        }
        controller.updateShowingWheel()
    }
    func setWheelInnerRadius(_ r: Double) {
        let capped = min(r, wheelOuterRadius - PopBarPreferences.wheelMinThickness)
        wheelInnerRadius = capped
        ring.innerRadius = capped
        controller.updateShowingWheel()
    }
    func setWheelShowIcons(_ on: Bool) {
        // Don't let the user hide BOTH icon and label (a slice would be blank).
        if !on && !wheelShowLabels { setWheelShowLabels(true) }
        wheelShowIcons = on
        ring.showIcons = on
        controller.updateShowingWheel()
    }
    func setWheelShowLabels(_ on: Bool) {
        if !on && !wheelShowIcons { setWheelShowIcons(true) }
        wheelShowLabels = on
        ring.showLabels = on
        controller.updateShowingWheel()
    }
    /// Submenu ring (second level) geometry. Same live treatment as the main
    /// ring's radii: the preview re-draws while the slider moves, so the two rings
    /// can be sized against each other by eye.
    func setWheelSubSeam(_ v: Double) {
        wheelSubSeam = v
        ring.subSeam = v
        controller.updateShowingWheel()
    }
    func setWheelSubThickness(_ v: Double) {
        wheelSubThickness = v
        ring.subThickness = v
        controller.updateShowingWheel()
    }
    func setWheelSubItemWidth(_ v: Double) {
        wheelSubItemWidth = v
        ring.subItemWidth = v
        controller.updateShowingWheel()
    }
    /// Auto-hide the ring when the pointer leaves it (wheel + liquid-glass only).
    /// Persisted; the next popup / preview reads it at show time.
    func setWheelAutoHideOnExit(_ on: Bool) {
        wheelAutoHideOnExit = on
        ring.autoHideOnExit = on
    }
    /// Whether the liquid style shows dividers between slices. Shown live.
    func setWheelLiquidDividers(_ on: Bool) {
        wheelLiquidDividers = on
        PopBarPreferences.wheelLiquidDividers = on
    }
    /// How the Liquid ring comes in. The next popup plays it.
    func setWheelAppear(_ v: WheelAppear) {
        wheelAppear = v
        PopBarPreferences.wheelAppear = v
    }
    /// How fast the Liquid ring's entrance plays. The next popup uses it.
    func setWheelAppearSpeed(_ v: Double) {
        wheelAppearSpeed = v
        PopBarPreferences.wheelAppearSpeed = v
    }
    /// Whether the 3D style shows the grooves between slices. Shown live.
    func setWheelDonutDividers(_ on: Bool) {
        wheelDonutDividers = on
        PopBarPreferences.wheelDonutDividers = on
    }

    // MARK: - Paused

    /// Pause or resume the popup. Takes effect at once: pausing closes anything
    /// showing and stops the popup opening on a selection (the popup hotkey, if
    /// on, still works); resuming starts again if permitted.
    func setPopupEnabled(_ on: Bool) {
        PopBarPreferences.popupEnabled = on
        syncPause()
    }

    // MARK: - Popup hotkey (issue #4)

    /// Turn the popup hotkey on or off. Returns false when turning it on could not
    /// register a recorded combo because another app holds it.
    @discardableResult
    func setPopupHotKeyEnabled(_ on: Bool) -> Bool {
        let wasUsable = popupHotKeyRegistered
        popupHotKeyEnabled = on
        PopBarPreferences.popupHotKeyEnabled = on
        let ok = controller.reconcilePopupHotKey()
        popupHotKeyRegistered = controller.popupHotKeyIsRegistered
        pauseIfHotKeyJustBecameUsable(wasUsable: wasUsable)
        // No combo recorded yet is not a failure — the page asks for one.
        return ok || popupHotKey == nil
    }

    /// Record a new popup hotkey. Refused when it is the screenshot-OCR one (one
    /// shortcut cannot do two things) or when another app holds it.
    @discardableResult
    func setPopupHotKey(_ trigger: HotKeyTrigger) -> Bool {
        guard trigger != screenOCRHotKey else { return false }
        let wasUsable = popupHotKeyRegistered
        let ok = controller.setPopupHotKey(trigger)
        if ok { popupHotKey = trigger }
        popupHotKeyRegistered = controller.popupHotKeyIsRegistered
        pauseIfHotKeyJustBecameUsable(wasUsable: wasUsable)
        return ok
    }

    /// Someone who turns the popup hotkey on almost always wants the popup to
    /// open ONLY when they press it — so the moment it starts working (switched
    /// on with a combo, or the first combo recorded) the popup is paused for
    /// them. Only on that transition: resuming afterwards, for "both", sticks,
    /// and re-recording a combo does not pause again. Not before it works
    /// either — pausing with no working hotkey would leave nothing that opens it.
    private func pauseIfHotKeyJustBecameUsable(wasUsable: Bool) {
        guard !wasUsable, popupHotKeyRegistered, popupEnabled else { return }
        setPopupEnabled(false)
    }

    // MARK: - Where the popup reads

    /// Read at trigger time, so the next selection honors it.
    func setSimulateCopy(_ on: Bool) {
        simulateCopy = on
        PopBarPreferences.simulateCopy = on
    }

    func setIgnoreAddressBars(_ on: Bool) {
        ignoreAddressBars = on
        PopBarPreferences.ignoreAddressBars = on
    }

    func excludeApp(_ bundleID: String) {
        guard !excludedApps.contains(bundleID) else { return }
        excludedApps.append(bundleID)
        PopBarPreferences.excludedApps = excludedApps
    }

    func includeApp(_ bundleID: String) {
        excludedApps.removeAll { $0 == bundleID }
        PopBarPreferences.excludedApps = excludedApps
    }

    /// Read at trigger time, so the next selection honors it.
    func addTerminalApp(_ bundleID: String) {
        guard !terminalApps.contains(bundleID) else { return }
        terminalApps.append(bundleID)
        PopBarPreferences.terminalApps = terminalApps
    }

    func removeTerminalApp(_ bundleID: String) {
        terminalApps.removeAll { $0 == bundleID }
        PopBarPreferences.terminalApps = terminalApps
    }

    /// Read at trigger time, so the next selection honors it.
    func addCopyFirstApp(_ bundleID: String) {
        guard !copyFirstApps.contains(bundleID) else { return }
        copyFirstApps.append(bundleID)
        PopBarPreferences.copyFirstApps = copyFirstApps
    }

    func removeCopyFirstApp(_ bundleID: String) {
        copyFirstApps.removeAll { $0 == bundleID }
        PopBarPreferences.copyFirstApps = copyFirstApps
    }

    func requestPermission() { AccessibilityAuthorizer.prompt() }
    func openAccessibilitySettings() { AccessibilityAuthorizer.openSettings() }

    // MARK: - Screenshot OCR

    /// Enable/disable screenshot OCR. Persists the choice and registers/unregisters the
    /// global hotkey. Returns false if enabling failed because the combo is already
    /// taken system-wide (the settings UI surfaces that).
    @discardableResult
    func setScreenOCREnabled(_ on: Bool) -> Bool {
        screenOCREnabled = on
        PopBarPreferences.screenOCREnabled = on
        let ok = controller.reconcileScreenOCR()
        screenOCRRegistered = controller.screenOCRIsRegistered
        return ok
    }

    func setScreenOCRAutoCopy(_ on: Bool) {
        screenOCRAutoCopy = on
        PopBarPreferences.screenOCRAutoCopy = on
    }

    /// Record a new OCR hotkey. Returns false if it couldn't be registered (taken); on
    /// success the published hotkey is updated so the recorder field reflects it.
    @discardableResult
    func setScreenOCRHotKey(_ trigger: HotKeyTrigger) -> Bool {
        guard trigger != popupHotKey else { return false }   // the popup hotkey has it
        let ok = controller.setScreenOCRHotKey(trigger)
        if ok { screenOCRHotKey = trigger }
        screenOCRRegistered = controller.screenOCRIsRegistered
        return ok
    }

    func requestScreenRecording() { _ = ScreenRecordingAuthorizer.request() }
    func openScreenRecordingSettings() { ScreenRecordingAuthorizer.openSettings() }
}
