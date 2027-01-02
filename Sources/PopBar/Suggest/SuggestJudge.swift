import Foundation
import PluginModel
import Conditions

/// What an action's `suggest` says about one selection.
enum SuggestVerdict: Equatable {
    /// The rule holds: this action is made for this text.
    case fits
    case doesNotFit
    /// The rule could not be worked out in time. Not recommended: showing an
    /// action that may not fit is the noise this must not make. (`when` does the
    /// opposite, since hiding an action looks broken.)
    case cannotTell
    /// Says nothing about the text: habits decide.
    case general
    case never
    /// Only a sentence, no rule: a decision model has to be asked.
    case needsModel
}

enum SuggestJudge {

    /// `taken`: the part of the selection the action works on (`BuiltinSuggest.takes`).
    static func verdict(_ setting: SuggestSetting, taking taken: TakenPart? = nil, facts: AppSelectionFacts, evaluator: ConditionEvaluator,
                        deadline: TimeInterval) -> SuggestVerdict {
        switch setting {
        case .general: return .general
        case .never: return .never
        case .fits(let suggest):
            guard let rule = suggest.rule else { return .needsModel }
            guard let condition = parsed(rule) else { return .cannotTell }
            switch facts.answer(taking: taken, { evaluator.evaluate(condition, facts: $0, js: nil, deadline: deadline) }) {
            case .yes: return .fits
            case .no: return .doesNotFit
            case .unknown: return .cannotTell
            }
        }
    }

    /// Plugin functions are not run here: a rule is judged for every popup,
    /// and a sandboxed process per action would be felt.
    static func parsed(_ rule: JSONValue) -> Condition? {
        ConditionParser(allowJS: false).parse(rule.plugin, path: "rule").0
    }

    /// What is wrong with a rule, in words; empty when nothing is.
    static func problems(_ rule: JSONValue, allowJS: Bool = false, path: String = "rule") -> [String] {
        ConditionParser(allowJS: allowJS).parse(rule.plugin, path: path).1
            .filter { $0.severity == .error }
            .map { "\($0.path): \($0.code.text($0.arguments))" }
    }

    // MARK: - Trying it out

    /// One test of a rule and what it says, for the editor's test field.
    struct Step: Equatable {
        /// The test in words.
        let words: String
        let answer: Tri
    }

    /// Every test in the rule by itself: why the rule says what it says.
    static func steps(_ rule: JSONValue, facts: SelectionFacts, evaluator: ConditionEvaluator,
                      deadline: TimeInterval) -> [Step] {
        leaves(of: rule).map { leaf in
            let answer = parsed(leaf).map { evaluator.evaluate($0, facts: facts, js: nil, deadline: deadline) }
            return Step(words: WhenWording.describe(leaf), answer: answer ?? .unknown(.unavailable))
        }
    }

    /// The rule's tests, one per line: several keys in an object are several
    /// tests. What is inside `any` and `not` stays together, as one line.
    static func leaves(of rule: JSONValue) -> [JSONValue] {
        switch rule {
        case .array(let items):
            return items.flatMap(leaves)
        case .object(let tests):
            return tests.keys.sorted().flatMap { key -> [JSONValue] in
                key == "all" ? leaves(of: tests[key]!) : [.object([key: tests[key]!])]
            }
        default:
            return [rule]
        }
    }
}
