import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PluginModel

/// Settings › Plugins (docs/plugin-system.html, section 13): adding a plugin
/// from a local path (installed as QDuo's own copy, or used in place while it
/// is being written), and one card per plugin with its switch, settings,
/// actions (each with when it shows and a button to put it on the ring),
/// permissions, log and removal. Files, the keychain and processes are touched
/// on the plugin runtime's queue or a background queue; this page only shows
/// answers.
struct PluginsPage: View {
    @ObservedObject private var model = PluginRuntime.shared.model
    @ObservedObject var actions: ActionStore
    /// What the last install, removal or "add to the ring" said.
    @State private var status: PageStatus?

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    // Two ways in, both from a local path.
                    Menu(L("plugins.page.add")) {
                        Button(L("plugins.page.add.install")) { chooseAndInstall() }
                        Button(L("plugins.page.add.dev")) { chooseAndDevelop() }
                    }
                    .fixedSize()
                } label: {
                    featureLabel("puzzlepiece.extension.fill", .brown, L("plugins.page.header.add"), L("plugins.page.intro"))
                }
                if let status { status.view }
            } footer: {
                Text(L("plugins.page.footer.add"))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.plugins.isEmpty {
                Section {
                    Text(L("plugins.page.empty"))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(model.plugins) { plugin in
                PluginCard(plugin: plugin, actions: actions) { status = $0 }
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
            PluginRuntime.shared.install(path: url.path) { status = PageStatus($0) }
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
            PluginRuntime.shared.startDevelopment(folder: url.path) { status = PageStatus($0) }
        }
    }
}

/// One line under "Add a plugin": a green tick for what worked, an orange
/// warning for what did not. Nothing for "the user said no".
struct PageStatus {
    let text: String
    let ok: Bool

    init(text: String, ok: Bool) { self.text = text; self.ok = ok }

    init?(_ result: AppReplyText) {
        switch result {
        case .done(let message): self.init(text: message, ok: true)
        case .failed(let message): self.init(text: message, ok: false)
        case .declined: return nil
        }
    }

    var view: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        } icon: {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(ok ? Color.green : Color.orange)
        }
        .font(.callout)
    }
}

/// One installed plugin, as one section.
private struct PluginCard: View {
    let plugin: PluginInfo
    @ObservedObject var actions: ActionStore
    let report: (PageStatus?) -> Void

    private var manifest: PluginManifest? { plugin.manifest }
    private var isDevelopment: Bool { plugin.installed.mode == .development }

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { PluginSettings.current().enabled(plugin.id) }, set: setEnabled)) { header }
            if isDevelopment { folderRow }
            if let manifest {
                ForEach(manifest.preferences, id: \.id) { PreferenceRow(plugin: plugin.id, preference: $0) }
                // A button-only action is listed only when it is on the ring
                // anyway (added before), so it can be taken off.
                ForEach(manifest.actions.filter { !$0.buttonOnly || isOnRing($0) }, id: \.id) { actionRow($0) }
                permissionsRow(manifest)
            }
            footerRow
        }
    }

    // MARK: Rows

    private var header: some View {
        HStack(spacing: 10) {
            IconTile(symbol: Self.symbol(of: manifest), color: Self.color(of: plugin.id))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(plugin.name)
                    Text(plugin.installed.version.description).foregroundStyle(.secondary)
                    if isDevelopment { tag(L("plugins.page.development"), .orange) }
                    if manifest?.runtime.isProcess == true { tag(L("plugins.page.process"), .gray) }
                }
                if let description = manifest?.description?.resolved(preferredLanguages: PluginLanguage.preferred) {
                    Text(description).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                stateLine
            }
        }
    }

    private func tag(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(Capsule().fill(color.opacity(0.15)))
    }

    private var folderRow: some View {
        LabeledContent {
            Button(L("plugins.page.showInFinder")) {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: plugin.installed.location)])
            }
        } label: {
            HStack(spacing: 10) {
                IconTile(symbol: "folder.fill", color: .blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("plugins.page.folder"))
                    Text((plugin.installed.location as NSString).abbreviatingWithTildeInPath)
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                        .help(plugin.installed.location)
                }
            }
        }
    }

    /// An action of the plugin: when it shows, and whether it is on the ring.
    private func actionRow(_ action: PluginManifest.Action) -> some View {
        let onRing = PluginRuntime.ringActions(running: action.id, of: plugin.id, in: actions.actions)
        var symbol = "puzzlepiece.extension"
        if case .symbol(let name)? = action.icon { symbol = name }
        return LabeledContent {
            if action.buttonOnly {
                Button(L("plugins.page.removeFromRing")) {
                    for item in onRing { actions.delete(id: item.id) }
                }
            } else if onRing.isEmpty {
                Button(L("plugins.page.addToRing")) {
                    let added = PluginRuntime.addToRing(plugin.id, action, in: actions)
                    // Say when it shows, too: "on the ring" is not "on every ring".
                    let when = WhenWording.sentence(action.when.map(JSONValue.init)) ?? L("plugins.page.alwaysShown")
                    report(PageStatus(text: String(format: L("plugins.page.added"), added.title) + " " + when, ok: true))
                }
            } else {
                HStack(spacing: 8) {
                    Label(L("plugins.page.onRing"), systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.callout)
                    Button(L("plugins.page.removeFromRing")) {
                        for item in onRing { actions.delete(id: item.id) }
                    }
                }
            }
        } label: {
            HStack(spacing: 10) {
                IconTile(symbol: symbol, color: .indigo)
                VStack(alignment: .leading, spacing: 2) {
                    Text(action.title.resolved(preferredLanguages: PluginLanguage.preferred))
                    Text(action.buttonOnly ? L("plugins.page.buttonOnly")
                         : WhenWording.sentence(action.when.map(JSONValue.init)) ?? L("plugins.page.alwaysShown"))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func permissionsRow(_ manifest: PluginManifest) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            iconLabel("lock.shield.fill", .gray, L("plugins.page.permissions"))
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(PermissionWording.items(for: plugin.installed.granted).enumerated()), id: \.offset) { _, item in
                    Label(item.text, systemImage: item.symbol)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if case .process(let command, _) = manifest.runtime {
                    Label(command.joined(separator: " "), systemImage: "terminal")
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.leading, 36)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var footerRow: some View {
        LabeledContent {
            HStack(spacing: 8) {
                Button(L("plugins.page.showLog")) { showLog() }
                if isDevelopment {
                    // The folder is the author's: QDuo only stops using it.
                    Button(L("plugins.page.reload")) {
                        PluginRuntime.shared.restartDevelopment(id: plugin.id.rawValue) { report(PageStatus($0)) }
                    }
                    Button(L("plugins.page.stopDev")) {
                        PluginRuntime.shared.stopDevelopment(id: plugin.id.rawValue) { report(PageStatus($0)) }
                    }
                } else {
                    Button(L("plugins.page.uninstall"), role: .destructive) {
                        PluginRuntime.shared.uninstall(id: plugin.id.rawValue) { report(PageStatus($0)) }
                    }
                }
            }
        } label: {
            Text(plugin.id.rawValue).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }

    private func isOnRing(_ action: PluginManifest.Action) -> Bool {
        !PluginRuntime.ringActions(running: action.id, of: plugin.id, in: actions.actions).isEmpty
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

    // MARK: Doing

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
            PluginRuntime.shared.startDevelopment(folder: location) { report(PageStatus($0)) }
        } else {
            PluginRuntime.shared.install(path: location) { report(PageStatus($0)) }
        }
    }

    private func showLog() {
        let url = PluginPaths.log(plugin.id)
        DispatchQueue.global(qos: .userInitiated).async {
            let exists = FileManager.default.fileExists(atPath: url.path)
            DispatchQueue.main.async {
                if exists {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } else {
                    report(PageStatus(text: L("plugins.page.noLog"), ok: false))
                }
            }
        }
    }

    // MARK: Look

    /// The plugin's tile: the symbol of its first action that has one.
    static func symbol(of manifest: PluginManifest?) -> String {
        for action in manifest?.actions ?? [] { if case .symbol(let name)? = action.icon { return name } }
        return "puzzlepiece.extension.fill"
    }

    /// A colour that stays the same for a plugin, from its id.
    static func color(of id: PluginID) -> Color {
        let palette: [Color] = [.indigo, .teal, .orange, .pink, .blue, .purple, .green, .brown]
        let sum = id.rawValue.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        return palette[sum % palette.count]
    }
}

/// One preference: written to the config (`plugins.<id>.preferences`), or for
/// a secret to the keychain, never to the config.
private struct PreferenceRow: View {
    let plugin: PluginID
    let preference: PluginManifest.Preference
    @State private var secretDraft = ""
    @State private var secretSaved: Bool?

    private var title: String { preference.title.resolved(preferredLanguages: PluginLanguage.preferred) }

    private var current: JSONValue? {
        PluginSettings.current().preferences(plugin)[preference.id] ?? preference.defaultValue.map(JSONValue.init)
    }

    private var label: some View {
        let (symbol, color): (String, Color) = {
            switch preference.kind {
            case .secret: return ("key.fill", .orange)
            case .boolean: return ("switch.2", .green)
            case .choice: return ("list.bullet", .purple)
            case .number: return ("number", .teal)
            case .string, .text: return ("character.cursor.ibeam", .gray)
            }
        }()
        return iconLabel(symbol, color, title)
    }

    var body: some View {
        Group {
            switch preference.kind {
            case .boolean:
                Toggle(isOn: Binding(get: { current?.boolValue ?? false }, set: { write(.bool($0)) })) { label }
            case .choice:
                Picker(selection: Binding(get: { current?.stringValue ?? "" }, set: { write(.string($0)) })) {
                    ForEach(preference.choices, id: \.value) { choice in
                        Text(choice.title.resolved(preferredLanguages: PluginLanguage.preferred)).tag(choice.value)
                    }
                } label: { label }
            case .number:
                LabeledContent {
                    TextField("", text: Binding(get: { current?.stringValue ?? "" },
                                                set: { if let n = Double($0) { write(.number(n)) } }),
                              prompt: Text(L("plugins.page.secretEmpty")))
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 160)
                } label: { label }
            case .string, .text:
                LabeledContent {
                    TextField("", text: Binding(get: { current?.stringValue ?? "" }, set: { write(.string($0)) }),
                              prompt: Text(L("plugins.page.secretEmpty")),
                              axis: preference.kind == .text ? .vertical : .horizontal)
                        .multilineTextAlignment(preference.kind == .text ? .leading : .trailing)
                        .frame(maxWidth: 280)
                } label: { label }
            case .secret:
                LabeledContent {
                    HStack(spacing: 8) {
                        SecureField(secretSaved == true ? L("plugins.page.secretSaved") : L("plugins.page.secretEmpty"),
                                    text: $secretDraft)
                            .frame(maxWidth: 220)
                        Button(L("plugins.page.save")) { saveSecret() }.disabled(secretDraft.isEmpty)
                        if secretSaved == true {
                            Button(L("plugins.page.remove")) { removeSecret() }
                        }
                    }
                } label: { label }
                .task { loadSecretState() }
            }
        }
        .help(preference.description?.resolved(preferredLanguages: PluginLanguage.preferred) ?? "")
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
