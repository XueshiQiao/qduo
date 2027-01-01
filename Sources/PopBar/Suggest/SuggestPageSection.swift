import SwiftUI

/// The Actions page's part about recommendations: how many actions have a
/// condition, the way in to the overview, and whether new ones are written by
/// themselves.
struct SuggestPageSection: View {

    @ObservedObject var actions: ActionStore
    @ObservedObject var llm: LLMService
    @ObservedObject private var service = SuggestService.shared
    @ObservedObject private var plugins = PluginRuntime.shared.model
    @ObservedObject private var engine = SuggestEngine.shared
    @State private var showsOverview = false
    @State private var keyDraft = ""
    /// What a trial question to Jev came back with.
    @State private var jevCheck: String?

    var body: some View {
        let rows = SuggestOverview.rows(actions.actions, manifests: plugins.manifestsByID, languages: PluginLanguage.preferred,
                                        isMissing: service.needsWriting)
        let missing = rows.filter { $0.section == .missing }
        Section {
            Toggle(isOn: setting(\.isOn)) {
                VStack(alignment: .leading, spacing: 2) {
                    iconLabel("sparkles", .purple, L("suggest.page.enabled"))
                    Text(L("suggest.page.enabled.detail")).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if SuggestPreferences.isOn {
                Picker(selection: setting(\.isLast)) {
                    Text(L("suggest.page.position.first")).tag(false)
                    Text(L("suggest.page.position.last")).tag(true)
                } label: {
                    iconLabel("arrow.left.and.right", .purple, L("suggest.page.position"))
                }
                Toggle(isOn: setting(\.offersNext)) {
                    VStack(alignment: .leading, spacing: 2) {
                        iconLabel("arrow.turn.down.right", .purple, L("suggest.page.next"))
                        Text(L("suggest.page.next.detail")).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Toggle(isOn: setting(\.offersOthers)) { iconLabel("plus.circle", .purple, L("suggest.page.offerOthers")) }
                jev
            }
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    iconLabel("list.bullet.rectangle", .purple, L("suggest.page.overview"))
                    Text(summary(rows)).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if service.isWriting { ProgressView().controlSize(.small) }
                Button(L("suggest.page.show")) { showsOverview = true }
            }
            if !missing.isEmpty, !service.isWriting {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(format: L("suggest.page.waiting"), missing.count))
                        Text(names(missing)).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if llm.defaultConfig() == nil {
                            Text(L("suggest.page.needsModel")).font(.caption).foregroundStyle(.orange)
                        }
                    }
                    Spacer()
                    // Opens the overview, where the writing can be watched.
                    Button(L("suggest.page.writeAll")) {
                        service.write(missing.map(\.action), store: actions, llm: llm)
                        showsOverview = true
                    }
                    .disabled(llm.defaultConfig() == nil)
                }
            }
            Toggle(isOn: Binding(get: { service.writesBySelf }, set: { service.writesBySelf = $0 })) {
                iconLabel("wand.and.stars", .purple, L("suggest.page.autoWrite"))
            }
        } header: {
            Text(L("suggest.page.header"))
        } footer: {
            Text(L("suggest.page.footer")).fixedSize(horizontal: false, vertical: true)
        }
        .sheet(isPresented: $showsOverview) {
            SuggestOverviewView(actions: actions, llm: llm, onClose: { showsOverview = false })
        }
    }

    @ViewBuilder
    private var jev: some View {
        Toggle(isOn: setting(\.asksJev)) {
            VStack(alignment: .leading, spacing: 2) {
                iconLabel("brain", .purple, L("suggest.jev.title"))
                Text(L("suggest.jev.detail")).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        if SuggestPreferences.asksJev {
            HStack {
                SecureField("", text: $keyDraft, prompt: Text(L(engine.jevKey.isEmpty ? "suggest.jev.key" : "suggest.jev.keySaved")))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                Button(L("suggest.jev.save")) { engine.saveKey(keyDraft); keyDraft = ""; jevCheck = nil }
                    .disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                Button(L("suggest.jev.check"), action: checkJev).disabled(engine.jevKey.isEmpty)
            }
            if let jevCheck { Text(jevCheck).font(.caption).foregroundStyle(.secondary) }
        }
    }

    /// Asks about a made-up text, never a selection.
    private func checkJev() {
        jevCheck = L("suggest.jev.checking")
        let key = engine.jevKey
        Task { @MainActor in
            let started = Date()
            do {
                _ = try await JevClient.shared.ask("serendipity \(Int.random(in: 1...9999))", conditions: ["a": "an English word"], key: key)
                jevCheck = String(format: L("suggest.jev.works"), Int(Date().timeIntervalSince(started) * 1000))
            } catch {
                jevCheck = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    private func setting(_ path: ReferenceWritableKeyPath<Settings, Bool>) -> Binding<Bool> {
        Binding(get: { Settings.shared[keyPath: path] }, set: { Settings.shared[keyPath: path] = $0; engine.objectWillChange.send() })
    }

    /// `SuggestPreferences` is static; a key path needs something to hang on.
    private final class Settings {
        static let shared = Settings()
        var isOn: Bool { get { SuggestPreferences.isOn } set { SuggestPreferences.isOn = newValue } }
        var isLast: Bool { get { SuggestPreferences.isLast } set { SuggestPreferences.isLast = newValue } }
        var offersOthers: Bool { get { SuggestPreferences.offersOthers } set { SuggestPreferences.offersOthers = newValue } }
        var offersNext: Bool { get { SuggestPreferences.offersNext } set { SuggestPreferences.offersNext = newValue } }
        var asksJev: Bool { get { SuggestPreferences.asksJev } set { SuggestPreferences.asksJev = newValue } }
    }

    /// "AI 写的 13 个，QDuo 自带的 9 个，通用的 6 个": only what there is.
    private func summary(_ rows: [SuggestOverview.Row]) -> String {
        [SuggestOverview.Section.ai, .user, .builtin, .noRule, .general].compactMap { section in
            let count = rows.filter { $0.section == section }.count
            return count == 0 ? nil : String(format: L("suggest.overview.\(section.rawValue)"), count)
        }.joined(separator: L("when.list"))
    }

    private func names(_ rows: [SuggestOverview.Row]) -> String {
        let shown = rows.prefix(8).map(\.action.title).joined(separator: L("when.list"))
        return rows.count > 8 ? shown + "…" : shown
    }
}
