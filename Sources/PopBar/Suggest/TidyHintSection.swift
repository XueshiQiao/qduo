import SwiftUI

/// The hints at the top of the Actions page; nothing when there are none.
struct TidyHintSection: View {

    @ObservedObject var actions: ActionStore
    @State private var counts: [String: Int] = [:]
    @State private var dismissed = Set(UserDefaults.standard.stringArray(forKey: Self.dismissedKey) ?? [])

    private static let dismissedKey = "suggest.dismissedTidyHints"

    var body: some View {
        let hints = TidyHint.find(in: actions.actions, counts: counts, dismissed: dismissed)
        Group {
            if !hints.isEmpty {
                Section(L("tidy.header")) {
                    ForEach(hints) { hint in row(hint) }
                }
            }
        }
        .task { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .historyDidChange)) { _ in Task { await load() } }
    }

    private func load() async {
        guard HistoryPreferences.enabled else { counts = [:]; return }
        counts = await HistoryStore.shared.actionCounts(since: Date().addingTimeInterval(-Double(TidyHint.days) * 86_400))
    }

    private func row(_ hint: TidyHint) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(String(format: L("tidy.used"), hint.title, TidyHint.days, hint.count, hint.groupTitle))
                if hint.swapID != nil {
                    Text(String(format: L("tidy.swap.detail"), hint.swapTitle, hint.swapCount))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button(L(hint.swapID == nil ? "tidy.move" : "tidy.swap")) { actions.follow(hint) }
            Button(L("tidy.no")) {
                dismissed.insert(hint.id)
                UserDefaults.standard.set(Array(dismissed), forKey: Self.dismissedKey)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
        }
    }
}
