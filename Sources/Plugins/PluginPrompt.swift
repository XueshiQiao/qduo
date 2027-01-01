import Foundation

/// A question a plugin asked in the panel (`qduo.ui.choose` / `qduo.ui.input`).
/// Answered exactly once: by the user, or as cancelled when the panel goes.
final class PluginPrompt: Identifiable {
    enum Kind {
        case choose(title: String?, items: [(title: String, subtitle: String?)], multiple: Bool)
        case input(title: String?, placeholder: String?, multiline: Bool)
    }
    let id = UUID()
    let kind: Kind
    /// What is typed so far. Here and not in the view, because whether there is
    /// any decides if a click elsewhere may close the window.
    var typedText = ""
    private var choose: (([Int]) -> Void)?
    private var input: ((String) -> Void)?
    private var cancel: (() -> Void)?

    init(kind: Kind, choose: (([Int]) -> Void)? = nil, input: ((String) -> Void)? = nil, cancel: @escaping () -> Void) {
        self.kind = kind
        self.choose = choose
        self.input = input
        self.cancel = cancel
    }

    /// It is answered by typing, so its window needs the keyboard.
    var asksForText: Bool {
        if case .input = kind { return true }
        return false
    }

    /// Words that closing the window would lose.
    var holdsTypedText: Bool {
        asksForText && !typedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func done() { choose = nil; input = nil; cancel = nil }
    func answer(_ indexes: [Int]) { choose?(indexes); done() }
    func answer(_ text: String) { input?(text); done() }
    func dismiss() { cancel?(); done() }
    /// Ends it with another answer than "cancelled" (the panel was already gone).
    func dismissWith(_ answer: () -> Void) { done(); answer() }
}
