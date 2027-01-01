import Foundation
import PluginModel
import Conditions

/// The settings of the recommendations, in the config file under `suggest`.
enum SuggestPreferences {
    private static let store = ConfigStore.shared

    /// The button is on the ring and the bar. Default on.
    static var isOn: Bool {
        get { store.bool("suggest.enabled", default: true) }
        set { store.set("suggest.enabled", newValue) }
    }
    /// The last button rather than the first.
    static var isLast: Bool {
        get { store.string("suggest.position", default: "first") == "last" }
        set { store.set("suggest.position", newValue ? "last" : "first") }
    }
    /// Recommend QDuo's own actions the user has not added. Default on.
    static var offersOthers: Bool {
        get { store.bool("suggest.offerOthers", default: true) }
        set { store.set("suggest.offerOthers", newValue) }
    }
    /// Actions of the catalog the user does not want recommended, by id.
    static var muted: Set<String> {
        get { Set(store.value("suggest.muted")?.arrayValue?.compactMap(\.stringValue) ?? []) }
        set { store.set("suggest.muted", .array(newValue.sorted().map(JSONValue.string))) }
    }
    /// Under a result, show what to do with it next. Default on.
    static var offersNext: Bool {
        get { store.bool("suggest.next", default: true) }
        set { store.set("suggest.next", newValue) }
    }
    /// Ask Jev what a rule cannot tell. It sends the selected text, so it is
    /// off until someone turns it on, and does nothing without a key.
    static var asksJev: Bool {
        get { store.bool("suggest.jev", default: false) }
        set { store.set("suggest.jev", newValue) }
    }
}

/// Keeps what recommending needs at hand: the habits, and Jev's key. Both come
/// from the disk, so they are read in the background and kept in memory. Main
/// thread only.
final class SuggestEngine: ObservableObject {

    static let shared = SuggestEngine()
    private static let log = FileLog("Suggest")
    /// An answer later than this after the question changes nothing on screen.
    static let patience: TimeInterval = 0.8

    private(set) var habits = SuggestHabits()
    @Published private(set) var jevKey = ""
    private var reload: Task<Void, Never>?
    private var observer: NSObjectProtocol?

    /// At launch.
    func start(llm: LLMService) {
        guard observer == nil else { return }
        self.llm = llm
        hasModel = llm.defaultConfig() != nil
        observer = NotificationCenter.default.addObserver(forName: .historyDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.loadHabits(after: 1)
        }
        loadHabits(after: 0)
        loadKey()
    }

    func loadKey() {
        Task.detached {
            let found = LLMKeyStore().key(for: JevClient.keyName)
            await MainActor.run { self.jevKey = found }
        }
    }

    func saveKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        jevKey = trimmed
        Task.detached {
            if trimmed.isEmpty { LLMKeyStore().clear(for: JevClient.keyName) } else { LLMKeyStore().save(trimmed, for: JevClient.keyName) }
        }
    }

    var canAskJev: Bool { SuggestPreferences.asksJev && !jevKey.isEmpty }

    #if DEBUG
    /// Only in memory: a self-test never touches the Keychain.
    func useForSelfTest(key: String) { jevKey = key }
    func loadForSelfTest(llm: LLMService) async {
        hasModel = llm.defaultConfig() != nil
        habits = await SuggestHabitLoader.shared.load()
    }
    #endif

    private func loadHabits(after seconds: Double) {
        reload?.cancel()
        // Habits are part of the history: switched off, they are not used either.
        guard HistoryPreferences.enabled else { habits = SuggestHabits(); return }
        reload = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            let found = await SuggestHabitLoader.shared.load()
            guard !Task.isCancelled else { return }
            self.habits = found
            if let llm = self.llm { self.hasModel = llm.defaultConfig() != nil }
        }
    }

    // MARK: - One selection

    /// Taken on the main thread, used on the evaluation queue.
    struct Request {
        let habits: SuggestHabits
        let isLast: Bool
        /// What the user does not have and a text can call for.
        let offered: [PopBarActionConfig]
        /// The button stays with nothing in it (the ring styles).
        let keepsEmpty: Bool
        let languages: [String]
        /// For a result rather than a selection: no button is put anywhere, and
        /// the action the result came from is not recommended again.
        var isForResult = false
        var excludedID: String?
    }

    /// Nil when nothing is to be recommended at all.
    func request(for actions: [PopBarActionConfig]) -> Request? {
        guard SuggestPreferences.isOn else { return nil }
        return makeRequest(for: actions)
    }

    /// For a result made by `madeBy`. Has its own switch.
    func requestForResult(madeBy: String, actions: [PopBarActionConfig]) -> Request {
        var request = makeRequest(for: actions)
        request.isForResult = true
        request.excludedID = madeBy
        return request
    }

    // MARK: - What the user does not have

    /// Everything QDuo can do that is not in `actions`, kept until one of them
    /// changes: it is asked for at every popup.
    func missing(besides actions: [PopBarActionConfig]) -> [PopBarActionConfig] {
        let manifests = PluginRuntime.shared.model.manifestsByID
        let key = CatalogKey(actions: actions, plugins: manifests.mapValues { $0.version.description }, switchedOff: PluginSettings.switchedOff(),
                             languages: PluginLanguage.preferred, hasModel: hasModel)
        if let catalog, catalog.key == key { return catalog.missing }
        let found = ActionCatalog.missing(from: actions, manifests: manifests, switchedOff: key.switchedOff, languages: key.languages,
                                          hasModel: hasModel)
        catalog = (key, found, ActionCatalog.recommendable(found, manifests: manifests, languages: key.languages))
        return found
    }

    /// Of those, the ones a text can call for; `withMuted`: also the ones the
    /// user does not want to see.
    func offered(besides actions: [PopBarActionConfig], withMuted: Bool = false) -> [PopBarActionConfig] {
        guard SuggestPreferences.offersOthers || withMuted else { return [] }
        _ = missing(besides: actions)
        let all = catalog?.recommendable ?? []
        let muted = withMuted ? [] : SuggestPreferences.muted
        return muted.isEmpty ? all : all.filter { !muted.contains($0.id) }
    }

    private struct CatalogKey: Equatable {
        let actions: [PopBarActionConfig]
        let plugins: [String: String]
        let switchedOff: Set<String>
        let languages: [String]
        let hasModel: Bool
    }
    private var catalog: (key: CatalogKey, missing: [PopBarActionConfig], recommendable: [PopBarActionConfig])?
    /// A language model is set up. Looked up now and then, not at every popup:
    /// it asks the Keychain.
    private var hasModel = false
    private weak var llm: LLMService?

    private func makeRequest(for actions: [PopBarActionConfig]) -> Request {
        return Request(habits: habits, isLast: SuggestPreferences.isLast, offered: offered(besides: actions),
                       keepsEmpty: PopBarPreferences.style.isWheel, languages: PluginLanguage.preferred)
    }

    static func work(_ request: Request, shown: [PopBarActionConfig], offered: [PopBarActionConfig],
                     manifests: [String: PluginManifest], file: SelectedFile, facts: AppSelectionFacts, evaluator: ConditionEvaluator,
                     deadline: TimeInterval) -> SuggestWorked {
        let candidates = SuggestRing.candidates(in: shown, offered: offered, manifests: manifests, languages: request.languages,
                                                isForResult: request.isForResult, file: file,
                                                facts: facts, evaluator: evaluator, deadline: deadline)
            .filter { $0.action.id != request.excludedID }
        let context = SuggestRanker.Context(textClass: TextClass.name(of: facts), app: facts.appBundleID, habits: request.habits)
        return SuggestWorked(suggestion: SuggestRanker.suggestion(from: candidates, in: context), candidates: candidates, context: context)
    }

    /// Jev's answers for what `worked` could not tell, or nil when it is not to
    /// be asked, or does not answer.
    func askJev(about text: String, for worked: SuggestWorked) async -> [String: Double]? {
        let questions = worked.questions
        guard canAskJev, !questions.isEmpty else { return nil }
        guard !SuggestPrivacy.looksSecret(text) else { Self.log.info("jev: kept back, looks like a secret"); return nil }
        let started = ProcessInfo.processInfo.systemUptime
        do {
            let answers = try await JevClient.shared.ask(text, conditions: questions, key: jevKey)
            let taken = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
            Self.log.info("jev: \(questions.count) question(s), \(answers.values.filter { $0 >= SuggestWorked.sure }.count) yes, \(taken) ms")
            return answers
        } catch {
            Self.log.info("jev: no answer — \(error.localizedDescription)")
            return nil
        }
    }
}

/// Reads the habits out of the history, off the main thread. What sort of text
/// a record was is worked out once and remembered by the record's number.
actor SuggestHabitLoader {
    static let shared = SuggestHabitLoader()
    private var classes: [Int64: String] = [:]

    func load() async -> SuggestHabits {
        let now = Date()
        let uses = await HistoryStore.shared.recentUses(limit: 3000)
        let since = now.addingTimeInterval(-30 * 86_400)
        let popups = await HistoryStore.shared.popupCounts(since: since)
        let first = await HistoryStore.shared.firstPopupDay()
        var found: [Int64: String] = [:]
        let habits = uses.map { use -> SuggestHabits.Use in
            let name = classes[use.id] ?? TextClass.name(of: AppSelectionFacts(text: String(use.input.prefix(2000)), appBundleID: nil, linkHint: false))
            found[use.id] = name
            return SuggestHabits.Use(actionID: use.actionID, textClass: name, app: use.app, date: use.date, wasSuggested: use.wasSuggested)
        }
        classes = found
        return SuggestHabits(uses: habits, popups: popups, popupsSince: first.map { max($0, since) })
    }
}
