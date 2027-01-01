import SwiftUI

/// Has the user's model write the `suggest` of actions that need one: by itself
/// when an action is added or changed, and for all the others when asked to.
///
///     an action was saved:
///         it has a `suggest` of the user's, or a built-in one applies → nothing
///         the model wrote one and the action has not changed since    → nothing
///         writing by itself is switched off, or no model is set up    → nothing
///         else → ask in the background, and store the answer if the action is
///                still there and still does the same thing
///
/// Main thread only; the asking itself is off it.
final class SuggestService: ObservableObject {

    static let shared = SuggestService()
    private static let log = FileLog("Suggest")
    /// At most this many questions at a time, so a long list neither floods a
    /// provider nor takes minutes.
    private static let atOnce = 3

    /// Where the writing of one action's condition stands.
    enum RowState: Equatable { case queued, writing, done, failed(String) }

    /// By action id, from the last time something was started. Shown in the
    /// overview.
    @Published private(set) var states: [String: RowState] = [:]
    private var queue: [PopBarActionConfig] = []
    private var running: [String: Task<Void, Never>] = [:]

    var isWriting: Bool { !running.isEmpty || !queue.isEmpty }
    var totalCount: Int { states.count }
    var doneCount: Int { states.values.filter { $0 != .queued && $0 != .writing }.count }

    private static let autoWritePath = "suggest.autoWrite"
    /// Write conditions by itself when an action is added or changed. Default on.
    var writesBySelf: Bool {
        get { ConfigStore.shared.bool(Self.autoWritePath, default: true) }
        set { ConfigStore.shared.set(Self.autoWritePath, newValue); objectWillChange.send() }
    }

    // MARK: - Which actions

    /// Nothing says yet when to recommend it, and a model could tell from what
    /// it does.
    func needsWriting(_ action: PopBarActionConfig) -> Bool {
        guard !action.isUnsupported,
              [.ai, .openURL, .shortcut, .script, .systemTranslate, .plugin].contains(action.kind) else { return false }
        let stored = action.suggest?.objectValue.map(ActionSuggest.init)
        if let stored {
            // Written by the model for what the action did then. "General" is
            // stored too, as an empty one, so it is not asked about again.
            guard stored.source == ActionSuggest.Source.ai.rawValue, let madeFrom = stored.madeFrom else { return false }
            if madeFrom == action.suggestFingerprint { return false }
        } else if action.suggest != nil {
            return false
        }
        return BuiltinSuggest.inherited(by: action, manifests: PluginRuntime.shared.model.manifestsByID) == .general
    }

    func writesOnSave(_ action: PopBarActionConfig, llm: LLMService) -> Bool {
        writesBySelf && needsWriting(action) && llm.defaultConfig() != nil
    }

    /// The actions, in groups too, that have none yet.
    func waiting(in actions: [PopBarActionConfig]) -> [PopBarActionConfig] {
        actions.flatMap { [$0] + $0.children }.filter(needsWriting)
    }

    // MARK: - Writing

    /// Called after an action was added or changed.
    func actionSaved(_ action: PopBarActionConfig, store: ActionStore, llm: LLMService) {
        guard writesOnSave(action, llm: llm) else { return }
        write([action], store: store, llm: llm)
    }

    /// Writes one for each of these, whatever they have now. Ones already
    /// waiting or being written are left alone.
    func write(_ actions: [PopBarActionConfig], store: ActionStore, llm: LLMService) {
        guard llm.defaultConfig() != nil else { return }
        // What an earlier run ended with says nothing about this one.
        if !isWriting { states = [:] }
        for action in actions where running[action.id] == nil && !queue.contains(where: { $0.id == action.id }) {
            states[action.id] = .queued
            queue.append(action)
        }
        startNext(store: store, llm: llm)
    }

    private func startNext(store: ActionStore, llm: LLMService) {
        while running.count < Self.atOnce, !queue.isEmpty {
            let action = queue.removeFirst()
            guard let config = llm.defaultConfig() else { states[action.id] = .failed(L("suggest.page.needsModel")); continue }
            let writer = Self.writer(llm: llm, config: config)
            states[action.id] = .writing
            running[action.id] = Task { @MainActor in
                do {
                    let outcome = try await writer.write(for: action)
                    guard !Task.isCancelled else { return }
                    Self.store(outcome, for: action, in: store)
                    self.states[action.id] = .done
                } catch {
                    guard !Task.isCancelled else { return }
                    self.states[action.id] = .failed(Self.words(for: error))
                    Self.log.info("no condition written: \(Self.words(for: error))")
                }
                self.running[action.id] = nil
                self.startNext(store: store, llm: llm)
            }
        }
    }

    func stop() {
        for (id, task) in running { task.cancel(); states[id] = nil }
        for action in queue { states[action.id] = nil }
        running = [:]
        queue = []
    }

    /// Stored only if the action is still there and does what it did when it was
    /// asked about, and the user has not written one meanwhile.
    private static func store(_ outcome: SuggestWriter.Outcome, for asked: PopBarActionConfig, in store: ActionStore) {
        guard var current = store.action(id: asked.id), current.suggestFingerprint == asked.suggestFingerprint,
              current.suggest == asked.suggest else { return }
        switch outcome {
        case .written(let suggest): current.suggest = suggest.json
        case .general: current.suggest = ActionSuggest(source: .ai, madeFrom: asked.suggestFingerprint).json
        }
        store.update(current)
    }

    static func writer(llm: LLMService, config: LLMConfig) -> SuggestWriter {
        let locale = LocalizationOverride.locale
        let language = locale.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
        return SuggestWriter(ask: { try await llm.complete(config, system: $0, user: $1) }, sentenceLanguage: language)
    }

    static func words(for error: Error) -> String {
        if error as? SuggestWriter.Failure == .unusableReply { return L("suggest.write.unusable") }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
