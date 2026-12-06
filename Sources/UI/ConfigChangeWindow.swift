import SwiftUI
import AppKit

/// The window that asks before a config sent by the command line takes the
/// place of the one in use (`AgentIPCServer`). It lists what would change
/// (`ConfigChangeSummary`), in the words the settings window uses
/// (`ConfigChangeWording`), and has two answers, Change and Cancel.
///
/// A window rather than a modal alert: the popup keeps working while it is
/// open. It stays until the user answers it, however long that takes; closing
/// it from its title bar is a Cancel.
final class ConfigChangeWindow: NSObject, NSWindowDelegate {

    private let summary: ConfigChangeSummary
    private let action: String
    private let source: String
    private var onDecision: ((Bool) -> Void)?
    private var window: NSWindow?

    /// `onDecision(true)` for Change, `false` for Cancel; called once.
    init(summary: ConfigChangeSummary, action: String, source: String, onDecision: @escaping (Bool) -> Void) {
        self.summary = summary
        self.action = action
        self.source = source
        self.onDecision = onDecision
    }

    /// Show the window, or bring it forward again when it is already open.
    func show() {
        if let window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let view = ConfigChangeView(rows: ConfigChangeWording.rows(summary), hasSensitive: summary.hasSensitive,
                                    isRollback: action == "rollback", source: source) { [weak self] change in
            self?.decide(change)
        }
        let hosting = NSHostingController(rootView: view)
        // A panel that joins every Space, full-screen ones included: the user
        // is usually in the agent's window, which may be full screen, and a
        // plain window of a menu-bar app would open on a Space they are not on.
        let window = NSPanel(contentViewController: hosting)
        window.title = Brand.name
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        // The popup's level: at a lower one a pinned popup would cover it.
        window.level = PopBarPanel.level
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.delegate = self
        window.center()
        self.window = window
        // A menu-bar app has no window in front, so it has to come forward
        // for this one to be seen.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func decide(_ change: Bool) {
        let decision = onDecision
        onDecision = nil
        window?.close()
        window = nil
        decision?(change)
    }

    func windowWillClose(_ notification: Notification) {
        // The title bar's close button: nothing was agreed to.
        guard let decision = onDecision else { return }
        onDecision = nil
        window = nil
        decision(false)
    }
}

// MARK: - The words of a change

/// Turns a `ConfigChangeSummary` into what the window shows: every setting by
/// the name the settings window gives it (`ConfigChangeNames`), every value the
/// way that window shows it — "On", "⇧⌘S", "Liquid Glass" — and, under an
/// action or a group, the fields that are new or differ.
enum ConfigChangeWording {

    struct Detail: Identifiable {
        let id = UUID()
        let text: String
        /// A script or an address: shown in the marking colour, monospaced.
        let sensitive: Bool
    }

    struct Row: Identifiable {
        let id = UUID()
        let kind: ConfigChangeSummary.Kind
        let text: String
        var details: [Detail] = []
        let sensitive: Bool
    }

    /// The marked changes first, so they are read without scrolling; the rest
    /// in the order of the summary.
    static func rows(_ summary: ConfigChangeSummary) -> [Row] {
        let rows = summary.lines.map { row($0, summary) }
        return rows.filter(\.sensitive) + rows.filter { !$0.sensitive }
    }

    private static func quoted(_ text: String) -> String { String(format: L("configChange.quoted"), text) }

    private static func row(_ line: ConfigChangeSummary.Line, _ summary: ConfigChangeSummary) -> Row {
        switch line.subject {
        case .action(let title, let group):
            let name = group.map { String(format: L("configChange.inGroup"), title, $0) } ?? quoted(title)
            return entryRow(line, summary, name: name, key: "action", names: ConfigChangeNames.actionFields)
        case .group(let title, let actions):
            let name = String(format: L("configChange.groupWithCount"), title, actions)
            return entryRow(line, summary, name: line.kind == .removed ? quoted(title) : name, key: "group",
                            names: ConfigChangeNames.actionFields)
        case .reader(let name):
            return entryRow(line, summary, name: quoted(name), key: "reader", names: ConfigChangeNames.readerFields)
        case .actionOrder:
            return Row(kind: .changed, text: L("configChange.action.order"), sensitive: false)
        case .setting(let path):
            return settingRow(line, summary, path: path)
        }
    }

    // MARK: Actions, groups, readers

    private static func entryRow(_ line: ConfigChangeSummary.Line, _ summary: ConfigChangeSummary, name: String,
                                 key: String, names: [String: ConfigChangeNames.Name]) -> Row {
        let text = String(format: L("configChange.\(key).\(line.kind.rawValue)"), name)
        var details: [Detail] = []
        switch line.kind {
        case .removed:
            break
        case .added:
            // What it is and what it does, in a fixed order; its title is
            // already in the line and its icon says nothing here.
            for field in ConfigChangeNames.fieldsShownWhenAdded {
                guard let value = line.fields.first(where: { $0.name == field })?.new else { continue }
                // A group's kind is in the line already ("New group").
                if field == "kind", value.stringValue == "group" { continue }
                details.append(Detail(text: String(format: L("configChange.field.set"), label(field, names),
                                                   self.value(value, field: field, names, summary)),
                                      sensitive: ConfigChangeSummary.isSensitive(field)))
            }
        case .changed:
            for field in line.fields where !ConfigChangeNames.hiddenFields.contains(field.name) {
                let name = label(field.name, names)
                let old = field.old.map { value($0, field: field.name, names, summary) }
                let new = field.new.map { value($0, field: field.name, names, summary) }
                let text: String
                switch (old, new) {
                case (let old?, let new?):
                    // Two short values fit on one line; a long text (a prompt,
                    // a script) is shown as it will be.
                    text = isShort(old) && isShort(new)
                        ? String(format: L("configChange.field.changed"), name, old, new)
                        : String(format: L("configChange.field.now"), name, new)
                case (nil, let new?): text = String(format: L("configChange.field.set"), name, new)
                case (let old?, nil): text = String(format: L("configChange.field.removed"), name, old)
                case (nil, nil): continue
                }
                details.append(Detail(text: text, sensitive: field.sensitive))
            }
        }
        return Row(kind: line.kind, text: text, details: details, sensitive: line.sensitive)
    }

    private static func isShort(_ text: String) -> Bool { text.count <= 40 && !text.contains("\n") }

    private static func label(_ field: String, _ names: [String: ConfigChangeNames.Name]) -> String {
        names[field].map { L($0.label) } ?? field
    }

    private static func value(_ value: JSONValue, field: String, _ names: [String: ConfigChangeNames.Name],
                              _ summary: ConfigChangeSummary) -> String {
        // A prompt has blank lines between its parts; here they only push the
        // rest of the list out of sight.
        self.value(value, as: names[field]?.value ?? .plain, summary)
            .split(separator: "\n", omittingEmptySubsequences: true).joined(separator: "\n")
    }

    // MARK: Settings

    private static func settingRow(_ line: ConfigChangeSummary.Line, _ summary: ConfigChangeSummary, path: String) -> Row {
        guard let name = ConfigChangeNames.settings[path] else {
            // A key this version has no name for: its path, and the values as they are.
            return Row(kind: line.kind, text: settingText(line.kind, path, line.old.map(ConfigChangeSummary.short),
                                                          line.new.map(ConfigChangeSummary.short)),
                       sensitive: line.sensitive)
        }
        var title = name.takesAppName ? String(format: L(name.label), Brand.name) : L(name.label)
        if let section = name.section { title = String(format: L("configChange.inSection"), L(section), title) }

        if name.value == .apps {
            let before = Set(line.old?.arrayValue?.compactMap(\.stringValue) ?? [])
            let after = Set(line.new?.arrayValue?.compactMap(\.stringValue) ?? [])
            var details: [Detail] = []
            let added = after.subtracting(before).map(appName).sorted()
            let removed = before.subtracting(after).map(appName).sorted()
            let separator = L("configChange.listSeparator")
            if !added.isEmpty {
                details.append(Detail(text: String(format: L("configChange.apps.added"), added.joined(separator: separator)), sensitive: false))
            }
            if !removed.isEmpty {
                details.append(Detail(text: String(format: L("configChange.apps.removed"), removed.joined(separator: separator)), sensitive: false))
            }
            return Row(kind: .changed, text: String(format: L("configChange.apps.title"), title), details: details, sensitive: false)
        }
        return Row(kind: line.kind,
                   text: settingText(line.kind, title, line.old.map { value($0, as: name.value, summary) },
                                     line.new.map { value($0, as: name.value, summary) }),
                   sensitive: line.sensitive)
    }

    private static func settingText(_ kind: ConfigChangeSummary.Kind, _ name: String, _ old: String?, _ new: String?) -> String {
        switch kind {
        case .added:   return String(format: L("configChange.setting.added"), name, new ?? "")
        case .removed: return String(format: L("configChange.setting.removed"), name, old ?? "")
        case .changed: return String(format: L("configChange.setting.changed"), name, old ?? "", new ?? "")
        }
    }

    private static func appName(_ bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        let name = FileManager.default.displayName(atPath: url.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    // MARK: Values

    /// A value the way the settings window shows it.
    static func value(_ value: JSONValue, as kind: ConfigChangeNames.Value, _ summary: ConfigChangeSummary) -> String {
        func plain() -> String {
            switch value {
            case .null: return L("configChange.notSet")
            case .bool(let on): return L(on ? "configChange.on" : "configChange.off")
            case .string(let text): return text.isEmpty ? L("configChange.notSet") : text
            default: return ConfigChangeSummary.short(value)
            }
        }
        /// A localized string by its name, or nil when there is none.
        func localized(_ key: String) -> String? {
            let text = L(key)
            return text == key ? nil : text
        }
        guard case .string(let text) = value else {
            switch (kind, value) {
            case (.running, .bool(let on)): return L(on ? "popbar.status.running" : "popbar.status.paused")
            case (.language, .null): return L("language.followSystem")
            case (.days, .number(let days)):
                return days <= 0 ? L("history.retention.forever") : String(format: L("history.retention.days"), Int(days))
            case (.model, .object(let object)):
                let provider = object["provider"]?.stringValue ?? ""
                let model = object["model"]?.stringValue ?? ""
                return [LLMConfig.displayName(provider), model].filter { !$0.isEmpty }.joined(separator: " · ")
            default: return plain()
            }
        }
        switch kind {
        case .hotKey:
            return text.isEmpty ? L("configChange.notSet") : (HotKeyTrigger(configString: text)?.display ?? text)
        case .language:
            return text.isEmpty ? L("language.followSystem") : LocalizationOverride.nativeName(for: text)
        case .translation:
            return LocalizationOverride.locale.localizedString(forIdentifier: text) ?? text
        case .choice(let prefix, let rename):
            return localized("\(prefix).\(rename[text] ?? text)") ?? text
        case .brand(let names):
            return names[text] ?? text
        case .provider:
            return LLMConfig.displayName(text)
        case .reader:
            return summary.readerNames[text] ?? (text == SpeechReader.systemID ? L("speech.reader.system") : text)
        case .plain, .toggle, .running, .apps, .days, .model:
            return plain()
        }
    }
}

// MARK: - View

private extension ConfigChangeWording.Row {
    var symbol: String {
        if sensitive { return "exclamationmark.triangle.fill" }
        switch kind {
        case .added:   return "plus.circle.fill"
        case .removed: return "minus.circle.fill"
        case .changed: return "pencil.circle.fill"
        }
    }

    var tint: Color {
        if sensitive { return .red }
        switch kind {
        case .added:   return .green
        case .removed: return .orange
        case .changed: return .blue
        }
    }
}

private struct ConfigChangeView: View {
    let rows: [ConfigChangeWording.Row]
    let hasSensitive: Bool
    let isRollback: Bool
    let source: String
    let decide: (Bool) -> Void

    /// Roughly how many lines of text the list has, to decide whether it
    /// needs to scroll: a ScrollView has no height of its own.
    private var lineCount: Int {
        rows.reduce(0) { total, row in
            total + 1 + row.details.reduce(0) {
                $0 + min($1.sensitive ? 6 : 2, 1 + $1.text.count / 34 + $1.text.filter { $0 == "\n" }.count)
            }
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(rows) { row in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: row.symbol)
                        .foregroundStyle(row.tint)
                        .frame(width: 16)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(row.text)
                            .font(.callout)
                            .foregroundStyle(row.sensitive ? Color.red : Color.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        ForEach(row.details) { detail in
                            Text(detail.text)
                                .font(detail.sensitive ? .system(.caption, design: .monospaced) : .caption)
                                .foregroundStyle(detail.sensitive ? Color.red : Color.secondary)
                                // A script or an address is read in full
                                // more often than a prompt is.
                                .lineLimit(detail.sensitive ? 6 : 2)
                                .fixedSize(horizontal: false, vertical: true)
                                // The whole text, for one that was cut.
                                .help(detail.text)
                        }
                    }
                    .textSelection(.enabled)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(format: L(isRollback ? "configChange.title.rollback" : "configChange.title.apply"), Brand.name))
                        .font(.headline)
                    Text(L("configChange.body"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(source)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }

            Text(String(format: L("configChange.count"), rows.count))
                .font(.subheadline.weight(.semibold))

            Group {
                if lineCount > 16 {
                    ScrollView { list }.frame(height: 340)
                } else {
                    list
                }
            }
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor)))

            if hasSensitive {
                Label(L("configChange.sensitive"), systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text(L("configChange.backupNote"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button(L("configChange.cancel")) { decide(false) }
                    .keyboardShortcut(.cancelAction)
                // Return agrees only when nothing in the list is marked:
                // a marked change has to be clicked on purpose.
                if hasSensitive {
                    Button(L(isRollback ? "configChange.rollBack" : "configChange.change")) { decide(true) }
                } else {
                    Button(L(isRollback ? "configChange.rollBack" : "configChange.change")) { decide(true) }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 540)
    }
}
