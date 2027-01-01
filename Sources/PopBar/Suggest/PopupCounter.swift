import Foundation

/// Counts the popups, clicked or not, by sort of text and app. The history only
/// has the clicks, and "how often is this action right for this text" needs
/// both. On this Mac only, under the history's own switches, and no text.
enum PopupCounter {

    private static let queue = DispatchQueue(label: "qduo.popup-counter", qos: .utility)

    /// Main only (it reads the settings); the work is off it.
    static func count(text: String, origin: HistoryOrigin?) {
        guard let origin, HistoryPreferences.enabled, !HistoryPreferences.isExcluded(origin.appBundleID) else { return }
        let now = Date()
        queue.async {
            let facts = AppSelectionFacts(text: text, appBundleID: origin.appBundleID, linkHint: false)
            HistoryStore.shared.countPopup(textClass: TextClass.name(of: facts), appBundleID: origin.appBundleID, at: now)
        }
    }
}
