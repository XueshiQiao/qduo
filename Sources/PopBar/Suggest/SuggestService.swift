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

    struct Progress: Equatable {
        var total = 0, written = 0, general = 0, failed = 0
        /// Why the last one failed.
        var problem: String?
        var done: Int { written + general + failed }
        var isRunning: Bool { done < total }
    }

    /// The run over existing actions the user started; nil before the first.
    @Published private(set) var progress: Progress?
    private var run: Task<Void, Never>?

    private static let autoWritePath = "suggest.autoWrite"
    /// Write conditions by itself when an action is added or changed. Default on.
    var writesBySelf: Bool {
        get { ConfigStore.shared.bool(Self.autoWritePath, default: true) }
        set { ConfigStore.shared.set(Self.autoWritePath, newValue); objectWillChange.send() }
    }

    // MARK: - Which actions

    /// Nothing says yet when to recommend it, and a model could tell from what
    /// it does.
    private func needsWriting(_ action: PopBarActionConfig) -> Bool {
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
        guard writesOnSave(action, llm: llm), let config = llm.defaultConfig() else { return }
        let writer = Self.writer(llm: llm, config: config)
        Task { @MainActor in
            do {
                let outcome = try await writer.write(for: action)
                Self.store(outcome, for: action, in: store)
            } catch {
                // Recommending still works from habits; the editor says more.
                Self.log.info("no condition written for a new action: \(Self.words(for: error))")
            }
        }
    }

    /// Writes one for every action that has none. Started by the user.
    func writeAll(store: ActionStore, llm: LLMService) {
        guard progress?.isRunning != true, let config = llm.defaultConfig() else { return }
        let waiting = waiting(in: store.actions)
        guard !waiting.isEmpty else { return }
        progress = Progress(total: waiting.count)
        let writer = Self.writer(llm: llm, config: config)
        run = Task { @MainActor in
            await withTaskGroup(of: (PopBarActionConfig, Result<SuggestWriter.Outcome, Error>).self) { group in
                var next = waiting.makeIterator()
                func startOne() {
                    guard !Task.isCancelled, let action = next.next() else { return }
                    group.addTask {
                        do { return (action, .success(try await writer.write(for: action))) } catch { return (action, .failure(error)) }
                    }
                }
                for _ in 0..<Self.atOnce { startOne() }
                for await (action, result) in group {
                    guard !Task.isCancelled else { continue }
                    switch result {
                    case .success(let outcome):
                        Self.store(outcome, for: action, in: store)
                        if outcome == .general { self.progress?.general += 1 } else { self.progress?.written += 1 }
                    case .failure(let error):
                        self.progress?.failed += 1
                        self.progress?.problem = Self.words(for: error)
                    }
                    startOne()
                }
            }
            self.run = nil
        }
    }

    func stop() {
        run?.cancel()
        run = nil
        if var stopped = progress { stopped.total = stopped.done; progress = stopped }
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
