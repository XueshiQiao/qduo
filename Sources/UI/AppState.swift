import SwiftUI
import MoreAppsKit
import Combine

/// The root model. Owns the popup's controller and stores, the shared LLM service
/// and the updater, and the sidebar selection.
///
/// Created once at launch in `AppDelegate` — NOT when the settings window opens —
/// because the popup has to work with the window closed. That is the app's whole
/// job; the window is only where you configure it.
///
/// Main-thread only (SwiftUI bindings + `.main` notification observers).
final class AppState: ObservableObject {

    let updateController: UpdateController

    /// The shared LLM service. One instance, backing both the AI Models page and
    /// every action that calls a model.
    let llm: LLMService

    /// The user's configurable actions.
    let actions: ActionStore

    /// App-lifetime popup controller: input monitoring, selection resolution, the
    /// panel itself. Started in `activate()`.
    let controller: PopBarController

    /// The settings-facing view model over `controller` + preferences.
    let store: PopBarStore

    /// Model of the "More Apps" page (the author's other apps, with in-place
    /// install). Lives here so the page and the About entry row share one state.
    let moreApps: MoreAppsStore

    /// AI Setup was opened to create a plugin: that part is in sight and framed
    /// until the user leaves the page.
    @Published private(set) var showsPluginHelp = false

    func openPluginHelp() {
        selection = .aiSetup
        showsPluginHelp = true
    }

    @Published var selection: SettingsPage {
        didSet {
            guard oldValue != selection else { return }
            if selection != .aiSetup { showsPluginHelp = false }
            Analytics.trackPageOpened(selection.rawValue)
        }
    }

    /// Bumped on an in-app language change so the SwiftUI tree re-reads every
    /// `NSLocalizedString`. The selection survives the rebuild.
    @Published private(set) var languageRevision = 0

    private var languageObserver: NSObjectProtocol?

    /// Bumped when the whole config was replaced while running, so the settings
    /// window is rebuilt: several pages copy a setting into their own state
    /// when they appear, and would go on showing the old value.
    @Published private(set) var configRevision = 0

    /// Opens the onboarding guide. Set by `MenuBarController`, which owns the
    /// windows; Settings → General calls it.
    var showOnboarding: () -> Void = {}

    init(updateController: UpdateController) {
        self.updateController = updateController
        let llm = LLMService()
        self.llm = llm
        let actions = ActionStore()
        self.actions = actions
        let controller = PopBarController(llm: llm, actionStore: actions)
        self.controller = controller
        self.store = PopBarStore(controller: controller)

        // A launch override can pre-select a page (dev/screenshot affordance, inert
        // in normal use), via `open <app> --args --page <id>`.
        let launchPage = Self.launchArgument("--page")
        self.selection = launchPage.flatMap(SettingsPage.init(rawValue:)) ?? .general

        // The page follows the app's language setting (nil follows the system).
        let moreApps = MoreAppsStore(configuration: .init(language: LocalizationOverride.activeCode))
        moreApps.onEvent = { Analytics.trackMoreApps($0) }
        self.moreApps = moreApps

        languageObserver = NotificationCenter.default.addObserver(
            forName: .appLanguageChanged, object: nil, queue: .main
        ) { [weak self] _ in
            self?.moreApps.language = LocalizationOverride.activeCode
            self?.languageRevision &+= 1
        }
    }

    /// Jump to the More Apps page from inside the window. `source` says where
    /// the user came from (`about`) and is reported with the page-view event.
    func showMoreApps(from source: String) {
        moreApps.nextViewSource = source
        selection = .moreApps
    }

    deinit {
        if let languageObserver { NotificationCenter.default.removeObserver(languageObserver) }
    }

    // MARK: - A config replaced while running

    /// The whole config was replaced while the app runs (`cli apply`,
    /// `cli rollback`, `cli reload`): bring everything that keeps settings in
    /// line with it. Nothing restarts.
    ///
    /// Each line is that model's ONE way of reading its settings — the same
    /// function its initializer runs at launch — so a reload leaves the app
    /// where a restart with the same config would. See
    /// `docs/agent-config-flow.html`.
    func syncFromConfig() {
        PopBarPreferences.migrateRingSections()
        Preferences.syncLanguageFromConfig()
        actions.syncFromConfig()
        llm.settings.syncFromConfig()
        SpeechSettingsStore.shared.syncFromConfig()
        store.syncFromConfig()
        HistoryStore.shared.applyRetention()
        // A plugin's preferences or its on/off switch may have changed.
        PluginRuntime.shared.reload()
        configRevision &+= 1
    }

    // MARK: - Lifecycle

    /// Start the app-lifetime background work. Called from `applicationDidFinishLaunching`.
    /// `promptForAccessibility: false` on a first launch, where the onboarding
    /// guide asks for the permission itself (see `startIfPermitted`).
    func activate(promptForAccessibility: Bool = true) {
        controller.startIfPermitted(prompt: promptForAccessibility)
        // The screenshot-OCR hotkey has its own lifecycle: it is registered even
        // when the selection popup is switched off, because they are separate
        // features that happen to live in one app.
        controller.startOCRIfEnabled()
        // So does the popup hotkey: it works while paused, which is the point.
        controller.startPopupHotKeyIfEnabled()
        startHistoryRetention()

        // Dev/screenshot affordance: pop a sample popup shortly after launch, so the
        // capsule or wheel can be looked at without selecting text by hand. Passed
        // as `open <app> --args --popbar-preview`, because `open` does not forward
        // the shell environment.
        if CommandLine.arguments.contains("--popbar-preview") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [controller] in
                controller.showPreview()
            }
        }

        #if DEBUG
        // Dev affordance: run image files through the image-drop pipeline after
        // the drop (read → decode → recognise) and log the outcome, showing
        // nothing. `--image-drop-check <path>`, repeatable.
        let args = CommandLine.arguments
        // `--image-drop-check-pasteboard <name>` reads a named pasteboard the way
        // a drop is read.
        for (i, arg) in args.enumerated() where i + 1 < args.count {
            let value = args[i + 1]
            let delay = DispatchTime.now() + 2 + Double(i) * 0.1
            if arg == "--image-drop-check" {
                DispatchQueue.main.asyncAfter(deadline: delay) { [controller] in controller.checkImageDrop(file: URL(fileURLWithPath: value)) }
            } else if arg == "--image-drop-check-pasteboard" {
                DispatchQueue.main.asyncAfter(deadline: delay) { [controller] in controller.checkImageDrop(pasteboard: value) }
            }
        }
        #endif

        // The store was built before any of the above ran, so its snapshot of
        // "is the hotkey registered / is the popup monitoring" is from before the
        // answer existed. Without this the OCR page opens claiming the shortcut is
        // taken by another app, having just registered it successfully.
        store.refreshTrust()
    }

    /// Stop background work cleanly (from `applicationWillTerminate`).
    func shutdown() {
        controller.shutdown()
        controller.stopScreenOCR()   // not torn down by stop() — independent lifecycle
        retentionTimer?.invalidate()
        // A record made in the last moment is still queued: let it land.
        HistoryStore.shared.flush()
    }

    /// Applies the history's retention period now and twice a day, so a Mac
    /// that is never restarted still sheds old records.
    private var retentionTimer: Timer?

    private func startHistoryRetention() {
        HistoryStore.shared.applyRetention()
        retentionTimer = Timer.scheduledTimer(withTimeInterval: 12 * 3600, repeats: true) { _ in
            HistoryStore.shared.applyRetention()
        }
    }

    // MARK: - Launch arguments

    /// The value following a `--flag` in the launch arguments (as passed by
    /// `open … --args --flag <value>`), or nil if absent.
    private static func launchArgument(_ flag: String) -> String? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        let value = args[i + 1]
        return value.hasPrefix("-") ? nil : value
    }
}
