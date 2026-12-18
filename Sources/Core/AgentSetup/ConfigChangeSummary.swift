import Foundation

/// What a new config changes compared with the one in use, as a list a person
/// can read before agreeing to it. The app shows it in the window that asks
/// whether to replace the config (`ConfigChangeWindow`); nothing here knows
/// about windows or languages, so it is tested on its own. The words a person
/// sees — "Result font size" for `popup.resultFontSize` — are chosen by the
/// window, from `ConfigChangeNames`.
///
///     actions            → matched by id, wherever they sit (ring or group).
///                          A group and an action are told apart: a group is an
///                          entry of kind `group`.
///                          added (with what is in it), removed, changed (each
///                          field, before and after), reordered
///     speech.readers     → matched by id the same way
///     every other key    → one line per value that differs, by its path,
///                          before and after
///     `$schema`          → not a setting; ignored
///
/// A line is `sensitive` when it changes where something is sent or what runs
/// on this Mac: a service address (the API key in the Keychain goes there), an
/// action's URL, a script. The window marks those and shows their content.
struct ConfigChangeSummary: Equatable {

    enum Kind: String, Equatable { case added, removed, changed }

    enum Subject: Equatable {
        /// An action, by its title; `group` is the group it sits in, if any.
        case action(title: String, group: String?)
        /// A group, by its title, and how many actions it holds.
        case group(title: String, actions: Int)
        /// The order of the actions, or which group they are in.
        case actionOrder
        /// A speech reader, by its name.
        case reader(name: String)
        /// Any other value, by its path in the file (`popup.style`).
        case setting(path: String)
    }

    /// One field of an action or a reader, before and after. `old` is nil when
    /// the field is new (or the whole entry is), `new` when it was removed.
    struct Field: Equatable {
        let name: String
        var old: JSONValue?
        var new: JSONValue?

        var sensitive: Bool { ConfigChangeSummary.isSensitive(name) }
    }

    struct Line: Equatable {
        let kind: Kind
        let subject: Subject
        /// A changed action, group or reader: the fields that differ.
        /// An added one: every field it has (the window picks what to show).
        var fields: [Field] = []
        /// A setting: the value before and after.
        var old: JSONValue?
        var new: JSONValue?
        var sensitive = false
    }

    let lines: [Line]
    /// Reader ids and their names, from both configs, so `speech.defaultReader`
    /// and an action's `reader` can be shown by name.
    var readerNames: [String: String] = [:]

    var isEmpty: Bool { lines.isEmpty }
    var hasSensitive: Bool { lines.contains(where: \.sensitive) }

    // MARK: - Building

    static func between(_ old: JSONValue, _ new: JSONValue) -> ConfigChangeSummary {
        var lines: [Line] = []
        let actionsBefore = flattenActions(old[path: "actions"])
        let actionsAfter = flattenActions(new[path: "actions"])
        lines += entryLines(old: actionsBefore, new: actionsAfter)
        if !lines.contains(where: { $0.kind != .changed }) {
            // The same actions on both sides: were they moved?
            let before = actionsBefore.map { "\($0.group ?? "")/\($0.key)" }
            let after = actionsAfter.map { "\($0.group ?? "")/\($0.key)" }
            if before != after { lines.append(Line(kind: .changed, subject: .actionOrder)) }
        }
        lines += entryLines(old: readers(old), new: readers(new))
        lines += settingLines(old: old, new: new, path: "")

        var names: [String: String] = [:]
        for entry in readers(old) + readers(new) { names[entry.key] = entry.label }
        return ConfigChangeSummary(lines: lines, readerNames: names)
    }

    /// A keyed entry of a list: an action, a group or a reader.
    private struct Entry {
        let key: String
        let label: String
        /// The group an action sits in.
        let group: String?
        /// For a group: how many actions it holds. nil for anything else.
        let children: Int?
        let isReader: Bool
        /// The entry's own fields (a group's `children` are entries of their own).
        let fields: [String: JSONValue]

        var subject: Subject {
            if isReader { return .reader(name: label) }
            if let children { return .group(title: label, actions: children) }
            return .action(title: label, group: group)
        }
    }

    private static func flattenActions(_ value: JSONValue?) -> [Entry] {
        var entries: [Entry] = []
        for (index, action) in (value?.arrayValue ?? []).enumerated() {
            guard let object = action.objectValue else { continue }
            let children = object["children"]?.arrayValue ?? []
            // A group: of kind `group`, or an action that holds others (a
            // group that also runs when clicked).
            let isGroup = object["kind"]?.stringValue == "group" || !children.isEmpty
            let top = entry(object, fallbackKey: "#\(index)", group: nil, children: isGroup ? children.count : nil)
            entries.append(top)
            for (childIndex, child) in children.enumerated() {
                guard let childObject = child.objectValue else { continue }
                entries.append(entry(childObject, fallbackKey: "#\(index).\(childIndex)", group: top.label, children: nil))
            }
        }
        return entries
    }

    private static func entry(_ object: [String: JSONValue], fallbackKey: String, group: String?,
                              children: Int?, isReader: Bool = false) -> Entry {
        var fields = object
        fields["children"] = nil
        let id = object["id"]?.stringValue ?? ""
        let title = object["title"]?.stringValue ?? object["name"]?.stringValue ?? ""
        return Entry(key: id.isEmpty ? fallbackKey : id, label: title.isEmpty ? (id.isEmpty ? fallbackKey : id) : title,
                     group: group, children: children, isReader: isReader, fields: fields)
    }

    private static func readers(_ document: JSONValue) -> [Entry] {
        (document[path: "speech.readers"]?.arrayValue ?? []).enumerated().compactMap { index, reader in
            reader.objectValue.map { entry($0, fallbackKey: "#\(index)", group: nil, children: nil, isReader: true) }
        }
    }

    private static func entryLines(old: [Entry], new: [Entry]) -> [Line] {
        var lines: [Line] = []
        let before = Dictionary(old.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let after = Dictionary(new.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        for entry in new {
            guard let was = before[entry.key] else {
                let fields = entry.fields.keys.sorted().map { Field(name: $0, old: nil, new: entry.fields[$0]) }
                lines.append(Line(kind: .added, subject: entry.subject, fields: fields,
                                  sensitive: fields.contains(where: \.sensitive)))
                continue
            }
            let changed = Set(was.fields.keys).union(entry.fields.keys).sorted()
                .filter { was.fields[$0] != entry.fields[$0] }
                .map { Field(name: $0, old: was.fields[$0], new: entry.fields[$0]) }
            if !changed.isEmpty {
                lines.append(Line(kind: .changed, subject: entry.subject, fields: changed,
                                  sensitive: changed.contains(where: \.sensitive)))
            }
        }
        for entry in old where after[entry.key] == nil {
            lines.append(Line(kind: .removed, subject: entry.subject))
        }
        return lines
    }

    /// Every value outside `actions` and `speech.readers` that differs, one
    /// line per path. Objects are walked; a list is compared as a whole.
    private static func settingLines(old: JSONValue?, new: JSONValue?, path: String) -> [Line] {
        if path == "actions" || path == "speech.readers" || path == "$schema" { return [] }
        if old == new { return [] }
        let oldObject = old?.objectValue
        let newObject = new?.objectValue
        if oldObject != nil || newObject != nil, (old == nil || oldObject != nil), (new == nil || newObject != nil) {
            let keys = Set((oldObject ?? [:]).keys).union((newObject ?? [:]).keys).sorted()
            return keys.flatMap { key in
                settingLines(old: oldObject?[key], new: newObject?[key], path: path.isEmpty ? key : "\(path).\(key)")
            }
        }
        let kind: Kind = old == nil ? .added : (new == nil ? .removed : .changed)
        let name = path.split(separator: ".").last.map(String.init) ?? path
        // A plugin's preferences can change where it sends the text (a server
        // address) and its switch whether it runs: always marked
        // (docs/plugin-system.html, section 9).
        let plugin = path.hasPrefix("plugins.")
        return [Line(kind: kind, subject: .setting(path: path), old: old, new: new, sensitive: plugin || isSensitive(name))]
    }

    /// A service address, an action's URL or a script: where something is sent,
    /// or what runs on this Mac.
    static func isSensitive(_ key: String) -> Bool {
        let key = key.lowercased()
        return key.hasSuffix("url") || key == "endpoint" || key == "script"
    }

    /// A value as short text, for a value the window has no better words for.
    static func short(_ value: JSONValue) -> String {
        // The cases themselves, not `stringValue` and friends: those convert
        // between types, and `"1"` and `1` must not look the same here.
        switch value {
        case .null: return "null"
        case .bool(let bool): return bool ? "true" : "false"
        case .string(let string):
            return "\"" + (string.count > 60 ? String(string.prefix(60)) + "…" : string) + "\""
        case .number(let number):
            return number.isFinite && number == number.rounded() && abs(number) < 1e15
                ? String(Int64(number)) : String(number)
        case .array(let array): return "[\(array.count)]"
        case .object: return "{…}"
        }
    }
}
