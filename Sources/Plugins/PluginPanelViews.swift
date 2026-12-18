import SwiftUI
import AppKit

/// A button a plugin put under its result (`qduo.ui.addButton`). Clicking it
/// starts a NEW call of the plugin's action with the button's data.
struct PluginPanelButton: Identifiable {
    let id = UUID()
    let title: String
    let run: () -> Void
}

/// A question a plugin asked in the panel (`qduo.ui.choose` / `qduo.ui.input`).
/// Answered exactly once: by the user, or as cancelled when the panel goes.
final class PluginPrompt: Identifiable {
    enum Kind {
        case choose(title: String?, items: [(title: String, subtitle: String?)], multiple: Bool)
        case input(title: String?, placeholder: String?, multiline: Bool)
    }
    let id = UUID()
    let kind: Kind
    private var choose: (([Int]) -> Void)?
    private var input: ((String) -> Void)?
    private var cancel: (() -> Void)?

    init(kind: Kind, choose: (([Int]) -> Void)? = nil, input: ((String) -> Void)? = nil, cancel: @escaping () -> Void) {
        self.kind = kind
        self.choose = choose
        self.input = input
        self.cancel = cancel
    }

    private func done() { choose = nil; input = nil; cancel = nil }
    func answer(_ indexes: [Int]) { choose?(indexes); done() }
    func answer(_ text: String) { input?(text); done() }
    func dismiss() { cancel?(); done() }
    /// Ends it with another answer than "cancelled" (the panel was already gone).
    func dismissWith(_ answer: () -> Void) { done(); answer() }
}

/// The list or the text field of a `PluginPrompt`, under the result's toolbar.
struct PluginPromptView: View {
    let prompt: PluginPrompt
    let width: CGFloat
    let onDone: () -> Void
    @State private var picked: Set<Int> = []
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch prompt.kind {
            case .choose(let title, let items, let multiple):
                if let title { Text(title).font(.system(size: 12, weight: .semibold)) }
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                            Button {
                                if multiple {
                                    if picked.contains(index) { picked.remove(index) } else { picked.insert(index) }
                                } else {
                                    prompt.answer([index])
                                    onDone()
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    if multiple { Image(systemName: picked.contains(index) ? "checkmark.square.fill" : "square") }
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(item.title).font(.system(size: 12))
                                        if let subtitle = item.subtitle {
                                            Text(subtitle).font(.system(size: 10)).foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                                .padding(.vertical, 3)
                                .padding(.horizontal, 6)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 180)
                HStack {
                    Spacer()
                    Button(L("plugins.prompt.cancel")) { prompt.dismiss(); onDone() }
                    if multiple {
                        Button(L("plugins.prompt.done")) { prompt.answer(picked.sorted()); onDone() }
                            .keyboardShortcut(.defaultAction)
                    }
                }
                .controlSize(.small)
            case .input(let title, let placeholder, let multiline):
                if let title { Text(title).font(.system(size: 12, weight: .semibold)) }
                if multiline {
                    TextEditor(text: $text)
                        .font(.system(size: 12))
                        .frame(height: 70)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.3)))
                } else {
                    TextField(placeholder ?? "", text: $text)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { prompt.answer(text); onDone() }
                }
                HStack {
                    Spacer()
                    Button(L("plugins.prompt.cancel")) { prompt.dismiss(); onDone() }
                    Button(L("plugins.prompt.ok")) { prompt.answer(text); onDone() }
                        .keyboardShortcut(.defaultAction)
                }
                .controlSize(.small)
            }
        }
        .frame(width: width, alignment: .leading)
    }
}

/// The buttons a plugin added under its result.
struct PluginButtonsRow: View {
    let buttons: [PluginPanelButton]
    var body: some View {
        HStack(spacing: 6) {
            ForEach(buttons) { button in
                Button(button.title, action: button.run).controlSize(.small)
            }
            Spacer(minLength: 0)
        }
    }
}
