import SwiftUI

/// The Actions page's part about recommendations: whether conditions are
/// written by themselves, and writing the ones existing actions lack.
struct SuggestPageSection: View {

    @ObservedObject var actions: ActionStore
    @ObservedObject var llm: LLMService
    @ObservedObject private var service = SuggestService.shared

    var body: some View {
        let waiting = service.waiting(in: actions.actions).count
        Section {
            Toggle(isOn: Binding(get: { service.writesBySelf }, set: { service.writesBySelf = $0 })) {
                iconLabel("sparkles", .purple, L("suggest.page.autoWrite"))
            }
            if let progress = service.progress, progress.isRunning {
                HStack {
                    ProgressView(value: Double(progress.done), total: Double(progress.total))
                    Text(String(format: L("suggest.page.progress"), min(progress.done + 1, progress.total), progress.total))
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    Button(L("suggest.page.stop")) { service.stop() }
                }
            } else {
                if let progress = service.progress, progress.total > 0 { outcome(progress) }
                if waiting > 0 {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(format: L("suggest.page.waiting"), waiting))
                            if llm.defaultConfig() == nil {
                                Text(L("suggest.page.needsModel")).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button(L("suggest.page.writeAll")) { service.writeAll(store: actions, llm: llm) }
                            .disabled(llm.defaultConfig() == nil)
                    }
                }
            }
        } header: {
            Text(L("suggest.page.header"))
        } footer: {
            Text(L("suggest.page.footer")).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func outcome(_ progress: SuggestService.Progress) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(String(format: L("suggest.page.done"), progress.written, progress.general))
            if progress.failed > 0 {
                Text(String(format: L("suggest.page.failed"), progress.failed, progress.problem ?? ""))
                    .foregroundStyle(.orange)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}
