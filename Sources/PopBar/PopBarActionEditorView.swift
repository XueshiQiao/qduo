import SwiftUI
import PluginModel
import UniformTypeIdentifiers

/// Add/edit sheet for a single configurable action: title, icon, type, prompt,
/// and an optional per-action model override.
struct ActionEditorView: View {

    @State private var draft: PopBarActionConfig
    @ObservedObject private var llm: LLMService
    @ObservedObject private var speech = SpeechSettingsStore.shared
    @ObservedObject private var plugins = PluginRuntime.shared.model
    /// The system translator's languages, loaded when the editor shows a
    /// `systemTranslate` action (the list comes from an async system call).
    @State private var translateTargets: [SystemTranslator.Target] = []
    /// The symbol-search window is open (`SymbolSearchView`).
    @State private var showSymbolSearch = false
    /// The picture window, and whether a file is being dragged over its drop area.
    @State private var showImagePicker = false
    @State private var imageDropTargeted = false
    /// Why the last picture could not be used, shown in the picture window.
    @State private var iconImageError: String?
    /// Pictures imported while this sheet has been open. All but the one that
    /// is saved are deleted again when it closes, so choosing a few and
    /// cancelling leaves nothing behind in the icons folder.
    @State private var importedPictures: [String] = []
    /// URL names other actions already use (lower case); this one needs its own.
    private let takenURLNames: Set<String>
    /// The action being edited was a group when the sheet opened. Given another
    /// kind, it stays one (see `saved`).
    private let wasGroup: Bool
    /// "Group" is offered as a kind: the action is at the top level, or new.
    private let canBeGroup: Bool
    /// Whether the user has the app's translate Shortcut. nil until checked.
    @State private var translateShortcutInstalled: Bool?
    /// Add Shortcut was clicked here and the Shortcut has not shown up yet.
    @State private var translateShortcutRequested = false
    let onSave: (PopBarActionConfig) -> Void
    let onCancel: () -> Void

    init(action: PopBarActionConfig, llm: LLMService, takenURLNames: Set<String> = [], canBeGroup: Bool = true,
         onSave: @escaping (PopBarActionConfig) -> Void, onCancel: @escaping () -> Void) {
        _draft = State(initialValue: action)
        wasGroup = action.isGroup
        self.canBeGroup = canBeGroup
        self.takenURLNames = takenURLNames
        _llm = ObservedObject(wrappedValue: llm)
        self.onSave = onSave
        self.onCancel = onCancel
    }

    private let iconColumns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 8)

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField(L("popbar.editor.title"), text: $draft.title)
                    // A group is one of the kinds (issue #16), chosen in the same
                    // picker as every other: "Group" only holds actions; any
                    // other kind on an action that holds some is a group that
                    // also runs when clicked. Not offered to an action that is
                    // INSIDE a group — two levels, never three.
                    Picker(L("popbar.editor.kind"), selection: Binding(
                        get: { draft.kind },
                        set: { kind in
                            draft.kind = kind
                            // Before macOS 15 only Bilibili's translator can run.
                            if kind == .systemTranslate, !SystemTranslator.isAvailable, draft.engine == nil {
                                draft.engine = BilibiliTranslator.engineID
                            }
                        })) {
                        if canBeGroup || draft.kind == .group {
                            Text(L("popbar.editor.kind.group")).tag(PopBarActionConfig.Kind.group)
                            Divider()
                        }
                        Text(L("popbar.editor.kind.ai")).tag(PopBarActionConfig.Kind.ai)
                        Text(L("popbar.editor.kind.copy")).tag(PopBarActionConfig.Kind.copy)
                        Text(L("popbar.editor.kind.webpreview")).tag(PopBarActionConfig.Kind.webPreview)
                        Text(L("popbar.editor.kind.openFile")).tag(PopBarActionConfig.Kind.openFile)
                        Text(L("popbar.editor.kind.addEvent")).tag(PopBarActionConfig.Kind.addEvent)
                        Text(L("popbar.editor.kind.qrCode")).tag(PopBarActionConfig.Kind.qrCode)
                        Text(L("popbar.editor.kind.quicklook")).tag(PopBarActionConfig.Kind.quickLook)
                        Text(L("popbar.editor.kind.reveal")).tag(PopBarActionConfig.Kind.revealInFinder)
                        Text(L("popbar.editor.kind.openURL")).tag(PopBarActionConfig.Kind.openURL)
                        Text(L("popbar.editor.kind.speak")).tag(PopBarActionConfig.Kind.speak)
                        Text(L("popbar.editor.kind.transform")).tag(PopBarActionConfig.Kind.transform)
                        Text(L("popbar.editor.kind.shortcut")).tag(PopBarActionConfig.Kind.shortcut)
                        Text(L("popbar.editor.kind.script")).tag(PopBarActionConfig.Kind.script)
                        Text(L("popbar.editor.kind.keystroke")).tag(PopBarActionConfig.Kind.keystroke)
                        // Every macOS: Bilibili's translator runs on all of them,
                        // the system one on 15+ (the engine picker says which).
                        Text(L("popbar.editor.kind.systemTranslate")).tag(PopBarActionConfig.Kind.systemTranslate)
                        Text(L("popbar.editor.kind.pause")).tag(PopBarActionConfig.Kind.pause)
                        Text(L("popbar.editor.kind.inspect")).tag(PopBarActionConfig.Kind.inspect)
                        Text(L("popbar.editor.kind.settings")).tag(PopBarActionConfig.Kind.settings)
                        // Only once a plugin is installed: with none, there is
                        // nothing to pick.
                        if !plugins.plugins.isEmpty || draft.kind == .plugin {
                            Divider()
                            Text(L("popbar.editor.kind.plugin")).tag(PopBarActionConfig.Kind.plugin)
                        }
                    }
                    if draft.isPathAction {
                        Text(L("popbar.editor.kind.pathHint"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if draft.kind == .group {
                        Text(L("popbar.editor.group.hint"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Section(L("popbar.editor.icon")) { iconGrid }

                kindSpecificSections

                if draft.kind == .ai {
                    Section(L("popbar.editor.prompt")) {
                        TextEditor(text: $draft.prompt)
                            .font(.system(size: 12, design: .monospaced))
                            .frame(minHeight: 90)
                    }
                    Section { modelOverrideControls }
                }

                // A group is a place, not something to recommend; it can still
                // be hidden.
                if draft.kind != .group { SuggestSection(action: $draft, llm: llm) }
                WhenSection(action: $draft)

                // Always the last thing on the page, whatever is above it: few
                // people need it. A group that only holds actions has nothing
                // for a URL to run.
                if draft.kind != .group { urlSection }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                Button(L("popbar.editor.cancel")) {
                    ActionIconStore.discard(importedPictures)
                    onCancel()
                }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(L("popbar.editor.save")) {
                    let action = saved
                    ActionIconStore.discard(importedPictures.filter { $0 != action.iconImage })
                    onSave(action)
                }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isValid)
            }
            .padding(12)
        }
        .frame(width: 470, height: 680)
    }

    /// The draft as it will be stored: a transform whose operation was never
    /// touched gets the one its picker was showing.
    private var saved: PopBarActionConfig {
        var action = draft
        if action.kind == .transform, action.op == nil { action.op = TextTransform.uppercase.rawValue }
        // A group given something to do stays a group even while it is empty.
        if wasGroup { action.marksGroup = action.kind == .group ? nil : true }
        return action
    }

    private var isValid: Bool {
        let titleOK = !draft.title.trimmingCharacters(in: .whitespaces).isEmpty
        func filled(_ s: String?) -> Bool { !(s ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard urlNameProblem == nil else { return false }
        switch draft.kind {
        case .ai:        return titleOK && filled(draft.prompt)
        case .openURL:   return titleOK && filled(draft.url)
        // A new transform shows UPPERCASE in its picker before anything is
        // chosen; saving takes that (see `save`), so nil is valid here.
        case .transform: return titleOK && (draft.op == nil || draft.op.flatMap(TextTransform.init(rawValue:)) != nil)
        case .shortcut:  return titleOK && filled(draft.shortcut)
        case .script:    return titleOK && filled(draft.script)
        case .keystroke: return titleOK && keystrokeCombo != nil
        case .systemTranslate: return titleOK && filled(draft.targetLanguage)
        case .plugin:    return titleOK && filled(draft.plugin) && filled(draft.pluginAction)
        default:         return titleOK
        }
    }

    // MARK: - Running it from another app (issue #15)

    /// Why the URL name cannot be saved as it is; nil when it can (or the URL is off).
    private var urlNameProblem: String? {
        guard draft.kind != .group, let name = draft.urlName else { return nil }
        if !ActionURL.isValidName(name) { return L("popbar.editor.url.name.invalid") }
        if takenURLNames.contains(name) { return L("popbar.editor.url.name.taken") }
        return nil
    }

    /// Off for every action until it is turned on here, one action at a time.
    private var urlSection: some View {
        Section {
            Toggle(L("popbar.editor.url.toggle"), isOn: Binding(
                get: { draft.urlName != nil },
                set: { on in
                    draft.urlName = on ? ActionURL.suggestedName(title: draft.title, kind: draft.kind.rawValue,
                                                                 taken: takenURLNames) : nil
                }))
            if let name = draft.urlName {
                TextField(L("popbar.editor.url.name"), text: Binding(
                    get: { name },
                    // Typed straight into the allowed form, so what is shown is
                    // what the URL will carry. Emptied → still on, and invalid
                    // until a name is typed.
                    set: { draft.urlName = ActionURL.sanitized($0) }))
                    .autocorrectionDisabled()
                if let problem = urlNameProblem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                } else {
                    let example = ActionURL.example(scheme: Brand.urlScheme, name: name, text: "Hello world")
                    HStack {
                        Text(example)
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .lineLimit(2)
                        Spacer()
                        Button(L("popbar.editor.url.copy")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(example, forType: .string)
                        }
                    }
                }
            }
        } header: {
            Text(L("popbar.editor.url.header"))
        } footer: {
            Text(L("popbar.editor.url.footer"))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Kind-specific fields

    @ViewBuilder
    private var kindSpecificSections: some View {
        switch draft.kind {
        case .openURL:
            Section {
                TextField(L("popbar.editor.url"), text: optionalText(\.url),
                          prompt: Text(verbatim: "https://www.google.com/search?q={text}"))
                    .font(.system(size: 12, design: .monospaced))
                Picker(L("popbar.editor.openIn"), selection: Binding(
                    get: { draft.openTarget },
                    set: { draft.openIn = $0 == .browser ? nil : $0.rawValue })) {
                    Text(L("popbar.editor.openIn.browser")).tag(OpenURLTarget.browser)
                    Text(L("popbar.editor.openIn.preview")).tag(OpenURLTarget.preview)
                }
            } footer: {
                Text(L("popbar.editor.url.hint")).fixedSize(horizontal: false, vertical: true)
            }
        case .speak:
            Section {
                Picker(L("popbar.editor.reader"), selection: Binding(
                    get: { draft.reader ?? "" },
                    set: { draft.reader = $0.isEmpty ? nil : $0 })) {
                    Text(String(format: L("popbar.editor.reader.default"),
                                speech.resolve(nil).name)).tag("")
                    Divider()
                    ForEach(speech.allReaders) { Text($0.name).tag($0.id) }
                    // A reader this action names that no longer exists: keep
                    // the choice visible rather than silently switching it.
                    if let id = draft.reader, !speech.allReaders.contains(where: { $0.id == id }) {
                        Text(L("popbar.editor.reader.missing")).tag(id)
                    }
                }
            } footer: {
                Text(L("popbar.editor.speak.hint"))
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .settings:
            Section {
                Text(String(format: L("popbar.editor.settings.hint.format"), Brand.name))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .pause:
            Section {
                Text(String(format: L("popbar.editor.pause.hint.format"), Brand.name))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .transform:
            Section {
                Picker(L("popbar.editor.op"), selection: Binding(
                    get: { draft.op.flatMap(TextTransform.init(rawValue:)) ?? .uppercase },
                    set: { draft.op = $0.rawValue })) {
                    ForEach(TextTransform.allCases, id: \.self) { op in
                        Text(L("transform.\(op.rawValue)")).tag(op)
                    }
                }
                .onAppear { if draft.op == nil { draft.op = TextTransform.uppercase.rawValue } }
                outputPicker
            }
        case .shortcut:
            Section {
                TextField(L("popbar.editor.shortcut"), text: optionalText(\.shortcut))
                outputPicker
            } footer: {
                Text(L("popbar.editor.shortcut.hint")).fixedSize(horizontal: false, vertical: true)
            }
        case .script:
            Section {
                TextEditor(text: optionalText(\.script))
                    .font(.system(size: 12, design: .monospaced))
                    .frame(minHeight: 70)
                outputPicker
            } header: {
                Text(L("popbar.editor.script"))
            } footer: {
                Text(L("popbar.editor.script.hint")).fixedSize(horizontal: false, vertical: true)
            }
        case .keystroke:
            Section {
                LabeledContent(L("popbar.editor.keys")) {
                    HotKeyRecorderField(combo: keystrokeCombo) { recorded in
                        draft.keys = recorded.configString
                    }
                }
                TextField(text: optionalText(\.keys),
                          prompt: Text(verbatim: "shift+cmd+k")) {
                    Text(L("popbar.editor.keys.name"))
                }
                .font(.system(size: 12, design: .monospaced))
                .autocorrectionDisabled()
                if let warning = keystrokeUnrecognizedWarning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let warning = keystrokeHotKeyWarning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } footer: {
                Text(L("popbar.editor.keys.hint")).fixedSize(horizontal: false, vertical: true)
            }
        case .systemTranslate:
            Section {
                Picker(L("popbar.editor.engine"), selection: Binding(
                    get: { draft.engine ?? "" },
                    set: { draft.engine = $0.isEmpty ? nil : $0 })) {
                    if SystemTranslator.isAvailable || draft.engine == nil {
                        Text(L("popbar.editor.engine.system")).tag("")
                    }
                    Text(L("popbar.editor.engine.bilibili")).tag(BilibiliTranslator.engineID)
                    let pluginEngines = PluginTranslator.engines()
                    if !pluginEngines.isEmpty { Divider() }
                    ForEach(pluginEngines, id: \.engine) { Text($0.name).tag($0.engine) }
                    if let engine = draft.engine, PluginTranslatorRules.parse(engine: engine) != nil,
                       !pluginEngines.contains(where: { $0.engine == engine }) {
                        Text(engine).tag(engine)
                    }
                }
                Picker(L("popbar.editor.targetLanguage"), selection: Binding(
                    get: { draft.targetLanguage ?? "" },
                    set: { newValue in
                        let target = newValue.isEmpty ? nil : newValue
                        draft.targetLanguage = target
                        // en and en-GB are one language here, and so are zh and
                        // zh-TW. A second language that names the target again
                        // is cleared, and the picker goes back to following the
                        // system. "none" is not a language, so it does not take
                        // part in the comparison.
                        if let target, let second = draft.secondLanguage, second != "none",
                           TranslateDecision.sameLanguageCode(second, target) {
                            draft.secondLanguage = nil
                        }
                    })) {
                    Text(L("popbar.editor.targetLanguage.choose")).tag("")
                    Divider()
                    ForEach(translateTargets) { Text($0.name).tag($0.id) }
                    // A language this action names that this system does not
                    // list: keep it visible rather than silently clearing it.
                    // Also while the list is still loading, so the picker
                    // never flashes "Choose" for an action that has one.
                    if let id = draft.targetLanguage,
                       !translateTargets.contains(where: { $0.id == id }) {
                        Text(SystemTranslator.displayName(of: id)).tag(id)
                    }
                }
                // Each engine has its own list; switching keeps the chosen
                // language, shown below the list if the other one lacks it.
                .task(id: draft.engine) {
                    if let languages = PluginTranslator.engines().first(where: { $0.engine == draft.engine })?.languages {
                        translateTargets = languages.map { SystemTranslator.Target(id: $0, name: SystemTranslator.displayName(of: $0)) }
                            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                    } else {
                        translateTargets = isBilibili ? BilibiliTranslator.targets() : await SystemTranslator.supportedTargets()
                    }
                }
                Picker(L("popbar.editor.secondLanguage"), selection: Binding(
                    get: { draft.secondLanguage ?? "" },
                    set: { draft.secondLanguage = $0.isEmpty ? nil : $0 })) {
                    Text(followSystemSecondTitle).tag("")
                    Text(L("popbar.editor.secondLanguage.none")).tag("none")
                    Divider()
                    ForEach(secondLanguageChoices) { Text($0.name).tag($0.id) }
                    // Named by this action but not in the list above: still
                    // loading, not offered by this Mac, or the same language
                    // as the target. Without this row the picker would flash
                    // "Same as system" for an action that has one.
                    if let id = draft.secondLanguage, id != "none",
                       !secondLanguageChoices.contains(where: { $0.id == id }) {
                        Text(SystemTranslator.displayName(of: id)).tag(id)
                    }
                }
                outputPicker
            } footer: {
                Text(PluginTranslatorRules.parse(engine: draft.engine) != nil ? L("popbar.editor.pluginEngine.hint")
                     : isBilibili ? L(SystemTranslator.isAvailable ? "popbar.editor.bilibili.hint"
                                                                 : "popbar.editor.bilibili.hint.noFallback")
                                : L(SystemTranslator.isAvailable ? "popbar.editor.systemTranslate.hint"
                                                                 : "systemTranslate.error.needsNewerSystem"))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if SystemTranslator.isAvailable && !isBilibili && PluginTranslatorRules.parse(engine: draft.engine) == nil {
                Section {
                    LabeledContent(L("popbar.editor.systemTranslate.shortcut")) {
                        if translateShortcutInstalled == true {
                            Label(L("popbar.editor.systemTranslate.shortcut.added"), systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.secondary)
                        } else {
                            Button(L("popbar.editor.systemTranslate.shortcut.add")) {
                                translateShortcutRequested = SystemTranslator.addShortcut()
                            }
                            .disabled(translateShortcutInstalled == nil)
                        }
                    }
                    .task { translateShortcutInstalled = await SystemTranslator.isShortcutInstalled() }
                    // The user adds it in the Shortcuts app and comes back.
                    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                        Task {
                            translateShortcutInstalled = await SystemTranslator.isShortcutInstalled()
                            guard translateShortcutInstalled == true, translateShortcutRequested else { return }
                            translateShortcutRequested = false
                            await SystemTranslator.authorizeShortcut()
                        }
                    }
                } footer: {
                    Text(L("popbar.editor.systemTranslate.shortcut.hint"))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        case .ai:
            Section { outputPicker }
        case .plugin:
            pluginSection
        default:
            EmptyView()
        }
    }

    /// A plugin action: which plugin, which of its actions, where the result goes.
    @ViewBuilder
    private var pluginSection: some View {
        let chosen = plugins.plugins.first { $0.id.rawValue == draft.plugin }
        Section {
            Picker(L("popbar.editor.plugin"), selection: Binding(
                get: { draft.plugin ?? "" },
                set: { id in
                    draft.plugin = id
                    let actions = (plugins.plugins.first { $0.id.rawValue == id }?.manifest?.actions ?? []).filter { !$0.buttonOnly }
                    if !actions.contains(where: { $0.id == draft.pluginAction }) { draft.pluginAction = actions.first?.id }
                })) {
                if draft.plugin == nil || chosen == nil {
                    Text(draft.plugin ?? L("popbar.editor.plugin.choose")).tag(draft.plugin ?? "")
                }
                ForEach(plugins.plugins) { plugin in
                    Text(plugin.name).tag(plugin.id.rawValue)
                }
            }
            if let manifest = chosen?.manifest {
                Picker(L("popbar.editor.pluginAction"), selection: Binding(
                    get: { draft.pluginAction ?? "" },
                    set: { draft.pluginAction = $0 })) {
                    if !manifest.actions.contains(where: { $0.id == draft.pluginAction }) {
                        Text(draft.pluginAction ?? "").tag(draft.pluginAction ?? "")
                    }
                    ForEach(manifest.actions.filter { !$0.buttonOnly || $0.id == draft.pluginAction }, id: \.id) { action in
                        Text(action.title.resolved(preferredLanguages: PluginLanguage.preferred)).tag(action.id)
                    }
                }
            } else if draft.plugin != nil {
                Text(L("popbar.editor.plugin.missing")).font(.caption).foregroundStyle(.orange)
            }
            outputPicker
        } footer: {
            Text(L("popbar.editor.plugin.hint")).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var isBilibili: Bool { draft.engine == BilibiliTranslator.engineID }

    /// "跟随系统（英语）" / "Same as system (English)". The name is the language
    /// the text will actually go to when it is already the target: the system's
    /// second language, or English / Simplified Chinese when that second
    /// language is the target itself.
    private var followSystemSecondTitle: String {
        let first = TranslateDecision.language(ofTargetID: draft.targetLanguage ?? "")
        let systemSecond = TranslateDecision.systemSecondLanguage(locales: Locale.preferredLanguages)
        let used = systemSecond == first ? TranslateDecision.autoTarget(first) : systemSecond
        let name = SystemTranslator.displayName(of: used)
        return String(format: L("popbar.editor.secondLanguage.system"), name)
    }

    /// Languages the second-language picker offers: every target except those
    /// that are the same language as the one already chosen. The list is the
    /// one the target picker loaded.
    private var secondLanguageChoices: [SystemTranslator.Target] {
        guard let target = draft.targetLanguage, !target.isEmpty else { return translateTargets }
        return translateTargets.filter { !TranslateDecision.sameLanguageCode($0.id, target) }
    }

    /// Where the produced text goes. Hidden for `count`, which is always a report.
    @ViewBuilder
    private var outputPicker: some View {
        if !(draft.kind == .transform && draft.op == TextTransform.count.rawValue) {
            Picker(L("popbar.editor.output"), selection: Binding(
                get: { draft.outputMode },
                set: { draft.output = $0 == .panel ? nil : $0.rawValue })) {
                ForEach(ActionOutput.allCases, id: \.self) { mode in
                    Text(L("popbar.editor.output.\(mode.rawValue)")).tag(mode)
                }
            }
        }
    }

    /// The keys field, read strictly: modifiers plus exactly one key name.
    /// Nil when the field is empty, mistyped, or names two keys (`cmd+a+c`).
    private var keystrokeCombo: KeyCombo? {
        KeyCombo(strictConfigString: draft.keys ?? "")
    }

    /// Shown when the keys field has text this app cannot read back, because
    /// the name was typed wrong — `delet` instead of `delete`, or two keys in
    /// one combo such as `cmd+a+c`. Save stays off for the same reason
    /// (`isValid`). An empty field is just not filled in yet, so it gets no
    /// warning.
    private var keystrokeUnrecognizedWarning: String? {
        let raw = draft.keys ?? ""
        guard !raw.isEmpty, keystrokeCombo == nil else { return nil }
        return L("popbar.editor.keys.unrecognized")
    }

    /// Shown when the keys are a shortcut this app itself is listening for.
    /// A registered hotkey swallows the key before the other app sees it, so
    /// the action would not do what it says. Only while that hotkey is on:
    /// a recorded-but-disabled one is not catching anything.
    private var keystrokeHotKeyWarning: String? {
        guard let combo = keystrokeCombo else { return nil }
        let clashesWithPopup = PopBarPreferences.popupHotKeyEnabled && PopBarPreferences.popupHotKey == .combo(combo)
        let clashesWithOCR = PopBarPreferences.screenOCREnabled && PopBarPreferences.screenOCRHotKey == .combo(combo)
        guard clashesWithPopup || clashesWithOCR else { return nil }
        return String(format: L("popbar.editor.keys.hotkeyClash"), Brand.name, Brand.name)
    }

    private func optionalText(_ keyPath: WritableKeyPath<PopBarActionConfig, String?>) -> Binding<String> {
        Binding(get: { draft[keyPath: keyPath] ?? "" }, set: { draft[keyPath: keyPath] = $0 })
    }

    // MARK: - Icon grid

    /// The curated groups, led by the two ways to something else: any SF Symbol
    /// by name, or a picture. Each opens its own small window; an icon chosen
    /// there takes the first tile, where it shows as the one in use.
    private var iconGrid: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(Self.iconGroups.enumerated()), id: \.element.title) { index, group in
                    Text(L(group.title)).font(.caption).foregroundStyle(.secondary)
                    LazyVGrid(columns: iconColumns, spacing: 6) {
                        if index == 0 { leadingTiles }
                        ForEach(group.symbols, id: \.self) { symbolTile($0) }
                    }
                }
            }
            .padding(.vertical, 2)
        }
        .frame(height: 220)
    }

    /// The symbol in use is one of the curated ones (and no picture hides it).
    private var usesCuratedSymbol: Bool {
        draft.iconImage == nil && Self.iconGroups.contains { $0.symbols.contains(draft.iconSymbol) }
    }

    @ViewBuilder
    private var leadingTiles: some View {
        // What is in use, when it is not one of the tiles below.
        if !usesCuratedSymbol {
            iconTile(selected: true, help: draft.iconImage == nil ? draft.iconSymbol : L("popbar.editor.icon.image")) {
                ActionIconView(draft, size: 15, weight: .regular)
            } action: {}
        }
        iconTile(selected: false, dashed: true, help: L("popbar.editor.icon.search.title")) {
            Image(systemName: "magnifyingglass").font(.system(size: 13))
        } action: { showSymbolSearch = true }
        .popover(isPresented: $showSymbolSearch, arrowEdge: .bottom) {
            SymbolSearchView(onUse: { useSymbol($0); showSymbolSearch = false },
                             onCancel: { showSymbolSearch = false })
        }
        iconTile(selected: false, dashed: true, help: L("popbar.editor.icon.image")) {
            Image(systemName: "photo.badge.plus").font(.system(size: 13))
        } action: {
            iconImageError = nil
            showImagePicker = true
        }
        .popover(isPresented: $showImagePicker, arrowEdge: .bottom) { imagePicker }
    }

    /// One tile of the grid. A curated symbol, or one of the leading three.
    private func iconTile<Content: View>(selected: Bool, dashed: Bool = false, help: String,
                                         @ViewBuilder content: @escaping () -> Content,
                                         action: @escaping () -> Void) -> some View {
        EditorIconTile(selected: selected, dashed: dashed, help: help, action: action, content: content)
    }

    private func symbolTile(_ symbol: String) -> some View {
        iconTile(selected: draft.iconImage == nil && draft.iconSymbol == symbol, help: symbol) {
            Image(systemName: symbol).font(.system(size: 15))
        } action: { useSymbol(symbol) }
    }

    /// Choosing a symbol means the picture, if there was one, is no longer used.
    private func useSymbol(_ symbol: String) {
        draft.iconSymbol = symbol
        draft.iconImage = nil
    }

    // MARK: A picture of the user's own

    /// The small window behind the picture tile. What a picture has to be is
    /// said here, where one is chosen, and nowhere else.
    private var imagePicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("popbar.editor.icon.image")).font(.system(size: 12.5, weight: .semibold))
            VStack(spacing: 6) {
                if let picture = ActionIconStore.picture(named: draft.iconImage) {
                    // As the popup will draw it: a template, its shape only.
                    Image(nsImage: picture).renderingMode(.template).resizable().interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 40, height: 40)
                } else {
                    Image(systemName: "photo.badge.plus").font(.system(size: 22)).foregroundStyle(.secondary)
                }
                Text(L("popbar.editor.icon.image.drop")).font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Button(L("popbar.editor.icon.image.choose")) { chooseIconImage() }
                    if draft.iconImage != nil {
                        Button(L("popbar.editor.icon.image.remove")) {
                            draft.iconImage = nil
                            showImagePicker = false
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(14)
            .overlay(
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(imageDropTargeted ? Color.accentColor : Color.secondary.opacity(0.6),
                                  style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            )
            .onDrop(of: [.fileURL], isTargeted: $imageDropTargeted) { providers in
                guard let provider = providers.first else { return false }
                // Asked for as the file-URL type by name: a file dragged from
                // Finder arrives as that, as data or as a URL.
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let url = (item as? URL)
                        ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                    guard let url else { return }
                    DispatchQueue.main.async { useIconImage(at: url) }
                }
                return true
            }
            Text(L("popbar.editor.icon.image.hint"))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let iconImageError {
                Label(iconImageError, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(12)
        .frame(width: 290)
    }

    private func chooseIconImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        // App-modal, on purpose: this is asked from a popover, whose own window
        // goes away the moment anything else takes the focus — a sheet attached
        // to it would go with it.
        guard panel.runModal() == .OK, let url = panel.url else { return }
        useIconImage(at: url)
        // The panel taking the focus can have closed the popover. A picture
        // that could not be used has its reason shown there, so bring it back.
        if iconImageError != nil {
            DispatchQueue.main.async { showImagePicker = true }
        }
    }

    private func useIconImage(at url: URL) {
        do {
            let name = try ActionIconStore.importPNG(at: url)
            importedPictures.append(name)
            draft.iconImage = name
            iconImageError = nil
            showImagePicker = false
        } catch ActionIconStore.ImportError.notPNG {
            iconImageError = L("popbar.editor.icon.image.error.notPNG")
        } catch ActionIconStore.ImportError.cannotWrite {
            iconImageError = L("popbar.editor.icon.image.error.cannotWrite")
        } catch {
            iconImageError = L("popbar.editor.icon.image.error.unreadable")
        }
    }

    // MARK: - Model override

    @ViewBuilder
    private var modelOverrideControls: some View {
        Toggle(L("popbar.editor.customModel"), isOn: Binding(
            get: { draft.modelOverride != nil },
            set: { on in
                if on {
                    // Starts as a copy of the default model, which is set up and works.
                    let s = llm.settings
                    draft.modelOverride = ModelOverride(provider: s.provider, model: s.model,
                                                        reasoningEffort: s.reasoningEffort)
                } else {
                    draft.modelOverride = nil
                }
            }))

        if let override = draft.modelOverride {
            Picker(L("popbar.llm.provider"), selection: Binding(
                get: { override.provider },
                set: { p in
                    let s = llm.settings
                    // The default provider keeps its chosen model; another starts at its default.
                    let model = p == s.provider ? s.model : LLMConfig.providerDefaults(p).model
                    draft.modelOverride = ModelOverride(provider: p, model: model,
                                                        reasoningEffort: LLMConfig.initialEffort(for: p, format: s.format(for: p)))
                })) {
                ForEach(LLMConfig.providers, id: \.self) { p in ProviderLabel(provider: p).tag(p) }
            }

            ModelPicker(provider: override.provider,
                        selection: Binding(get: { draft.modelOverride?.model ?? "" },
                                           set: { draft.modelOverride?.model = $0 }),
                        store: llm.models) {
                Text(L("popbar.llm.model"))
            }

            ThinkingPicker(provider: override.provider, format: llm.settings.format(for: override.provider),
                           model: override.model,
                           selection: Binding(get: { draft.modelOverride?.reasoningEffort ?? "none" },
                                              set: { draft.modelOverride?.reasoningEffort = $0 }),
                           store: llm.models) {
                Text(L("popbar.llm.thinking"))
            }

            if !llm.isConfigured(forProvider: override.provider) {
                Label(String(format: L("popbar.editor.nokeyWarn"), LLMConfig.displayName(override.provider)),
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

    /// Curated SF Symbols, grouped by what the actions they suit do. Every name
    /// was checked against the system's own availability table: none needs more
    /// than macOS 13.0 (`translate`, the obvious one for translating, needs 14.4
    /// and is left out). The original 48 are all still here, so an icon an action
    /// already uses never disappears from the picker.
    private static let iconGroups: [(title: String, symbols: [String])] = [
        ("icons.ai", ["sparkles", "sparkle", "wand.and.stars", "wand.and.rays", "brain", "brain.head.profile",
                      "lightbulb", "lightbulb.fill", "bolt.fill", "text.badge.checkmark", "checkmark.seal",
                      "pencil", "square.and.pencil", "highlighter", "eraser"]),
        ("icons.chat", ["text.bubble", "quote.bubble", "bubble.left.and.bubble.right", "exclamationmark.bubble",
                        "questionmark.bubble", "questionmark.circle"]),
        ("icons.translate", ["character.bubble", "globe", "globe.asia.australia", "globe.americas",
                             "globe.europe.africa", "character", "character.zh", "character.ja", "a.magnify", "abc",
                             "character.book.closed", "book.closed", "book", "graduationcap"]),
        ("icons.text", ["textformat", "textformat.abc", "textformat.size", "textformat.size.larger",
                        "textformat.size.smaller", "textformat.alt", "bold", "italic", "underline",
                        "strikethrough", "text.quote", "text.alignleft", "text.append", "text.word.spacing",
                        "list.bullet", "list.number", "increase.indent", "arrow.up.arrow.down",
                        "arrow.left.arrow.right", "shuffle"]),
        ("icons.clipboard", ["doc.on.doc", "doc.on.clipboard", "clipboard", "list.clipboard",
                             "arrow.right.doc.on.clipboard", "scissors", "trash", "arrow.2.squarepath",
                             "arrow.uturn.backward", "delete.left"]),
        ("icons.web", ["magnifyingglass", "binoculars", "safari", "safari.fill", "link", "link.badge.plus",
                       "network", "arrow.up.right.square", "arrow.up.forward.app", "play.rectangle", "cart",
                       "map", "mappin.and.ellipse"]),
        ("icons.calc", ["function", "x.squareroot", "sum", "plus.forwardslash.minus", "percent", "equal.circle",
                        "number", "dollarsign.circle", "yensign.circle", "eurosign.circle", "banknote", "ruler",
                        "scalemass", "thermometer.medium", "clock"]),
        ("icons.calendar", ["calendar", "calendar.badge.plus", "calendar.badge.clock", "alarm", "checklist",
                            "checkmark.circle"]),
        ("icons.notes", ["note.text", "note.text.badge.plus", "doc.text", "doc.badge.plus", "doc.append",
                         "bookmark", "bookmark.fill", "star", "star.fill", "flag.fill", "tag", "tag.fill",
                         "paperclip", "archivebox", "tray.and.arrow.down"]),
        ("icons.share", ["square.and.arrow.up", "envelope", "paperplane.fill", "message", "phone", "at",
                         "person.crop.circle.badge.plus", "printer"]),
        ("icons.media", ["pause.circle", "speaker.wave.2.fill", "waveform", "mic.fill", "music.note", "photo", "camera",
                         "text.viewfinder", "viewfinder", "qrcode"]),
        ("icons.dev", ["terminal", "chevron.left.forwardslash.chevron.right", "curlybraces", "curlybraces.square",
                       "command", "keyboard", "hammer", "wrench.and.screwdriver", "gearshape",
                       "puzzlepiece.extension", "key", "lock"]),
        ("icons.files", ["eye", "folder", "folder.badge.plus", "doc.text.magnifyingglass", "macwindow",
                         "square.on.square"]),
        ("icons.markers", ["info.circle", "exclamationmark.triangle", "hand.thumbsup"]),
    ]
}

/// One tile of the editor's icon grids: a symbol to choose, or (dashed) a way
/// to something else.
private struct EditorIconTile<Content: View>: View {
    let selected: Bool
    var dashed = false
    let help: String
    let action: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        Button(action: action) {
            content()
                .frame(width: 32, height: 30)
                .foregroundStyle(dashed ? Color.secondary : Color.primary)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(selected ? Color.accentColor.opacity(0.22)
                                       : (dashed ? Color.clear : Color.primary.opacity(0.05)))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(selected ? Color.accentColor : (dashed ? Color.secondary.opacity(0.6) : .clear),
                                      style: StrokeStyle(lineWidth: 1, dash: dashed ? [3, 2] : []))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// The small window behind the magnifying-glass tile: type any part of a
/// symbol's name, the matches follow every keystroke.
///
/// Its own view, with its own state: a popover is a window of its own, and
/// focus set from the sheet that opened it does not reach in.
private struct SymbolSearchView: View {
    let onUse: (String) -> Void
    let onCancel: () -> Void

    @State private var query = ""
    @State private var pick: String?
    @FocusState private var focused: Bool

    var body: some View {
        let found = SFSymbolCatalog.search(query)
        let typed = !query.trimmingCharacters(in: .whitespaces).isEmpty
        VStack(alignment: .leading, spacing: 8) {
            Text(L("popbar.editor.icon.search.title")).font(.system(size: 12.5, weight: .semibold))
            TextField(L("popbar.editor.icon.search"), text: $query)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12, design: .monospaced))
                .autocorrectionDisabled()
                .focused($focused)
                // Return uses what is picked, or the first match. Handled here
                // and not by a default button: this window must never pass a
                // Return on to the sheet's Save.
                .onSubmit { if let symbol = pick ?? found.first { onUse(symbol) } }
            Text(!typed ? L("popbar.editor.icon.search.hint")
                        : (found.isEmpty ? L("popbar.editor.icon.search.none")
                                         : String(format: L("popbar.editor.icon.search.count"), found.count)))
                .font(.caption).foregroundStyle(.secondary)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 7), spacing: 6) {
                    ForEach(found, id: \.self) { symbol in
                        EditorIconTile(selected: pick == symbol, help: symbol, action: { pick = symbol }) {
                            Image(systemName: symbol).font(.system(size: 15))
                        }
                    }
                }
                .padding(.vertical, 1)
            }
            .frame(height: 150)
            Divider()
            HStack(spacing: 8) {
                Text(pick ?? "")
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                Button(L("popbar.editor.cancel"), action: onCancel)
                Button(L("popbar.editor.icon.search.use")) { if let pick { onUse(pick) } }
                    .disabled(pick == nil)
            }
        }
        .padding(12)
        .frame(width: 320)
        .onAppear { focused = true }
        // A pick that is no longer among the matches would be used unseen.
        .onChange(of: query) { _ in
            if let current = pick, !SFSymbolCatalog.search(query).contains(current) { pick = nil }
        }
    }
}
