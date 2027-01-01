import SwiftUI

/// Settings › Recommended Actions: what the popup shows, Jev, and the
/// conditions. Two captions: what this is, which the name alone did not tell
/// (user 2027-01-01), and what is sent to Jev.
struct SuggestPage: View {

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
        let rows = SuggestOverview.rows(actions.actions, manifests: plugins.manifestsByID, languages: UserLanguages.preferred,
                                        isMissing: service.needsWriting)
        let missing = rows.filter { $0.section == .missing }
        Form {
            popup
            if SuggestPreferences.isOn { Section { jev } header: { Text("Jev") } }
            conditions(missing: missing)
        }
        .formStyle(.grouped)
        .navigationTitle(L("page.suggest"))
        .sheet(isPresented: $showsOverview) {
            SuggestOverviewView(actions: actions, llm: llm, onClose: { showsOverview = false })
        }
    }

    /// What the popup shows.
    private var popup: some View {
        Section {
            Toggle(isOn: setting(\.isOn)) {
                featureLabel("sparkles", .purple, L("suggest.page.enabled"), L("suggest.page.enabled.detail"))
            }
            if SuggestPreferences.isOn {
                Picker(selection: setting(\.isLast)) {
                    Text(L("suggest.page.position.first")).tag(false)
                    Text(L("suggest.page.position.last")).tag(true)
                } label: {
                    iconLabel("arrow.left.and.right", .purple, L("suggest.page.position"))
                }
                Toggle(isOn: setting(\.offersOthers)) { iconLabel("plus.circle", .purple, L("suggest.page.offerOthers")) }
                Toggle(isOn: setting(\.offersNext)) {
                    iconLabel("arrow.turn.down.right", .purple, L("suggest.page.next"))
                }
            }
        }
    }

    /// What each action is recommended for, and who writes that.
    private func conditions(missing: [SuggestOverview.Row]) -> some View {
        Section {
            HStack {
                iconLabel("list.bullet.rectangle", .purple, L("suggest.page.overview"))
                Spacer()
                if service.isWriting { ProgressView().controlSize(.small) }
                Button(L("suggest.page.show")) { showsOverview = true }
            }
            if !missing.isEmpty, !service.isWriting {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(format: L("suggest.page.waiting"), missing.count))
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
            Text(L("suggest.mode"))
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

}
