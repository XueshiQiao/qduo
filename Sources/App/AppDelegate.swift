import Cocoa

final class AppDelegate: NSObject, NSApplicationDelegate {

    private static let log = FileLog("AppDelegate")

    private let updateController = UpdateController()
    private var appState: AppState?
    private var menuBarController: MenuBarController?
    /// Answers the command line (`cli info`, `cli apply`). See `AgentIPC`.
    private var agentIPC: AgentIPCServer?
    /// URLs that arrived before the app finished launching (it was started BY a
    /// URL), run once it has.
    private var pendingURLs: [URL] = []

    /// Set the first time the app is launched, so the onboarding guide opens once —
    /// on a fresh install there is nothing in the menu bar yet that tells you the
    /// app needs the Accessibility permission before it can do anything.
    private static let hasLaunchedKey = "hasLaunchedBefore"

    /// ⌘V, ⌘C, ⌘X, ⌘A and ⌘Z in text fields are menu key equivalents: AppKit
    /// routes them through the main menu's Edit items. A menu-bar-only app has no
    /// main menu, so without this every text field in Settings — API keys,
    /// prompts, model names — silently ignores paste. The menu is never shown
    /// (an accessory app has no menu bar); it only carries the shortcuts.
    private func installEditMenu() {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        editItem.submenu = edit
        let main = NSMenu()
        main.addItem(NSMenuItem())   // the application menu's slot
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Menu-bar only: no Dock icon, not in Cmd-Tab. `Info.plist` already sets
        // LSUIElement; this makes it explicit and covers a direct-binary launch.
        NSApp.setActivationPolicy(.accessory)
        installEditMenu()

        // Load the config file FIRST: every setting below is read out of it,
        // including the language override, which has to be installed before any
        // localized string is read.
        _ = ConfigStore.shared
        PopBarPreferences.migrateRingSections()   // 3D Glass gets its own copy of the ring knobs
        Preferences.applyLanguageOverride()

        // Inert until a real Aptabase key is configured.
        Analytics.start(launchProps: ["style": PopBarPreferences.style.rawValue])

        Self.log.info("launch — \(Brand.name) v\(Brand.version) (\(Brand.build)), id \(Brand.bundleID)")

        // Read BEFORE `AppState` exists, and only from a config file that was on
        // disk before this launch: a missing file is seeded with the default
        // actions as soon as it is loaded, and after that every install would
        // look like an existing one.
        let defaults = UserDefaults.standard
        let neverLaunched = !defaults.bool(forKey: Self.hasLaunchedKey)
        // Only a config file that was ALREADY there counts: when there was none,
        // loading it above just seeded one with the default actions.
        let configHasActions = ConfigStore.shared.fileExistedAtLaunch
            && ConfigStore.shared.value("actions") != nil
        if neverLaunched { defaults.set(true, forKey: Self.hasLaunchedKey) }

        // The onboarding guide opens on a genuinely new install only — never
        // launched here, and no actions in a config file brought from elsewhere —
        // or when it relaunched the app itself. See `OnboardingRules.openAtLaunch`.
        let progressStore = OnboardingProgressStore()
        var progress = progressStore.load()
        let onboarding = OnboardingRules.openAtLaunch(
            isFirstRun: neverLaunched && !configHasActions,
            relaunchRequested: CommandLine.arguments.contains(OnboardingProgressStore.relaunchArgument),
            progress: progress)
        if onboarding == nil, progress.windowOpen {
            progress.windowOpen = false
            progressStore.save(progress)
        }

        let state = AppState(updateController: updateController)
        appState = state
        #if DEBUG
        // scripts/plugin-selftest.sh: no popup, no windows, quits when done.
        if let i = CommandLine.arguments.firstIndex(of: "--plugin-selftest"), i + 2 < CommandLine.arguments.count {
            PluginSelfTest.run(state: state, examples: CommandLine.arguments[i + 1], report: CommandLine.arguments[i + 2])
            return
        }
        // scripts/prompt-selftest.py: a plugin's input box, in invisible popups.
        if CommandLine.arguments.contains("--prompt-selftest") {
            PromptSelfTest.run(state: state)
            return
        }
        // scripts/suggest-selftest.py: the same, for conditions written by AI.
        if let i = CommandLine.arguments.firstIndex(of: "--suggest-selftest"), i + 1 < CommandLine.arguments.count {
            SuggestSelfTest.run(state: state, report: CommandLine.arguments[i + 1])
            return
        }
        #endif
        SuggestEngine.shared.start(llm: state.llm)
        // Start the popup BEFORE any window exists: its whole job is to work while
        // you are in some other app. On a first launch the system's Accessibility
        // dialog waits: the guide explains the permission, then asks for it.
        state.activate(promptForAccessibility: onboarding != .firstLaunch)

        menuBarController = MenuBarController(appState: state, updateController: updateController)

        let ipc = AgentIPCServer(appState: state)
        ipc.start()
        agentIPC = ipc

        // Plugins (docs/plugin-system.html): everything starts in the background —
        // cleaning up processes a crash left behind, the condition host, the
        // installed plugins. Nothing here waits on the main thread.
        PluginRuntime.shared.start(llm: state.llm, actions: state.actions)
        ActionIconView.badgeFor = { PluginRuntime.shared.model.badge(for: $0) }
        PluginNotifications.openHistory = { [weak self, weak state] in
            state?.selection = .history
            self?.menuBarController?.showMainWindow()
        }

        // `--settings` forces the window open; scripts/run.sh passes it so a rebuild
        // during development comes back with the window where you left it.
        // A first launch that is not new to the app (a config file brought from
        // another Mac) gets what every first launch got before the guide existed.
        let showSettings = CommandLine.arguments.contains("--settings")
            || (neverLaunched && onboarding == nil)
        if showSettings {
            DispatchQueue.main.async { [weak self] in self?.menuBarController?.showMainWindow() }
        }
        if let onboarding {
            DispatchQueue.main.async { [weak self] in self?.menuBarController?.showOnboarding(reason: onboarding) }
        }
        let waiting = pendingURLs
        pendingURLs = []
        waiting.forEach { state.controller.handleURL($0) }
    }

    /// Another app opened one of our URLs (`ActionURL`).
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let appState else {
            pendingURLs.append(contentsOf: urls)
            return
        }
        urls.forEach { appState.controller.handleURL($0) }
    }

    /// Set before AppKit starts tearing windows down on quit, so a window's close
    /// handler can tell "the user closed me" from "the app is quitting" — macOS's
    /// own "Quit & Reopen" after a Screen Recording grant must not count as the
    /// user closing the onboarding guide.
    static private(set) var isTerminating = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Self.isTerminating = true
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        appState?.shutdown()
        // Plugin processes read stdin to its end and exit when QDuo goes; this
        // also asks them nicely first.
        PluginRuntime.shared.stopAll()
        // Saves are debounced, so a change made in the last fraction of a second
        // would otherwise be lost on quit.
        ConfigStore.shared.flush()
        Analytics.flush()
    }

    /// There is no Dock icon to click, but a second launch of the app (e.g. opening
    /// it from Finder while it is already running) arrives here — treat it as
    /// "show me the settings" rather than doing nothing visible.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { menuBarController?.showMainWindow() }
        return true
    }
}
