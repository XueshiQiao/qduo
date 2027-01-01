import SwiftUI

/// What applies to every action, and who wrote it. Here "Write with AI" can be
/// watched: each row shows that it is waiting, being written, done or failed.
/// The field at the top answers what it all comes to: paste a text, see which
/// actions would be recommended for it.
struct SuggestOverviewView: View {

    @ObservedObject var actions: ActionStore
    @ObservedObject var llm: LLMService
    let onClose: () -> Void
    /// What the field starts with (the self-test draws it filled in).
    @State var text = ""

    @ObservedObject private var service = SuggestService.shared
    @ObservedObject private var plugins = PluginRuntime.shared.model
    /// The actions that would be recommended for `text`; nil while it is empty.
    @State private var recommended: [String]?
    @State private var editing: PopBarActionConfig?
    @ObservedObject private var engine = SuggestEngine.shared
    @State private var muted = SuggestPreferences.muted

    private var rows: [SuggestOverview.Row] {
        SuggestOverview.rows(actions.actions, manifests: plugins.manifestsByID, languages: PluginLanguage.preferred,
                             isMissing: service.needsWriting)
    }

    private struct Question: Equatable { let text: String, actions: [PopBarActionConfig] }

    var body: some View {
        let rows = self.rows
        VStack(spacing: 0) {
            header(rows)
            Divider()
            Form {
                if let recommended {
                    answer(rows.filter { recommended.contains($0.id) })
                } else {
                    ForEach(SuggestOverview.Section.allCases) { section in
                        let inside = rows.filter { $0.section == section }
                        if !inside.isEmpty { list(inside, of: section) }
                    }
                    if SuggestPreferences.offersOthers { others }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Text(L("suggest.overview.note")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(L("suggest.overview.close"), action: onClose).keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 620, height: 680)
        .task(id: Question(text: text, actions: actions.actions)) {
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { recommended = nil; return }
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            let found = await SuggestOverview.recommended(for: text, in: self.rows)
            if !Task.isCancelled { recommended = found }
        }
        .sheet(item: $editing) { action in
            ActionEditorView(action: action, llm: llm, takenURLNames: ActionURL.takenNames(in: actions.actions, except: action.id),
                             canBeGroup: actions.parentGroupID(of: action.id) == nil) { saved in
                actions.update(saved)
                service.actionSaved(saved, store: actions, llm: llm)
                editing = nil
            } onCancel: {
                editing = nil
            }
        }
    }

    // MARK: - The top

    private func header(_ rows: [SuggestOverview.Row]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("suggest.overview.title")).font(.headline)
                Spacer()
                if service.isWriting {
                    ProgressView().controlSize(.small)
                    Text(String(format: L("suggest.page.progress"), min(service.doneCount + 1, service.totalCount), service.totalCount))
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    Button(L("suggest.page.stop")) { service.stop() }
                } else {
                    let missing = rows.filter { $0.section == .missing }.map(\.action)
                    let written = rows.filter(\.isWrittenByAI).map(\.action)
                    if !written.isEmpty {
                        Button(L("suggest.overview.rewriteAll")) { service.write(written, store: actions, llm: llm) }
                            .help(L("suggest.overview.rewriteAll.help"))
                    }
                    if !missing.isEmpty {
                        Button { service.write(missing, store: actions, llm: llm) } label: {
                            Label(String(format: L("suggest.overview.writeMissing"), missing.count), systemImage: "sparkles")
                        }
                    }
                }
            }
            .disabled(llm.defaultConfig() == nil)
            TextField("", text: $text, prompt: Text(L("suggest.overview.try")), axis: .vertical)
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...4)
        }
        .padding(14)
    }

    // MARK: - The list

    private func list(_ rows: [SuggestOverview.Row], of section: SuggestOverview.Section) -> some View {
        Section {
            ForEach(rows) { row($0) }
        } header: {
            Text(String(format: L("suggest.overview.\(section.rawValue)"), rows.count))
        } footer: {
            if [.missing, .noRule, .general].contains(section) {
                Text(L("suggest.overview.\(section.rawValue).footer")).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// What is not in the list and can be recommended all the same.
    @ViewBuilder
    private var others: some View {
        let all = engine.offered(besides: actions.actions, withMuted: true)
        if !all.isEmpty {
            Section {
                ForEach(all) { action in
                    let isMuted = muted.contains(action.id)
                    HStack(alignment: .top, spacing: 10) {
                        IconTile(symbol: action.iconSymbol, color: isMuted ? .gray : .teal)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(action.title)
                            if case .fits(let suggest) = BuiltinSuggest.setting(for: action, manifests: plugins.manifestsByID,
                                                                                languages: PluginLanguage.preferred) {
                                Text(suggest.text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .opacity(isMuted ? 0.5 : 1)
                        Spacer(minLength: 8)
                        Button(L("suggest.overview.add")) {
                            var own = action
                            own.id = UUID().uuidString
                            actions.add(own)
                        }
                        .buttonStyle(.borderless)
                        Button(L(isMuted ? "suggest.overview.unmute" : "suggest.overview.mute")) {
                            muted.formSymmetricDifference([action.id])
                            SuggestPreferences.muted = muted
                        }
                        .buttonStyle(.borderless)
                    }
                }
            } header: {
                Text(String(format: L("suggest.overview.others"), all.count))
            } footer: {
                Text(L("suggest.overview.others.footer")).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func answer(_ found: [SuggestOverview.Row]) -> some View {
        Section {
            ForEach(found) { row($0) }
            if found.isEmpty {
                Text(L("suggest.overview.answer.none.detail")).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text(found.isEmpty ? L("suggest.overview.answer.none") : String(format: L("suggest.overview.answer"), found.count))
        } footer: {
            if found.count > 3 { Text(L("suggest.overview.answer.many")).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private func row(_ row: SuggestOverview.Row) -> some View {
        let state = service.states[row.id]
        return HStack(alignment: .top, spacing: 10) {
            IconTile(symbol: row.action.iconSymbol, color: .indigo)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(row.action.title.isEmpty ? L("popbar.action.untitled") : row.action.title)
                    if !row.groupTitle.isEmpty {
                        Text(row.groupTitle).font(.caption).foregroundStyle(.tertiary)
                    }
                }
                if let suggest = row.suggest {
                    Text(suggest.text).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let rule = suggest.rule, row.section != .builtin {
                        Text(String(format: L("suggest.rule.sentence"), WhenWording.describe(rule, isBrief: true)))
                            .font(.caption).foregroundStyle(.tertiary)
                            .lineLimit(2)
                            .help(WhenWording.describe(rule))
                    }
                }
                if row.isStale {
                    Text(L(row.isWrittenByAI ? "suggest.stale.ai" : "suggest.stale.user")).font(.caption).foregroundStyle(.orange)
                }
                if case .failed(let why)? = state {
                    Label(why, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            status(row, state)
        }
    }

    @ViewBuilder
    private func status(_ row: SuggestOverview.Row, _ state: SuggestService.RowState?) -> some View {
        switch state {
        case .queued?:
            Text(L("suggest.overview.queued")).font(.caption).foregroundStyle(.secondary)
        case .writing?:
            HStack(spacing: 5) {
                ProgressView().controlSize(.small)
                Text(L("suggest.overview.writing")).font(.caption).foregroundStyle(.secondary)
            }
        default:
            if state == .done { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).help(L("suggest.overview.done")) }
            if row.section == .missing || row.isWrittenByAI {
                Button(L(row.section == .missing ? "suggest.overview.write" : "suggest.overview.rewrite")) {
                    service.write([row.action], store: actions, llm: llm)
                }
                .buttonStyle(.borderless)
                .disabled(llm.defaultConfig() == nil)
            }
            Button(L("suggest.overview.edit")) { editing = row.action }
                .buttonStyle(.borderless)
        }
    }
}
