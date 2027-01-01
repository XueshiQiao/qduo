import Foundation

/// What can be done with a result: it is shown, and it is the input of another
/// action at the same time (issue #42).
///
///     an action made text, and the panel shows it:
///         the text is taken as if it had been selected, and the same conditions
///         say which actions suit it → at most three, under the result
///         several addresses or paths → one of them at a time
///     one is clicked:
///         it runs on that text; its result takes the panel, and Back returns
///
/// Nothing runs by itself, so it cannot go round in circles.
struct NextOffer: Equatable {
    /// The text the next action gets.
    var input: String
    /// Several addresses or paths, one of which is `input`; empty otherwise.
    var choices: [String] = []
    var suggested: [PopBarActionConfig] = []
    /// Everything, as it is on the ring: single actions and groups.
    var all: [PopBarActionConfig] = []
    var showsAll = false
    /// The group of `all` whose actions are shown.
    var openGroupID: String?

    var choiceIndex: Int { choices.firstIndex(of: input) ?? 0 }

    /// What the open group holds; itself first, when a click on it does something.
    var openActions: [PopBarActionConfig] {
        guard let group = all.first(where: { $0.id == openGroupID }) else { return [] }
        var own = group
        own.children = []
        return (group.kind == .group ? [] : [own]) + group.children
    }
}

enum NextSteps {

    /// The lines of a result that is nothing but addresses or paths, when there
    /// are several: which one is meant is the user's to say.
    static func choices(in text: String) -> [String] {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard (2...50).contains(lines.count), lines.allSatisfy({ isPath($0) || isAddress($0) }) else { return [] }
        return lines
    }

    private static func isPath(_ line: String) -> Bool { line.hasPrefix("/") || line.hasPrefix("~/") }
    private static func isAddress(_ line: String) -> Bool { line.contains("://") && URLTemplate.webAddress(in: line) != nil }

    /// The actions that mean something for a result, groups kept. Not those that
    /// have nothing to do with a text, and not a key press, which goes to the
    /// app with the selection.
    static func usable(_ actions: [PopBarActionConfig]) -> [PopBarActionConfig] {
        actions.compactMap { action in
            guard !action.isSuggestGroup else { return nil }
            guard !action.children.isEmpty else { return isUsable(action) ? action : nil }
            var kept = action
            kept.children = action.children.filter(isUsable)
            return kept.children.isEmpty && !isUsable(kept) ? nil : kept
        }
    }

    private static func isUsable(_ action: PopBarActionConfig) -> Bool {
        !action.isUnsupported && ![.group, .pause, .settings, .inspect, .keystroke].contains(action.kind)
    }

    /// Recommendations that came later go behind the ones in sight.
    static func adding(_ later: [PopBarActionConfig], to shown: [PopBarActionConfig]) -> [PopBarActionConfig] {
        Array((shown + later.filter { new in !shown.contains { $0.id == new.id } }).prefix(SuggestRanker.limit))
    }
}
