import Foundation
import PluginModel
import Conditions

/// The "Recommended" button: a group at a fixed place on the first ring that
/// holds copies of up to three actions. The actions stay where they are.
enum SuggestRing {

    static let groupID = "qduo.suggest"

    static func group(_ suggestion: Suggestion) -> PopBarActionConfig {
        var group = PopBarActionConfig(id: groupID, title: L("suggest.group.title"), iconSymbol: "sparkles", kind: .group)
        group.children = suggestion.actions
        return group
    }

    /// The first ring with the button in it. `keepsEmpty`: it is there with
    /// nothing to recommend too. On a ring, one slice less turns all the others
    /// to another angle; on the capsule an empty button is only in the way.
    static func placing(_ suggestion: Suggestion, in actions: [PopBarActionConfig], isLast: Bool, keepsEmpty: Bool,
                        manifests: [String: PluginManifest]) -> [PopBarActionConfig] {
        let rest = actions.filter { $0.id != groupID && !moves($0, manifests: manifests) }
        if suggestion.actions.isEmpty, !keepsEmpty { return rest }
        return isLast ? rest + [group(suggestion)] : [group(suggestion)] + rest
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
    /// moves off the first ring, and QDuo's own that the user does not have.
    /// The rest of the first ring is in sight already.
    static func candidates(in shown: [PopBarActionConfig], all: [PopBarActionConfig], manifests: [String: PluginManifest],
                           languages: [String], offersOthers: Bool, facts: SelectionFacts, evaluator: ConditionEvaluator,
                           deadline: TimeInterval) -> [SuggestCandidate] {
        let own = shown.flatMap { moves($0, manifests: manifests) ? [$0] : $0.children }
        func candidate(_ action: PopBarActionConfig, isOffered: Bool) -> SuggestCandidate {
            let setting = BuiltinSuggest.setting(for: action, manifests: manifests, languages: languages)
            let verdict = SuggestJudge.verdict(setting, facts: facts, evaluator: evaluator, deadline: deadline)
            var isSpecific = false
            if verdict == .fits, case .fits(let suggest) = setting, let rule = suggest.rule {
                isSpecific = SuggestBreadth.isSpecific(rule, evaluator: evaluator)
            }
            return SuggestCandidate(action: action, verdict: verdict, isSpecific: isSpecific, isOffered: isOffered)
        }
        return own.map { candidate($0, isOffered: false) }
            + (offersOthers ? offered(besides: all).map { candidate($0, isOffered: true) } : [])
    }

    // MARK: - Actions the user does not have

    /// The ones that need no key and no setting up, and that a rule can tell.
    private static let offeredOps: [(TextTransform, String)] = [
        (.jsonPretty, "curlybraces"), (.urlDecode, "percent"), (.cleanURL, "link"),
    ]

    static func offered(besides all: [PopBarActionConfig]) -> [PopBarActionConfig] {
        let ops = Set(all.flatMap { [$0] + $0.children }.compactMap(\.op))
        return offeredOps.filter { !ops.contains($0.0.rawValue) }.map { op, icon in
            var action = DefaultActions.transform(L("transform.\(op.rawValue)"), icon, op)
            // The same every time, so that its uses add up.
            action.id = "qduo.offer.\(op.rawValue)"
            return action
        }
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

    /// What only a model can tell, by action id.
    var questions: [String: String] {
        var out: [String: String] = [:]
        for candidate in candidates where candidate.verdict == .needsModel {
            if case .fits(let suggest) = BuiltinSuggest.setting(for: candidate.action) { out[candidate.action.id] = suggest.text }
        }
        return out
    }

    func answered(_ answers: [String: Double]) -> SuggestWorked {
        var new = self
        for (index, candidate) in candidates.enumerated() where candidate.verdict == .needsModel {
            guard let likely = answers[candidate.action.id] else { continue }
            new.candidates[index].verdict = likely >= Self.sure ? .fits : .doesNotFit
            new.candidates[index].isSpecific = true
        }
        new.suggestion = SuggestRanker.suggestion(from: new.candidates, in: context)
        return new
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
    /// The "Recommended" button itself.
    var isSuggestGroup: Bool { id == SuggestRing.groupID }
}
