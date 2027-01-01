import Foundation

/// Counts the popups, clicked or not, by sort of text and app. The history only
/// has the clicks, and "how often is this action right for this text" needs
/// both. On this Mac only, under the history's own switches, and no text.
enum PopupCounter {

    private static let queue = DispatchQueue(label: "qduo.popup-counter", qos: .utility)

    /// Main only (it reads the settings); the work is off it.
    /// `recommended`: the actions recommended for it by their conditions.
    static func count(text: String, origin: HistoryOrigin?, recommended: [String] = []) {
        guard let origin, HistoryPreferences.enabled, !HistoryPreferences.isExcluded(origin.appBundleID) else { return }
        let now = Date()
        queue.async {
            let facts = AppSelectionFacts(text: text, appBundleID: origin.appBundleID, linkHint: false)
            HistoryStore.shared.countPopup(textClass: TextClass.name(of: facts), appBundleID: origin.appBundleID, at: now)
            for id in recommended { HistoryStore.shared.countPopup(textClass: SuggestHabits.recommending(id), appBundleID: nil, at: now) }
        }
    }

    /// Recommended a moment later, in a popup that is counted already.
    static func add(recommended: [String], origin: HistoryOrigin?) {
        guard let origin, !recommended.isEmpty, HistoryPreferences.enabled, !HistoryPreferences.isExcluded(origin.appBundleID) else { return }
        let now = Date()
        queue.async { for id in recommended { HistoryStore.shared.countPopup(textClass: SuggestHabits.recommending(id), appBundleID: nil, at: now) } }
    }
}
