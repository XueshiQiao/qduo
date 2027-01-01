import Foundation

/// "You used this 85 times last month and it is inside a group": an action that
/// belongs on the first ring. Shown on the Actions page, never done by itself.
///
/// Recommending and this must not be mixed up: a favourite left in a group would
/// be recommended all day, and the recommendation would get the credit for what
/// one drag does better.
struct TidyHint: Identifiable, Equatable {
    let id: String
    let title: String
    let count: Int
    let groupTitle: String
    /// On a ring that is full already: the least used action there, to change
    /// places with. Nil = there is room.
    var swapID: String?
    var swapTitle = ""
    var swapCount = 0

    static let days = 30
    /// Fewer uses than this in `days` say nothing.
    static let leastUses = 15
    /// From this many on, one more makes every slice of the ring harder to hit.
    static let fullRing = 8
    static let most = 2

    static func find(in actions: [PopBarActionConfig], counts: [String: Int], dismissed: Set<String>) -> [TidyHint] {
        // What could move away: not a group, and not one that only looks unused
        // because its runs are not recorded.
        var candidates = actions.filter { !$0.isGroup && ![.pause, .settings, .inspect, .copy].contains($0.kind) }
            .map { (action: $0, count: counts[$0.id] ?? 0) }
            .sorted { $0.count < $1.count }
        var hints: [TidyHint] = []
        let hidden = actions.flatMap { group in group.children.map { (group: group, action: $0, count: counts[$0.id] ?? 0) } }
            .filter { $0.count >= leastUses && !dismissed.contains($0.action.id) }
            .sorted { $0.count > $1.count }
        for entry in hidden where hints.count < most {
            var hint = TidyHint(id: entry.action.id, title: entry.action.title, count: entry.count, groupTitle: entry.group.title)
            if actions.count + hints.count >= fullRing {
                // Worth changing places only when the difference is plain.
                guard let least = candidates.first, least.count * 3 <= entry.count else { continue }
                candidates.removeFirst()
                hint.swapID = least.action.id
                hint.swapTitle = least.action.title
                hint.swapCount = least.count
            }
            hints.append(hint)
        }
        return hints
    }

    /// The list with the hint followed; nil when it no longer applies.
    func applied(to actions: [PopBarActionConfig]) -> [PopBarActionConfig]? {
        guard let groupID = ActionTree.parentGroupID(of: id, in: actions) else { return nil }
        guard let swapID else { return ActionTree.move(id, to: .topBefore(groupID), in: actions) }
        // Each takes the other's place.
        guard let group = ActionTree.action(id: groupID, in: actions),
              let index = group.children.firstIndex(where: { $0.id == id }) else { return nil }
        let next = index + 1 < group.children.count ? group.children[index + 1].id : nil
        return ActionTree.move(id, to: .topBefore(swapID), in: actions)
            .flatMap { ActionTree.move(swapID, to: .insideBefore(groupID: groupID, childID: next), in: $0) }
    }
}
