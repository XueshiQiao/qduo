import SwiftUI
import AppKit

/// A button a plugin put under its result (`qduo.ui.addButton`). Clicking it
/// starts a NEW call of the plugin's action with the button's data.
struct PluginPanelButton: Identifiable {
    let id = UUID()
    let title: String
    let run: () -> Void
}

/// The list or the text field of a `PluginPrompt`, under the result's toolbar.
struct PluginPromptView: View {
    let prompt: PluginPrompt
    let width: CGFloat
    let onDone: () -> Void
    @State private var picked: Set<Int> = []

    private func sendText() { prompt.answer(prompt.typedText); onDone() }
    private func cancel() { prompt.dismiss(); onDone() }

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
                PromptTextBox(initialText: prompt.typedText, placeholder: placeholder ?? "", isMultiline: multiline,
                              onChange: { prompt.typedText = $0 }, onSend: sendText, onCancel: cancel)
                    .frame(height: multiline ? 76 : 28)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
                if !prompt.menus.isEmpty {
                    HStack(spacing: 12) {
                        ForEach(prompt.menus.indices, id: \.self) { PromptMenuPicker(prompt: prompt, index: $0) }
                        Spacer(minLength: 0)
                    }
                    .controlSize(.small)
                }
                HStack {
                    Text(L(multiline ? "plugins.prompt.keys.multiline" : "plugins.prompt.keys"))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                    Button(L("plugins.prompt.cancel"), action: cancel)
                    // No keyboard shortcut: the box answers Return itself, after
                    // the input method has had it.
                    Button(action: sendText) { Label(L("plugins.prompt.ok"), systemImage: "return").labelStyle(.titleAndIcon) }
                }
                .controlSize(.small)
            }
        }
        .frame(width: width, alignment: .leading)
    }
}

/// One menu of a `PluginPrompt`: its name, and the picked item to click on. The
/// second line of an item is only in the open menu, where there is room.
private struct PromptMenuPicker: View {
    let prompt: PluginPrompt
    let index: Int
    @State private var picked: Int

    init(prompt: PluginPrompt, index: Int) {
        self.prompt = prompt
        self.index = index
        _picked = State(initialValue: prompt.menus[index].picked)
    }

    var body: some View {
        let menu = prompt.menus[index]
        HStack(spacing: 4) {
            Text(menu.title).font(.system(size: 11)).foregroundStyle(.secondary)
            Menu {
                Picker(menu.title, selection: $picked) {
                    ForEach(menu.items.indices, id: \.self) { item in
                        Text(menu.items[item].title + (menu.items[item].subtitle.map { "  —  " + $0 } ?? "")).tag(item)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                Text(menu.items[picked].title).font(.system(size: 12))
            }
            .fixedSize()
            .accessibilityLabel(menu.title)
        }
        .onChange(of: picked) { prompt.menus[index].picked = $0 }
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
