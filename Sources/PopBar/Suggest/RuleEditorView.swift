import SwiftUI
import Conditions

/// Edits a condition: the `when` of an action, or the rule in its `suggest`.
///
/// A list of tests, all or any of which must hold. A condition that is more than
/// a list (a group inside a group, a plugin's function) is shown as its JSON and
/// edited there, so nothing written by hand is lost by opening it here.
struct RuleEditorView: View {

    @Binding var rule: JSONValue?
    /// Plugin actions may use a function from the plugin.
    var allowJS = false

    /// The list; nil while the condition is edited as text.
    @State private var draft: RuleDraft? = RuleDraft()
    @State private var text = ""
    @State private var problems: [String] = []
    /// What this view last wrote, to tell a change made elsewhere (by a model)
    /// from its own.
    @State private var written: JSONValue?
    @State private var loaded = false

    var body: some View {
        Group {
            if draft != nil { list } else { asText }
        }
        .onAppear { if !loaded { load(rule); loaded = true } }
        .onChange(of: rule) { if $0 != written { load($0) } }
    }

    private func load(_ value: JSONValue?) {
        written = value
        draft = RuleDraft(value)
        text = value?.prettyText ?? ""
        problems = value.map { SuggestJudge.problems($0, allowJS: allowJS, path: "") } ?? []
    }

    private func store(_ value: JSONValue?) {
        written = value
        rule = value
    }

    // MARK: - The list

    private var rows: [RuleDraft.Row] { draft?.rows ?? [] }

    private func change(_ edit: (inout RuleDraft) -> Void) {
        guard var changed = draft else { return }
        edit(&changed)
        draft = changed
        store(changed.rule)
    }

    @ViewBuilder
    private var list: some View {
        if rows.count > 1 {
            Picker(L("rule.match"), selection: Binding(get: { draft?.matchesAny ?? false },
                                                       set: { any in change { $0.matchesAny = any } })) {
                Text(L("rule.match.all")).tag(false)
                Text(L("rule.match.any")).tag(true)
            }
        }
        ForEach(rows) { row in
            RuleRowView(row: Binding(
                get: { rows.first { $0.id == row.id } ?? row },
                set: { edited in change { if let i = $0.rows.firstIndex(where: { $0.id == row.id }) { $0.rows[i] = edited } } })) {
                change { $0.rows.removeAll { $0.id == row.id } }
            }
        }
        HStack {
            Menu {
                ForEach(RuleDraft.Test.allCases) { test in
                    Button(L("rule.test.\(test.rawValue)")) { change { $0.rows.append(.new(test)) } }
                }
            } label: {
                Label(L("rule.add"), systemImage: "plus")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            Spacer()
            Button(L("rule.asText")) {
                text = draft?.rule?.prettyText ?? "{\n  \n}"
                problems = []
                draft = nil
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
        }
    }

    // MARK: - As text

    private var asText: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextEditor(text: Binding(get: { text }, set: { text = $0; read($0) }))
                .font(.system(size: 12, design: .monospaced))
                .frame(minHeight: 90)
                .autocorrectionDisabled()
            ForEach(problems.prefix(3), id: \.self) { problem in
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Text(L("rule.text.hint")).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                if problems.isEmpty, let asList = RuleDraft(rule) {
                    Button(L("rule.asList")) { draft = asList }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    /// Stored only while it is a condition: what is being typed is not one yet,
    /// and the last good one stays until it is.
    private func read(_ typed: String) {
        if typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            problems = []
            return store(nil)
        }
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(typed.utf8)) else {
            problems = [L("rule.text.notJSON")]
            return
        }
        problems = SuggestJudge.problems(value, allowJS: allowJS, path: "")
        if problems.isEmpty { store(value) }
    }
}

/// One test: what is looked at, and what it has to be.
private struct RuleRowView: View {
    @Binding var row: RuleDraft.Row
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Picker("", selection: Binding(get: { row.test }, set: { test in
                    guard test != row.test else { return }
                    var fresh = RuleDraft.Row.new(test)
                    fresh.id = row.id
                    row = fresh
                })) {
                    ForEach(RuleDraft.Test.allCases) { Text(L("rule.test.\($0.rawValue)")).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                // "Length is not at most 30" is a riddle: offered only where a
                // rule already says it.
                if ![.link, .editable, .length, .lines].contains(row.test) || row.negated {
                    Picker("", selection: $row.negated) {
                        Text(L("rule.holds")).tag(false)
                        Text(L("rule.holdsNot")).tag(true)
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                Spacer()
                Button(action: remove) { Image(systemName: "minus.circle.fill") }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help(L("rule.remove"))
                    .accessibilityLabel(L("rule.remove"))
            }
            value
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var value: some View {
        switch row.test {
        case .lang:
            choices(RuleChoices.languages)
        case .is, .has:
            choices(RuleChoices.kinds)
        case .script:
            HStack {
                choices(RuleChoices.scripts)
                Toggle(L("rule.script.only"), isOn: $row.only).toggleStyle(.checkbox)
            }
        case .length, .lines:
            HStack {
                bound(L("rule.atLeast"), $row.min)
                bound(L("rule.atMost"), $row.max)
                Text(L(row.test == .length ? "rule.unit.chars" : "rule.unit.lines")).foregroundStyle(.secondary)
                Spacer()
            }
        case .link, .editable:
            Picker("", selection: $row.flag) {
                Text(L("rule.\(row.test.rawValue).yes")).tag(true)
                Text(L("rule.\(row.test.rawValue).no")).tag(false)
            }
            .labelsHidden()
            .fixedSize()
        case .app:
            VStack(alignment: .leading, spacing: 4) {
                ForEach(row.values, id: \.self) { id in
                    AppListRow(bundleID: id) { row.values.removeAll { $0 == id } }
                }
                AddAppMenu(skipping: row.values) { row.values.append($0) }
            }
        case .regex:
            HStack {
                TextField("", text: $row.pattern, prompt: Text(verbatim: #"^[A-Z]+-\d+$"#))
                    .labelsHidden()
                    .font(.system(size: 12, design: .monospaced))
                    .autocorrectionDisabled()
                Toggle(L("rule.regex.ignoreCase"), isOn: $row.ignoresCase).toggleStyle(.checkbox)
            }
            if !row.pattern.isEmpty, !row.isComplete {
                Label(L("rule.regex.invalid"), systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

    /// Several may be ticked; any of them will do.
    private func choices(_ all: [RuleChoices.Choice]) -> some View {
        let known = Set(all.map(\.value))
        // A value from the file that is not on the list ("en-GB") stays visible.
        let extra = row.values.filter { !known.contains($0) }.map { RuleChoices.Choice(value: $0, name: $0) }
        let shown = (all + extra).filter { row.values.contains($0.value) }.map(\.name)
        return Menu(shown.isEmpty ? L("rule.choose") : shown.joined(separator: L("when.list"))) {
            ForEach(all + extra, id: \.value) { choice in
                Toggle(choice.name, isOn: Binding(
                    get: { row.values.contains(choice.value) },
                    set: { on in
                        if on { row.values.append(choice.value) } else { row.values.removeAll { $0 == choice.value } }
                    }))
            }
        }
        .fixedSize()
    }

    private func bound(_ title: String, _ number: Binding<Int?>) -> some View {
        HStack(spacing: 4) {
            Text(title).foregroundStyle(.secondary)
            TextField("", text: Binding(get: { number.wrappedValue.map(String.init) ?? "" },
                                        set: { number.wrappedValue = Int($0.filter(\.isNumber).prefix(7)) }))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(width: 64)
                .multilineTextAlignment(.trailing)
        }
    }
}

/// What the menus offer.
enum RuleChoices {
    struct Choice { let value: String, name: String }

    static var languages: [Choice] {
        // Chinese as a whole comes first: most rules mean both scripts.
        let first = ["zh", "en", "ja", "ko", "zh-Hans", "zh-Hant"]
        let rest = LanguageDetection.codes.subtracting(first)
            .map { Choice(value: $0, name: name($0)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return first.map { Choice(value: $0, name: name($0)) } + rest
    }
    static var kinds: [Choice] { TextKind.allCases.map { Choice(value: $0.rawValue, name: L("when.kind.\($0.rawValue)")) } }
    static var scripts: [Choice] { TextScript.allCases.map { Choice(value: $0.rawValue, name: L("when.script.\($0.rawValue)")) } }

    static func name(_ code: String) -> String { LocalizationOverride.locale.localizedString(forIdentifier: code) ?? code }
}
