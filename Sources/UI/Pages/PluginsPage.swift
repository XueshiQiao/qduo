import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PluginModel

/// Settings › Plugins (docs/plugin-system.html, section 13): what is installed,
/// its state, its switch, its settings and keys, its actions, its log;
/// installing from a file and uninstalling (both through the confirmation
/// window). Everything that touches files, the keychain or processes goes to
/// the plugin runtime's queue; this page only shows answers.
struct PluginsPage: View {
    @ObservedObject private var model = PluginRuntime.shared.model
    let actions: ActionStore
    /// What the last install or uninstall said.
    @State private var status: String?

    var body: some View {
        Form {
            Section {
                HStack {
                    Text(L("plugins.page.intro")).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    // Two ways in, both from a local path: install (QDuo keeps its
                    // own copy, checked and pinned), or development mode (QDuo
                    // runs the folder in place and reloads it on every save).
                    Menu(L("plugins.page.add")) {
                        Button(L("plugins.page.add.install")) { chooseAndInstall() }
                        Button(L("plugins.page.add.dev")) { chooseAndDevelop() }
                    }
                    .fixedSize()
                }
                if let status {
                    Text(status).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if model.plugins.isEmpty {
                Section {
                    Text(L("plugins.page.empty")).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(model.plugins) { plugin in
                PluginSection(plugin: plugin, actions: actions) { status = $0 }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(L("page.plugins"))
    }

    /// A plugin folder or a `.qduoplugin` file. QDuo copies it into its own
    /// plugins folder after the user confirms; the chosen original is not used
    /// again (moving or deleting it later changes nothing).
    private func chooseAndInstall() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        // `.folder` too: without it a folder can only be opened, never chosen.
        panel.allowedContentTypes = [.folder, UTType(filenameExtension: "qduoplugin"), .zip].compactMap { $0 }
        panel.message = L("plugins.page.chooseMessage")
        panel.prompt = L("plugins.page.add.install.prompt")
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            status = nil
            PluginRuntime.shared.install(path: url.path) { result in status = Self.words(result) }
        }
    }

    /// A plugin folder used in place (development mode): confirmed once, then
    /// loaded from there without copying, and reloaded when its files change.
    private func chooseAndDevelop() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = L("plugins.page.chooseDevMessage")
        panel.prompt = L("plugins.page.add.dev.prompt")
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            status = nil
            PluginRuntime.shared.startDevelopment(folder: url.path) { result in status = Self.words(result) }
        }
    }

    static func words(_ result: AppReplyText) -> String? {
        switch result {
        case .done(let message): return message
        case .declined: return nil
        case .failed(let message): return message
        }
    }
}

/// One installed plugin.
private struct PluginSection: View {
    let plugin: PluginInfo
    let actions: ActionStore
    let report: (String?) -> Void

    private var manifest: PluginManifest? { plugin.manifest }
    private var isDevelopment: Bool { plugin.installed.mode == .development }

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { PluginSettings.current().enabled(plugin.id) }, set: setEnabled)) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(plugin.name).font(.headline)
                        Text(plugin.installed.version.description).foregroundStyle(.secondary)
                        if isDevelopment {
                            Text(L("plugins.page.development")).font(.caption.bold())
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(Capsule().fill(Color.orange.opacity(0.2)))
                        }
                        if manifest?.runtime.isProcess == true {
                            Text(L("plugins.page.process")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if let description = manifest?.description?.resolved(preferredLanguages: Locale.preferredLanguages) {
                        Text(description).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    stateLine
                }
            }
            if isDevelopment {
                LabeledContent(L("plugins.page.folder")) {
                    HStack {
                        Text(plugin.installed.location).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Button(L("plugins.page.showInFinder")) {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: plugin.installed.location)])
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
            if let manifest {
                ForEach(manifest.preferences, id: \.id) { preference in
                    PreferenceRow(plugin: plugin.id, preference: preference)
                }
                DisclosureGroup(L("plugins.page.permissions")) {
                    ForEach(PermissionWording.lines(for: plugin.installed.granted), id: \.self) {
                        Text("• " + $0).font(.callout)
                    }
                    if case .process(let command, _) = manifest.runtime {
                        Text(command.joined(separator: " ")).font(.system(.caption, design: .monospaced))
                    }
                }
                if !manifest.actions.isEmpty {
                    DisclosureGroup(L("plugins.page.actions")) {
                        ForEach(manifest.actions, id: \.id) { action in
                            HStack {
                                Text(action.title.resolved(preferredLanguages: Locale.preferredLanguages))
                                Spacer()
                                if onRing(action.id) {
                                    Text(L("plugins.page.onRing")).font(.caption).foregroundStyle(.secondary)
                                } else {
                                    Button(L("plugins.page.addToRing")) { addToRing(action) }
                                }
                            }
                        }
                    }
                }
            }
            HStack {
                Button(L("plugins.page.showLog")) { showLog() }
                Spacer()
                if isDevelopment {
                    // The folder is the author's: QDuo only stops using it.
                    Button(L("plugins.page.reload")) {
                        PluginRuntime.shared.restartDevelopment(id: plugin.id.rawValue) { report(PluginsPage.words($0)) }
                    }
                    Button(L("plugins.page.stopDev")) {
                        PluginRuntime.shared.stopDevelopment(id: plugin.id.rawValue) { report(PluginsPage.words($0)) }
                    }
                } else {
                    Button(L("plugins.page.uninstall"), role: .destructive) {
                        PluginRuntime.shared.uninstall(id: plugin.id.rawValue) { report(PluginsPage.words($0)) }
                    }
                }
            }
        }
    }

    @ViewBuilder private var stateLine: some View {
        switch plugin.state {
        case .ready:
            EmptyView()
        case .switchedOff:
            Text(L("plugins.state.off")).font(.caption).foregroundStyle(.secondary)
        case .crashedRepeatedly:
            HStack {
                Text(L("plugins.state.crashed")).font(.caption).foregroundStyle(.orange)
                Button(L("plugins.page.switchOnAgain")) { PluginRuntime.shared.switchOnAgain(plugin.id) }
                    .buttonStyle(.borderless).font(.caption)
            }
        case .needsConfirmation(let why), .filesChanged(let why):
            HStack {
                Text(String(format: L("plugins.state.needsConfirmation"), why)).font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Button(L("plugins.page.review")) { review() }.buttonStyle(.borderless).font(.caption)
            }
        case .toolMissing(let tool):
            Text(String(format: L("plugins.state.toolMissing"), tool)).font(.caption).foregroundStyle(.orange)
        case .failed(let why):
            Text(String(format: L("plugins.state.failed"), why)).font(.caption).foregroundStyle(.orange)
        case .needsNewerQDuo:
            Text(L("plugins.state.needsNewer")).font(.caption).foregroundStyle(.orange)
        }
    }

    private func setEnabled(_ on: Bool) {
        PluginSettings.write(plugin.id) { entry in
            if on { entry.removeValue(forKey: "enabled") } else { entry["enabled"] = .bool(false) }
        }
        PluginRuntime.shared.reload()
    }

    /// Asks again for a plugin whose manifest or files changed: development
    /// mode reloads the folder; an installed one is installed again from its
    /// own folder (staged, checked, confirmed).
    private func review() {
        let location = plugin.installed.location
        if isDevelopment {
            PluginRuntime.shared.startDevelopment(folder: location) { report(PluginsPage.words($0)) }
        } else {
            PluginRuntime.shared.install(path: location) { report(PluginsPage.words($0)) }
        }
    }

    private func onRing(_ action: String) -> Bool {
        PluginRuntime.actionIDs(using: plugin.id, in: actions.actions).contains { id in
            actions.action(id: id)?.pluginAction == action
        }
    }

    private func addToRing(_ action: PluginManifest.Action) {
        var config = PopBarActionConfig(title: action.title.resolved(preferredLanguages: Locale.preferredLanguages),
                                        iconSymbol: "puzzlepiece.extension", kind: .plugin)
        config.plugin = plugin.id.rawValue
        config.pluginAction = action.id
        actions.add(config)
    }

    private func showLog() {
        let url = PluginPaths.log(plugin.id)
        DispatchQueue.global(qos: .userInitiated).async {
            let exists = FileManager.default.fileExists(atPath: url.path)
            DispatchQueue.main.async {
                if exists {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } else {
                    report(L("plugins.page.noLog"))
                }
            }
        }
    }
}

/// One preference: written to the config (`plugins.<id>.preferences`), or for
/// a secret to the keychain, never to the config.
private struct PreferenceRow: View {
    let plugin: PluginID
    let preference: PluginManifest.Preference
    @State private var secretDraft = ""
    @State private var secretSaved: Bool?

    private var title: String { preference.title.resolved(preferredLanguages: Locale.preferredLanguages) }

    private var current: JSONValue? {
        PluginSettings.current().preferences(plugin)[preference.id] ?? preference.defaultValue.map(JSONValue.init)
    }

    var body: some View {
        Group {
            switch preference.kind {
            case .boolean:
                Toggle(title, isOn: Binding(get: { current?.boolValue ?? false }, set: { write(.bool($0)) }))
            case .choice:
                Picker(title, selection: Binding(get: { current?.stringValue ?? "" }, set: { write(.string($0)) })) {
                    ForEach(preference.choices, id: \.value) { choice in
                        Text(choice.title.resolved(preferredLanguages: Locale.preferredLanguages)).tag(choice.value)
                    }
                }
            case .number:
                TextField(title, text: Binding(get: { current?.stringValue ?? "" },
                                               set: { if let n = Double($0) { write(.number(n)) } }))
            case .string, .text:
                TextField(title, text: Binding(get: { current?.stringValue ?? "" }, set: { write(.string($0)) }),
                          axis: preference.kind == .text ? .vertical : .horizontal)
            case .secret:
                LabeledContent(title) {
                    HStack {
                        SecureField(secretSaved == true ? L("plugins.page.secretSaved") : L("plugins.page.secretEmpty"),
                                    text: $secretDraft)
                        Button(L("plugins.page.save")) { saveSecret() }.disabled(secretDraft.isEmpty)
                        if secretSaved == true {
                            Button(L("plugins.page.remove")) { removeSecret() }
                        }
                    }
                }
                .task { loadSecretState() }
            }
        }
        .help(preference.description?.resolved(preferredLanguages: Locale.preferredLanguages) ?? "")
    }

    private func write(_ value: JSONValue) {
        PluginSettings.write(plugin) { entry in
            var preferences = entry["preferences"]?.objectValue ?? [:]
            preferences[preference.id] = value
            entry["preferences"] = .object(preferences)
        }
        PluginRuntime.shared.reload()
    }

    private var keychain: KeychainStore { KeychainStore(service: PluginPaths.secretService(plugin)) }

    private func loadSecretState() {
        let keychain = self.keychain, id = preference.id
        DispatchQueue.global(qos: .userInitiated).async {
            let saved = keychain.get(id) != nil
            DispatchQueue.main.async { secretSaved = saved }
        }
    }

    private func saveSecret() {
        let keychain = self.keychain, id = preference.id, value = secretDraft
        secretDraft = ""
        DispatchQueue.global(qos: .userInitiated).async {
            let saved = (try? keychain.set(value, account: id)) != nil
            DispatchQueue.main.async { secretSaved = saved }
        }
    }

    private func removeSecret() {
        let keychain = self.keychain, id = preference.id
        DispatchQueue.global(qos: .userInitiated).async {
            keychain.remove(id)
            DispatchQueue.main.async { secretSaved = false }
        }
    }
}
