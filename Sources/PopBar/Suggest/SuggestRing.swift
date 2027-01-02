import Foundation
import PluginModel
import Conditions

/// The "Recommended" button, at a fixed place on the first ring. It holds copies
/// of up to three actions; the actions stay where they are.
///
///     nothing to recommend → "Recommended", pale; a click does nothing
///     one                  → that action itself: its name, its icon, and a click
///                            runs it
///     two or three         → the first, in the same way; the others unfold from it
enum SuggestRing {

    static let groupID = "qduo.suggest"

    /// Always under the one id: to the ring it is one slice that changes, not one
    /// that goes and another that comes.
    static func button(_ suggestion: Suggestion) -> PopBarActionConfig {
        guard var first = suggestion.actions.first else {
            return PopBarActionConfig(id: groupID, title: L("suggest.group.title"), iconSymbol: "sparkles", kind: .group)
        }
        first.standsForID = first.id
        first.id = groupID
        first.children = Array(suggestion.actions.dropFirst())
        return first
    }

    /// The first ring with the button in it. `keepsEmpty`: it is there with
    /// nothing to recommend too. On a ring, one slice less turns all the others
    /// to another angle; on the capsule an empty button is only in the way.
    static func placing(_ suggestion: Suggestion, in actions: [PopBarActionConfig], isLast: Bool, keepsEmpty: Bool,
                        manifests: [String: PluginManifest]) -> [PopBarActionConfig] {
        let rest = actions.filter { $0.id != groupID && !moves($0, manifests: manifests) }
        if suggestion.actions.isEmpty, !keepsEmpty { return rest }
        return isLast ? rest + [button(suggestion)] : [button(suggestion)] + rest
    }

    /// An action on the first ring that appears only over its own sort of text
    /// (the calculator) is recommended instead: coming and going there, it moved
    /// every other button.
    static func moves(_ action: PopBarActionConfig, manifests: [String: PluginManifest]) -> Bool {
        guard action.kind == .plugin, !action.hasChildren, action.when == nil,
              WhenFilter.condition(of: action, manifests: manifests) != nil else { return false }
        if case .fits = BuiltinSuggest.setting(for: action, manifests: manifests) { return true }
        return false
    }

    /// Everything that could be recommended: what is inside the groups, what
    /// moves off the first ring, and what the user does not have (`offered`,
    /// from `ActionCatalog`).
    /// The rest of the first ring is in sight already — not under a result
    /// (`isForResult`), where it counts as well, except Copy: the panel has that.
    static func candidates(in shown: [PopBarActionConfig], offered: [PopBarActionConfig] = [], manifests: [String: PluginManifest],
                           languages: [String], isForResult: Bool = false, file: SelectedFile = .unknown, facts: AppSelectionFacts,
                           evaluator: ConditionEvaluator, deadline: TimeInterval) -> [SuggestCandidate] {
        let own = isForResult
            ? NextSteps.usable(shown).flatMap { [$0] + $0.children }.filter { $0.kind != .group && $0.kind != .copy }
                .map { var alone = $0; alone.children = []; return alone }
            : shown.flatMap { moves($0, manifests: manifests) ? [$0] : $0.children }
        func candidate(_ action: PopBarActionConfig, isOffered: Bool) -> SuggestCandidate {
            let setting = BuiltinSuggest.setting(for: action, manifests: manifests, languages: languages)
            let taken = BuiltinSuggest.takes(action, manifests: manifests)
            let verdict = file.allows(action)
                ? SuggestJudge.verdict(setting, taking: taken, facts: facts, evaluator: evaluator, deadline: deadline) : .doesNotFit
            var isSpecific = false, reason: String?
            if verdict == .fits, case .fits(let suggest) = setting, let rule = suggest.rule {
                isSpecific = SuggestBreadth.isSpecific(rule, evaluator: evaluator)
                reason = facts.part(taken).map { String(format: L("suggest.why.part"), $0.part.text.shortened(to: 40)) }
                    ?? String(format: L("suggest.why.rule"), suggest.text)
            }
            return SuggestCandidate(action: action, verdict: verdict, isSpecific: isSpecific, isOffered: isOffered, reason: reason)
        }
        let owned = own.map { candidate($0, isOffered: false) }
        let hasChosen = owned.contains { $0.verdict == .fits && $0.isSpecific }
        return owned + offered.filter { !(hasChosen && ActionCatalog.isPersonal($0)) }.map { candidate($0, isOffered: true) }
    }
}

/// What one popup's recommendations were worked out from, kept so that
/// Jev's answers can be added to it.
struct SuggestWorked {
    /// From this answer on a condition counts as holding.
    static let sure = 0.8

    var suggestion: Suggestion
    var candidates: [SuggestCandidate]
    var context: SuggestRanker.Context

    /// The recommended actions whose condition is about this sort of text.
    var fittingIDs: [String] {
        let shown = Set(suggestion.actions.map(\.id))
        return candidates.filter { $0.verdict == .fits && $0.isSpecific && shown.contains($0.action.id) }.map(\.action.id)
    }

    /// What is left for Jev, by action id; also when a rule found something: an
    /// English film title is English too.
    var questions: [String: String] {
        var out: [String: String] = [:]
        for candidate in candidates where candidate.verdict == .needsModel {
            if case .fits(let suggest) = BuiltinSuggest.setting(for: candidate.action) { out[candidate.action.id] = suggest.question ?? suggest.text }
        }
        return out
    }

    func answered(_ answers: [String: Double]) -> SuggestWorked {
        var new = self
        for (index, candidate) in candidates.enumerated() where candidate.verdict == .needsModel {
            guard let likely = answers[candidate.action.id] else { continue }
            new.candidates[index].verdict = likely >= Self.sure ? .fits : .doesNotFit
            new.candidates[index].isSpecific = true
            guard case .fits(let suggest) = BuiltinSuggest.setting(for: candidate.action) else { continue }
            new.candidates[index].reason = String(format: L("suggest.why.jev"), suggest.text, Int((likely * 100).rounded()))
        }
        new.suggestion = Self.keeping(suggestion, in: SuggestRanker.suggestion(from: new.candidates, in: context))
        return new
    }

    /// The answers come when the recommendations are in sight already. What is
    /// there stays in its place, one that has to go gives its place to a new one,
    /// and the other new ones go behind.
    private static func keeping(_ old: Suggestion, in new: Suggestion) -> Suggestion {
        guard !old.actions.isEmpty else { return new }
        let stay = Set(old.actions.map(\.id)).intersection(new.actions.map(\.id))
        var added = new.actions.filter { !stay.contains($0.id) }[...]
        var merged = new
        merged.actions = old.actions.compactMap { stay.contains($0.id) ? $0 : added.popFirst() } + added
        return merged
    }
}

/// Whether a rule is about a particular sort of text: it says yes to few of the
/// things people select in a day. Used on the evaluation queue only.
enum SuggestBreadth {
    private static let share = 0.25
    private static var known: [String: Bool] = [:]
    /// Kept, because working out a text's language is the slow part.
    private static let texts = SuggestWriter.ordinary.map {
        AppSelectionFacts(text: $0, appBundleID: nil, linkHint: false, isEditable: true)
    }

    static func isSpecific(_ rule: JSONValue, evaluator: ConditionEvaluator) -> Bool {
        let name = rule.prettyText
        if let answer = known[name] { return answer }
        guard let condition = SuggestJudge.parsed(rule) else { return false }
        let taken = texts.filter { evaluator.evaluate(condition, facts: $0, js: nil, deadline: .infinity) == .yes }.count
        let answer = Double(taken) / Double(texts.count) <= share
        if known.count > 500 { known = [:] }
        known[name] = answer
        return answer
    }
}

extension PopBarActionConfig {
    /// The "Recommended" button, whatever is in it.
    var isSuggestGroup: Bool { id == SuggestRing.groupID }
    /// The "Recommended" button with an action in it.
    var hasSuggestion: Bool { isSuggestGroup && standsForID != nil }

    /// The action to run for a click on this one.
    var toRun: PopBarActionConfig {
        guard let standsForID else { return self }
        var action = self
        action.id = standsForID
        action.standsForID = nil
        action.children = []
        return action
    }
}

extension String {
    /// With "…" in the middle: the end of an address says as much as its beginning.
    func shortened(to length: Int) -> String {
        count <= length ? self : prefix(length * 2 / 3) + "…" + suffix(length / 3 - 1)
    }
}
