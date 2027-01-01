import Foundation

/// What is known of earlier popups: how often an action was recommended, and
/// how often it was then used. It decides one thing, whether the recommendations
/// open by themselves, and never WHAT is recommended. Never the text.
struct SuggestHabits: Equatable {
    struct Use: Equatable {
        let actionID: String
        let date: Date
    }
    var uses: [Use] = []
    /// Popups by sort of text, clicked or not, since `popupsSince`; and, under
    /// `recommending(_:)`, those in which an action was recommended.
    var popups: [String: Int] = [:]
    var popupsSince: Date?

    /// The name such popups are counted by, next to the sorts of text.
    static func recommending(_ actionID: String) -> String { "fits:" + actionID }
}

/// An action that could be recommended, and what its condition says.
struct SuggestCandidate: Equatable {
    let action: PopBarActionConfig
    var verdict: SuggestVerdict
    /// The condition is about a particular sort of text (a sum, Japanese), not
    /// something half of all selections are.
    var isSpecific = false
    /// One of QDuo's own that is not in the user's list.
    var isOffered = false
    /// What was recognised, and by what.
    var reason: String?
}

/// What to recommend for one selection.
struct Suggestion: Equatable {
    /// At most three, in the order of the action list, so that the same action
    /// is always in about the same place.
    var actions: [PopBarActionConfig] = []
    /// The first choice among them.
    var bestID: String?
    /// Sure enough to open by itself.
    var isClear = false
}

/// Picks and orders the recommendations. Pure: the same input, the same answer.
///
///     an action without a condition        → is not recommended
///     its condition does not hold          → is not recommended
///     more than three hold                 → the user's own before QDuo's, a
///         narrow condition before one most texts meet, then the order of the list
///
/// What the user did before is not asked. Replaying 1021 runs of one user, habit
/// alone recommended an action 41 times and was right 5 times; what it could
/// have found (English → Translate, a path → Finder) a condition says already.
enum SuggestRanker {

    static let limit = 3
    /// How often an action must have been recommended before the click rate says
    /// anything, and the rate from which opening by itself is welcome. About 3%
    /// of all popups are clicked.
    static let popupsToJudge = 40
    static let welcomeRate = 0.06

    struct Context: Equatable {
        /// For the log only.
        var textClass: String
        var habits = SuggestHabits()
    }

    static func suggestion(from candidates: [SuggestCandidate], in context: Context) -> Suggestion {
        let fitting = candidates.indices.filter { candidates[$0].verdict == .fits }
        // Two of one name are the same thing to who reads them: the one that
        // needs no model stays, then the one that comes first.
        func cost(_ index: Int) -> [Int] { [candidates[index].action.kind == .ai ? 1 : 0, index] }
        func name(_ index: Int) -> String { candidates[index].action.title.lowercased() }
        let single = fitting.filter { one in
            !fitting.contains { name($0) == name(one) && cost($0).lexicographicallyPrecedes(cost(one)) }
        }
        func order(_ index: Int) -> [Int] { [candidates[index].isOffered ? 1 : 0, candidates[index].isSpecific ? 0 : 1, index] }
        let best = single.sorted { order($0).lexicographicallyPrecedes(order($1)) }.prefix(limit)
        guard let first = best.first else { return Suggestion() }
        let chosen = best.sorted().map { candidates[$0] }
        return Suggestion(actions: chosen.map { candidate in
                              var action = candidate.action
                              action.isSuggested = true
                              action.suggestReason = candidate.reason
                              return action
                          },
                          bestID: candidates[first].action.id,
                          isClear: isWelcome(chosen, in: context))
    }

    /// Whether to open without being pointed at: one of them is made for this
    /// sort of text, and it is clicked when it is offered.
    private static func isWelcome(_ chosen: [SuggestCandidate], in context: Context) -> Bool {
        chosen.contains { candidate in
            guard candidate.isSpecific else { return false }
            let id = candidate.action.id
            // By the action, not by the sort of text: spaces around a sentence are
            // rare, sentences are not.
            let popups = context.habits.popups[SuggestHabits.recommending(id)] ?? 0
            guard popups >= popupsToJudge, let since = context.habits.popupsSince else { return true }
            let clicks = context.habits.uses.filter { $0.actionID == id && $0.date >= since }.count
            return Double(clicks) / Double(popups) >= welcomeRate
        }
    }
}
