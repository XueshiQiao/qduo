import Foundation
import PluginModel
import Conditions

/// Every action with what applies to it, sorted by who says so: the contents of
/// the overview window (`SuggestOverviewView`).
enum SuggestOverview {

    enum Section: String, CaseIterable, Identifiable {
        /// A model could write one and has not yet.
        case missing
        case ai
        case user
        /// Comes with QDuo or with a plugin.
        case builtin
        /// Only a sentence: Jev tells.
        case jev
        /// Suits any text, so it has no condition.
        case general
        case never
        var id: String { rawValue }
    }

    struct Row: Identifiable, Equatable {
        let action: PopBarActionConfig
        /// The group it is in; empty at the top level.
        let groupTitle: String
        let section: Section
        let setting: SuggestSetting
        /// The part of a selection it works on; nil for all of it.
        var takes: TakenPart?
        /// The action was changed after its condition was written.
        let isStale: Bool
        var id: String { action.id }

        var suggest: ActionSuggest? { if case .fits(let suggest) = setting { return suggest }; return nil }
        var isWrittenByAI: Bool { suggest?.source == ActionSuggest.Source.ai.rawValue }
    }

    /// In the order of the ring. Groups that run nothing are not actions.
    static func rows(_ actions: [PopBarActionConfig], manifests: [String: PluginManifest], languages: [String],
                     isMissing: (PopBarActionConfig) -> Bool) -> [Row] {
        actions.flatMap { top in
            (top.kind == .group ? [] : [(top, "")]) + top.children.map { ($0, top.title) }
        }.map { action, group in
            let setting = BuiltinSuggest.setting(for: action, manifests: manifests, languages: languages)
            return Row(action: action, groupTitle: group, section: section(setting, isMissing: isMissing(action)),
                       setting: setting, takes: BuiltinSuggest.takes(action, manifests: manifests), isStale: action.suggestIsStale)
        }
    }

    private static func section(_ setting: SuggestSetting, isMissing: Bool) -> Section {
        switch setting {
        case .never: return .never
        case .general: return isMissing ? .missing : .general
        case .fits(let suggest):
            guard suggest.rule != nil else { return .jev }
            switch suggest.source.flatMap(ActionSuggest.Source.init(rawValue:)) {
            case .ai?: return .ai
            case .builtin?, .plugin?: return .builtin
            case .user?, nil: return .user
            }
        }
    }

    /// The actions whose rule says yes to `text`. Off the main thread.
    static func recommended(for text: String, in rows: [Row]) async -> [String] {
        await Task.detached {
            let clock = { ProcessInfo.processInfo.systemUptime }
            let evaluator = ConditionEvaluator(now: clock, regex: TimedRegexMatcher(now: clock, onFirstTimeout: { _ in }))
            // As if it were selected somewhere it can be rewritten.
            let facts = AppSelectionFacts(text: text, appBundleID: nil, linkHint: false, isEditable: true)
            return rows.filter {
                SuggestJudge.verdict($0.setting, taking: $0.takes, facts: facts, evaluator: evaluator, deadline: clock() + 0.3) == .fits
            }.map(\.id)
        }.value
    }
}
