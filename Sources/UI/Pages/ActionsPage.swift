import SwiftUI

/// The Actions page: the list of things the popup offers, and the one setting
/// that belongs to an action kind rather than to the popup as a whole (what a
/// web-preview action does when the selection is not a link).
struct ActionsPage: View {
    /// Plugin actions are tagged with their plugin's state.
    @ObservedObject private var plugins = PluginRuntime.shared.model


    @ObservedObject private var actions: ActionStore
    @ObservedObject private var llm: LLMService

    @State private var editingAction: PopBarActionConfig?
    /// Where the action in the editor came from, for analytics: set when a new
    /// one is opened, nil when an existing one is.
    @State private var editingSource: Analytics.ActionSource?
    /// Runs of the last month by action id, for the hints at the top.
    @State private var runCounts: [String: Int] = [:]
    @State private var previewFallback = PopBarPreferences.previewFallbackToSearch
    @State private var previewEngine = PopBarPreferences.previewSearchEngine
    @ObservedObject private var suggestions = SuggestService.shared
    @ObservedObject private var engine = SuggestEngine.shared
    @ObservedObject private var aiTip = AISetupTipStore.shared
    /// Goes to the AI Setup page (the toolbar button and the tip at the top).
    private let openAISetup: () -> Void

    init(actions: ActionStore, llm: LLMService, openAISetup: @escaping () -> Void = {}) {
        _actions = ObservedObject(wrappedValue: actions)
        _llm = ObservedObject(wrappedValue: llm)
        self.openAISetup = openAISetup
    }

    var body: some View {
        Form {
            // Until closed or followed once: having an AI agent set the actions
            // up beats adding them one by one. The toolbar button stays.
            if !aiTip.isDismissed {
                Section {
                    AISetupTipBanner(
                        onOpen: {
                            withAnimation(.easeInOut(duration: 0.18)) { aiTip.dismiss() }
                            Analytics.trackAISetup("open_from_actions_tip")
                            openAISetup()
                        },
                        onDismiss: {
                            withAnimation(.easeInOut(duration: 0.18)) { aiTip.dismiss() }
                            Analytics.trackAISetup("dismiss_actions_tip")
                        })
                }
            }
            TidyHintSection(actions: actions, counts: runCounts)
            actionsSection
            // Only shown once such an action exists — a setting for a feature you
            // are not using is noise.
            if hasWebPreviewAction { webPreviewSection }
            SuggestPageSection(actions: actions, llm: llm)
        }
        .formStyle(.grouped)
        .task { runCounts = await TidyHintSection.loadCounts() }
        .onReceive(NotificationCenter.default.publisher(for: .historyDidChange)) { _ in
            Task { runCounts = await TidyHintSection.loadCounts() }
        }
        .navigationTitle(L("page.actions"))
        .toolbar {
            ToolbarItem {
                AISetupToolbarButton {
                    Analytics.trackAISetup("open_from_actions_toolbar")
                    openAISetup()
                }
            }
        }
        .sheet(item: $editingAction) { action in
            ActionEditorView(action: action, llm: llm,
                             takenURLNames: ActionURL.takenNames(in: actions.actions, except: action.id),
                             // A new action, or one at the top level, can be a group.
                             canBeGroup: actions.parentGroupID(of: action.id) == nil) { saved in
                // Look in BOTH levels. `actions.actions` is only the top level, so
                // saving an action that lives inside a group used to fall through to
                // `add` and append a SECOND copy of it at the root, with the same id
                // — after which deletes and drags resolved whichever came first.
                if let old = actions.action(id: saved.id) {
                    actions.update(saved)
                    if old.kind != saved.kind { Analytics.trackActionAdded(kind: saved.kind.rawValue, from: .changed) }
                } else {
                    actions.add(saved)
                    Analytics.trackActionAdded(kind: saved.kind.rawValue, from: editingSource ?? .custom)
                }
                SuggestService.shared.actionSaved(saved, store: actions, llm: llm)
                editingAction = nil
            } onCancel: {
                editingAction = nil
            }
        }
    }

    private var hasWebPreviewAction: Bool {
        actions.actions.contains {
            $0.kind == .webPreview || $0.children.contains { $0.kind == .webPreview }
        }
    }

    // MARK: - Actions

    private var actionsSection: some View {
        PopBarActionListSection(
            actions: actions,
            onEdit: { editingSource = nil; editingAction = $0 },
            rowContent: { AnyView(actionRow($0)) },
            footerRow: { AnyView(actionsFooterRow) }
        )
    }

    /// The last row of the actions section: add an action, add a group, reset.
    private var actionsFooterRow: some View {
        HStack(spacing: 14) {
            Button {
                editingSource = .custom
                editingAction = PopBarActionConfig(title: "", iconSymbol: "sparkles", kind: .ai)
            } label: {
                Label(L("popbar.actions.add"), systemImage: "plus")
            }
            // A group is made here rather than by dropping one action on another:
            // it gets a name and an icon of its own up front, and the gesture that
            // would otherwise create one is already spoken for (dropping onto a
            // group row means "put it in THAT group").
            Button {
                editingSource = .custom
                editingAction = PopBarActionConfig(title: "", iconSymbol: "square.grid.2x2", kind: .group)
            } label: {
                Label(L("popbar.actions.addGroup"), systemImage: "rectangle.stack.badge.plus")
            }
            // Ready-made actions. Picking one opens it in the editor, so it can be
            // renamed or adjusted before it is added — and nothing is added by a
            // stray click in a menu.
            Menu {
                ForEach(ActionTemplates.sections()) { section in
                    Section(section.title) {
                        ForEach(section.actions) { template in
                            Button {
                                editingSource = .template
                                editingAction = template
                            } label: {
                                Label(ActionTemplates.menuTitle(for: template), systemImage: template.iconSymbol)
                            }
                        }
                    }
                }
            } label: {
                Label(L("popbar.actions.addTemplate"), systemImage: "square.grid.2x2")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            Spacer()
            Button(L("popbar.actions.reset")) { actions.resetToDefaults() }
                .foregroundStyle(.secondary)
        }
    }

    private func actionRow(_ action: PopBarActionConfig) -> some View {
        HStack(spacing: 10) {
            if let picture = ActionIconStore.picture(named: action.iconImage) {
                // Drawn as the popup draws it, a template, and on the same tile a
                // symbol gets.
                Image(nsImage: picture).renderingMode(.template).resizable().interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 15, height: 15)
                    .foregroundStyle(.white)
                    .colorTile(.indigo)
            } else {
                IconTile(symbol: action.iconSymbol, color: .indigo)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(action.title.isEmpty ? L("popbar.action.untitled") : action.title)
                if action.isGroup {
                    Text(String(format: L("popbar.group.count"), action.children.count)
                         + (action.isGroupThatRuns ? " · " + L("popbar.group.runs") : ""))
                        .font(.caption).foregroundStyle(.secondary)
                } else if action.isAI {
                    Text(modelLabel(action)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                recognition(action)
            }
            Spacer()
            actionTags(action)
            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
    }

    /// What selection the action is recognised as fitting, for the actions that
    /// have a rule. A row without this line is not recommended by its text.
    @ViewBuilder
    private func recognition(_ action: PopBarActionConfig) -> some View {
        if let state = suggestions.states[action.id], state == .queued || state == .writing {
            HStack(spacing: 4) {
                ProgressView().controlSize(.mini)
                Text(L(state == .queued ? "suggest.overview.queued" : "suggest.row.writing"))
            }
            .font(.caption).foregroundStyle(.secondary)
        } else if action.kind != .group,
                  case .fits(let suggest) = BuiltinSuggest.setting(for: action, manifests: plugins.manifestsByID,
                                                                   languages: PluginLanguage.preferred) {
            let words = suggest.text.isEmpty ? suggest.rule.map { WhenWording.describe($0, isBrief: true) } ?? "" : suggest.text
            // Without a rule only Jev can tell, and only when it is switched on.
            let name = suggest.rule != nil ? "suggest.row" : engine.canAskJev ? "suggest.row.jev" : "suggest.row.noRule"
            (Text(Image(systemName: "sparkles")) + Text(" " + String(format: L(name), words)))
                .font(.caption).foregroundStyle(suggest.rule != nil || engine.canAskJev ? Color.purple : .secondary)
                .lineLimit(1)
                .help(words)
        }
    }

    private func modelLabel(_ action: PopBarActionConfig) -> String {
        if let o = action.modelOverride {
            return "\(LLMConfig.displayName(o.provider)) · \(o.model)"
        }
        return L("popbar.action.defaultModel")
    }

    /// The tags at the end of a row. Only what is worth noticing is tagged — an
    /// ordinary local action (copy, speak, open a URL, a transform shown in the
    /// popup) carries none. First what the action IS when that matters (it calls
    /// a model, it has no key for that model, it runs a shell command), then
    /// where its result goes when that is not the popup (it writes into your
    /// document, or onto the clipboard).
    private func actionTags(_ action: PopBarActionConfig) -> some View {
        HStack(spacing: 4) {
            ForEach(tags(for: action), id: \.text) { tag in
                Text(tag.text)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tag.solid ? Color.white : tag.color)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 4).fill(tag.solid ? tag.color : Color.clear))
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(tag.color, lineWidth: 1))
            }
        }
    }

    private struct Tag { let text: String; let color: Color; var solid = false }

    private func tags(for action: PopBarActionConfig) -> [Tag] {
        guard action.kind != .group, !action.isUnsupported else { return [] }
        var tags: [Tag] = []
        if action.isAI {
            tags.append(Tag(text: L("popbar.tag.ai"), color: .indigo))
            if !llm.isConfigured(forProvider: action.modelOverride?.provider ?? llm.settings.provider) {
                tags.append(Tag(text: L("popbar.tag.needsKey"), color: .orange, solid: true))
            }
        }
        if action.kind == .plugin {
            tags.append(Tag(text: L("popbar.tag.plugin"), color: .brown))
            // A switched-off plugin's actions keep their place here, and the
            // ring leaves them out until it is switched on again.
            if let id = action.plugin, PluginSettings.switchedOff().contains(id) {
                tags.append(Tag(text: L("popbar.tag.pluginOff"), color: .gray, solid: true))
            } else if plugins.plugins.first(where: { $0.id.rawValue == action.plugin })?.installed.mode == .development {
                tags.append(Tag(text: L("plugins.page.development"), color: .orange))
            }
        }
        if action.kind == .script { tags.append(Tag(text: L("popbar.tag.script"), color: .red)) }
        if action.kind == .keystroke, let combo = KeyCombo(strictConfigString: action.keys ?? "") {
            tags.append(Tag(text: combo.display, color: .mint))
        }
        if action.hasOutput {
            switch action.outputMode {
            case .panel:   break
            case .compare: tags.append(Tag(text: L("popbar.tag.compare"), color: .teal))
            case .replace: tags.append(Tag(text: L("popbar.tag.replace"), color: .teal))
            case .append:  tags.append(Tag(text: L("popbar.tag.append"), color: .teal))
            case .copy:    tags.append(Tag(text: L("popbar.tag.copy"), color: .teal))
            }
        }
        return tags
    }

    // MARK: - Web preview (link fallback)

    private var webPreviewSection: some View {
        Section {
            Toggle(isOn: $previewFallback) {
                iconLabel("magnifyingglass", .indigo, L("popbar.webpreview.fallback"))
            }
            .onChange(of: previewFallback) { PopBarPreferences.previewFallbackToSearch = $0 }
            if previewFallback {
                Picker(selection: $previewEngine) {
                    ForEach(PreviewSearchEngine.allCases, id: \.self) { engine in
                        Text(engine.displayName).tag(engine)
                    }
                } label: {
                    iconLabel("globe", .indigo, L("popbar.webpreview.engine"))
                }
                .onChange(of: previewEngine) { PopBarPreferences.previewSearchEngine = $0 }
            }
        } header: {
            Text(L("popbar.webpreview.section"))
        } footer: {
            Text(L("popbar.webpreview.fallback.footer"))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
