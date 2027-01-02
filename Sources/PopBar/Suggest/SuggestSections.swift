import SwiftUI
import Conditions

/// The editor's two conditions, each with words, a rule and a place to try it:
/// when the action is recommended (`suggest`), and when it is shown (`when`).
struct SuggestSection: View {

    @Binding var action: PopBarActionConfig
    @ObservedObject var llm: LLMService
    @State var showsRule = false
    /// What the try field starts with (the self-test draws it filled in).
    var tryText = ""
    @ObservedObject private var plugins = PluginRuntime.shared.model

    private enum Mode: Hashable { case automatic, own, never }

    @State private var mode: Mode = .automatic
    /// Edited apart from the action: an empty one is a state while typing, and
    /// means "automatic" once stored.
    @State private var own = ActionSuggest()
    @State private var loaded = false
    @State private var writing: Task<Void, Never>?
    @State private var writingFailed: String?

    private var inherited: SuggestSetting {
        BuiltinSuggest.inherited(by: action, manifests: plugins.manifestsByID, languages: UserLanguages.preferred)
    }

    var body: some View {
        Section {
            Picker(L("suggest.mode"), selection: Binding(get: { mode }, set: switchMode)) {
                Text(L("suggest.mode.automatic")).tag(Mode.automatic)
                Text(L("suggest.mode.own")).tag(Mode.own)
                Text(L("suggest.mode.never")).tag(Mode.never)
            }
            switch mode {
            case .automatic: automatic
            case .own: ownCondition
            case .never: EmptyView()
            }
            if let rule = ruleInForce { RuleTryField(rule: rule, takes: takes, yes: L("suggest.try.yes"), no: L("suggest.try.no"), text: tryText) }
        } header: {
            Text(L("suggest.header"))
        } footer: {
            Text(L("suggest.footer")).fixedSize(horizontal: false, vertical: true)
        }
        .onAppear(perform: load)
        .onDisappear { writing?.cancel() }
    }

    private var takes: TakenPart? { BuiltinSuggest.takes(action, manifests: plugins.manifestsByID) }

    /// The rule the try field runs: the one being edited, or the inherited one.
    private var ruleInForce: JSONValue? {
        switch mode {
        case .own: return own.rule
        case .automatic: if case .fits(let suggest) = inherited { return suggest.rule }; return nil
        case .never: return nil
        }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        switch SuggestSetting(action.suggest) {
        case .general: mode = .automatic
        case .never: mode = .never
        case .fits(let suggest): mode = .own; own = suggest
        }
    }

    private func switchMode(to new: Mode) {
        guard new != mode else { return }
        writing?.cancel()
        mode = new
        switch new {
        case .automatic: action.suggest = nil
        case .never: action.suggest = SuggestSetting.never.json
        case .own:
            // What applied until now is the place to start from.
            if own.isEmpty, case .fits(var suggest) = inherited {
                suggest.source = ActionSuggest.Source.user.rawValue
                own = suggest
            }
            storeOwn()
        }
    }

    /// `byUser`: typed here, as opposed to written by the model.
    private func storeOwn(byUser: Bool = false) {
        if byUser {
            own.source = ActionSuggest.Source.user.rawValue
            own.madeFrom = action.suggestFingerprint
        }
        action.suggest = SuggestSetting.fits(own).json
    }

    // MARK: - Automatic

    @ViewBuilder
    private var automatic: some View {
        switch inherited {
        case .fits(let suggest):
            Text(suggest.text).fixedSize(horizontal: false, vertical: true)
        case .general:
            Text(L(SuggestService.shared.writesOnSave(action, llm: llm) ? "suggest.automatic.willWrite" : "suggest.automatic.general"))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .never:
            Text(L("suggest.automatic.never")).font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: - The action's own

    @ViewBuilder
    private var ownCondition: some View {
        if action.suggestIsStale {
            Label(L(own.source == ActionSuggest.Source.user.rawValue ? "suggest.stale.user" : "suggest.stale.ai"),
                  systemImage: "clock.arrow.circlepath")
                .font(.caption).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
        TextField(L("suggest.text"), text: Binding(get: { own.text }, set: { own.text = $0; storeOwn(byUser: true) }),
                  prompt: Text(L("suggest.text.prompt")), axis: .vertical)
            .lineLimit(1...4)
        HStack {
            Button {
                write()
            } label: {
                Label(L(own.text.isEmpty ? "suggest.write.both" : "suggest.write.rule"), systemImage: "sparkles")
            }
            .disabled(writing != nil || llm.defaultConfig() == nil)
            if writing != nil { ProgressView().controlSize(.small) }
            Spacer()
        }
        if llm.defaultConfig() == nil {
            Text(L("suggest.write.needsModel")).font(.caption).foregroundStyle(.secondary)
        }
        if let writingFailed {
            Label(writingFailed, systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let rule = own.rule {
            Text(String(format: L("suggest.rule.sentence"), WhenWording.describe(rule)))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if !own.isEmpty {
            Text(L("suggest.rule.none")).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        DisclosureGroup(L("suggest.rule.edit"), isExpanded: $showsRule) {
            RuleEditorView(rule: Binding(get: { own.rule }, set: { own.rule = $0; storeOwn(byUser: true) }))
        }
    }

    private func write() {
        guard let config = llm.defaultConfig() else { return }
        writingFailed = nil
        let sentence = own.source == ActionSuggest.Source.ai.rawValue ? nil : own.text
        let asked = action
        writing = Task { @MainActor in
            defer { writing = nil }
            do {
                let outcome = try await SuggestService.writer(llm: llm, config: config)
                    .write(for: asked, sentence: (sentence ?? "").isEmpty ? nil : sentence)
                guard !Task.isCancelled, mode == .own else { return }
                switch outcome {
                case .written(let suggest): own = suggest; storeOwn()
                case .general: writingFailed = L("suggest.write.general")
                }
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                writingFailed = SuggestService.words(for: error)
            }
        }
    }
}

/// When the action is SHOWN at all. Edited by the user only: a mistake here
/// makes an action disappear.
struct WhenSection: View {

    @Binding var action: PopBarActionConfig
    @State private var isOn = false
    @State private var loaded = false

    var body: some View {
        Section {
            Toggle(L("when.toggle"), isOn: Binding(get: { isOn }, set: { on in
                isOn = on
                if !on { action.when = nil }
            }))
            if isOn {
                RuleEditorView(rule: $action.when, allowJS: action.kind == .plugin)
                if let when = action.when {
                    Text(WhenWording.sentence(when) ?? "").font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    RuleTryField(rule: when, takes: BuiltinSuggest.takes(action, manifests: PluginRuntime.shared.model.manifestsByID),
                                 yes: L("when.try.yes"), no: L("when.try.no"))
                }
            }
        } header: {
            Text(L("popbar.editor.when"))
        } footer: {
            Text(L(action.kind == .plugin ? "popbar.editor.when.hint.plugin" : "popbar.editor.when.hint"))
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            isOn = action.when != nil
        }
    }
}

/// Paste a text, see what the rule says to it and which test decided.
struct RuleTryField: View {
    let rule: JSONValue
    /// The part of a selection the action works on.
    let takes: TakenPart?
    let yes: String
    let no: String

    @State var text = ""
    @State private var result: Result?

    private struct Result: Equatable {
        let verdict: SuggestVerdict
        let steps: [SuggestJudge.Step]
    }

    private struct Question: Equatable { let rule: JSONValue, text: String }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField(L("rule.try"), text: $text, prompt: Text(L("rule.try.prompt")), axis: .vertical)
                .lineLimit(1...5)
            if let result, !text.isEmpty {
                Label(result.verdict == .fits ? yes : result.verdict == .doesNotFit ? no : L("rule.try.unknown"),
                      systemImage: result.verdict == .fits ? "checkmark.circle.fill" : "minus.circle.fill")
                    .foregroundStyle(result.verdict == .fits ? .green : .secondary)
                if result.steps.count > 1 || result.verdict != .fits {
                    ForEach(Array(result.steps.enumerated()), id: \.offset) { _, step in
                        Label(step.words, systemImage: Self.symbol(step.answer))
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .task(id: Question(rule: rule, text: text)) {
            guard !text.isEmpty else { result = nil; return }
            // Judged off the main thread, once the typing pauses.
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            let answer = await Self.judge(rule, takes, text)
            if !Task.isCancelled { result = answer }
        }
    }

    private static func symbol(_ answer: Tri) -> String {
        switch answer {
        case .yes: return "checkmark"
        case .no: return "xmark"
        case .unknown: return "questionmark"
        }
    }

    private static func judge(_ rule: JSONValue, _ takes: TakenPart?, _ text: String) async -> Result {
        await Task.detached {
            let clock = { ProcessInfo.processInfo.systemUptime }
            let evaluator = ConditionEvaluator(now: clock, regex: TimedRegexMatcher(now: clock, onFirstTimeout: { _ in }))
            // Typed here, so it can be rewritten: a rule asking for that is met.
            let facts = AppSelectionFacts(text: text, appBundleID: nil, linkHint: false, isEditable: true)
            return Result(verdict: SuggestJudge.verdict(.fits(ActionSuggest(rule: rule)), taking: takes, facts: facts, evaluator: evaluator, deadline: clock() + 0.5),
                          // About the text that decided.
                          steps: SuggestJudge.steps(rule, facts: facts.part(takes)?.facts ?? facts, evaluator: evaluator, deadline: clock() + 0.5))
        }.value
    }
}
