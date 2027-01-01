import Foundation

/// What this person did before, as far as recommending needs to know it: which
/// action, on what sort of text, in which app. Never the text.
struct SuggestHabits: Equatable {
    struct Use: Equatable {
        let actionID: String
        let textClass: String
        let app: String?
        let date: Date
        /// Picked out of the recommendations. Counts half: what is offered gets
        /// clicked more, and would otherwise recommend itself for ever.
        var wasSuggested = false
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
    /// What was recognised, and by what. Nil: only the user's habit speaks for it.
    var reason: String?
}

/// What to recommend for one selection.
struct Suggestion: Equatable {
    /// At most three, in the order of the action list, so that the same action
    /// is always in about the same place.
    var actions: [PopBarActionConfig] = []
    /// The likeliest of them.
    var bestID: String?
    /// Sure enough to open by itself.
    var isClear = false
}

/// Picks and orders the recommendations. Pure: the same input, the same answer.
enum SuggestRanker {

    static let limit = 3
    /// How long until a use counts half.
    static let halfLife: TimeInterval = 21 * 86_400
    /// What a condition that holds is worth next to habit.
    static let fitBonus = 0.3
    /// An action of QDuo's own that the user never added comes after his own.
    static let offeredBonus = 0.15
    /// A general action is recommended on habit alone: at least this share of
    /// the clicks on such texts, and about this many of them.
    static let generalShare = 0.15
    static let generalUses = 2.0
    /// A condition that holds for very many texts ("it is Chinese") says little:
    /// it needs some habit too, only less of one.
    static let broadShare = 0.08
    static let broadUses = 1.0
    static let broadBonus = 0.1
    /// How often an action must have been recommended before the click rate says
    /// anything, and the rate from which opening by itself is welcome. About 3%
    /// of all popups are clicked.
    static let popupsToJudge = 40
    static let welcomeRate = 0.06

    struct Context: Equatable {
        var textClass: String
        var app: String?
        var habits = SuggestHabits()
        var now = Date()
    }

    static func suggestion(from candidates: [SuggestCandidate], in context: Context) -> Suggestion {
        let (uses, total) = weights(in: context)
        let scored = candidates.enumerated().compactMap { index, candidate -> (index: Int, score: Double)? in
            let own = uses[candidate.action.id] ?? 0
            // The five keep two clicks from looking like a habit.
            let share = own / (total + 5)
            switch candidate.verdict {
            case .fits where !candidate.isSpecific && candidate.isOffered:
                return nil   // no habit can speak for what one does not have
            case .fits where !candidate.isSpecific:
                return share >= broadShare && own >= broadUses ? (index, share + broadBonus) : nil
            case .fits:
                return (index, share + (candidate.isOffered ? offeredBonus : fitBonus))
            case .general:
                return share >= generalShare && own >= generalUses ? (index, share) : nil
            case .doesNotFit, .cannotTell, .never, .needsModel:
                return nil
            }
        }
        // Two of one name are the same thing to who reads them: the one that
        // needs no model stays, then the one that comes first.
        func rank(_ index: Int) -> (Int, Int) { (candidates[index].action.kind == .ai ? 1 : 0, index) }
        func name(_ index: Int) -> String { candidates[index].action.title.lowercased() }
        let single = scored.filter { one in !scored.contains { name($0.index) == name(one.index) && rank($0.index) < rank(one.index) } }
        // Equal scores keep the order of the list.
        let best = single.sorted { $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score }.prefix(limit)
        guard let first = best.first else { return Suggestion() }
        let chosen = best.map(\.index).sorted().map { candidates[$0] }
        return Suggestion(actions: chosen.map { candidate in
                              var action = candidate.action
                              action.isSuggested = true
                              action.suggestReason = candidate.reason ?? L("suggest.why.habit")
                              return action
                          },
                          bestID: candidates[first.index].action.id,
                          isClear: isWelcome(chosen, in: context))
    }

    /// Whether to open without being pointed at: one of them is made for this
    /// sort of text, and it is clicked when it is offered.
    private static func isWelcome(_ chosen: [SuggestCandidate], in context: Context) -> Bool {
        chosen.contains { candidate in
            guard candidate.verdict == .fits, candidate.isSpecific else { return false }
            let id = candidate.action.id
            // By the action, not by the sort of text: spaces around a sentence are
            // rare, sentences are not.
            let popups = context.habits.popups[SuggestHabits.recommending(id)] ?? 0
            guard popups >= popupsToJudge, let since = context.habits.popupsSince else { return true }
            let clicks = context.habits.uses.filter { $0.actionID == id && $0.date >= since }.count
            return Double(clicks) / Double(popups) >= welcomeRate
        }
    }

    /// How much each action was used on texts of this sort; newer uses and ones
    /// in the same app count more.
    private static func weights(in context: Context) -> (byAction: [String: Double], total: Double) {
        var byAction: [String: Double] = [:]
        var total = 0.0
        for use in context.habits.uses where use.textClass == context.textClass {
            let age = max(context.now.timeIntervalSince(use.date), 0)
            var weight = pow(0.5, age / halfLife)
            if use.app != context.app { weight *= 0.5 }
            if use.wasSuggested { weight *= 0.5 }
            byAction[use.actionID, default: 0] += weight
            total += weight
        }
        return (byAction, total)
    }
}
