import Foundation

/// A plugin's `qduo-plugin.json`, checked (docs/plugin-system.html, section 4).
public struct PluginManifest: Equatable, Sendable {
    public static let fileName = "qduo-plugin.json"
    /// The plugin interface version this build of QDuo implements.
    public static let supportedAPIVersions: ClosedRange<Int> = 1...1

    public var id: PluginID
    public var name: LocalizedText
    public var version: SemanticVersion
    public var description: LocalizedText?
    public var author: String?
    public var runtime: Runtime
    public var conditionsFile: String?
    public var apiVersion: Int
    public var minQDuoVersion: SemanticVersion?
    public var permissions: Permissions
    public var preferences: [Preference]
    public var actions: [Action]
    public var translators: [Translator]
    /// Top-level keys this build does not know. Reported as warnings, kept here so
    /// `plugin validate --json` can list them.
    public var unknownKeys: [String]

    public enum Runtime: Equatable, Sendable {
        /// `main`: the CommonJS file, relative to the plugin folder.
        case js(main: String)
        /// `command`: executable and arguments, relative to the plugin folder;
        /// `requires`: command-line tools that must be on the plugin's PATH.
        case process(command: [String], requires: [String])

        public var isProcess: Bool { if case .process = self { return true }; return false }
    }

    public struct Action: Equatable, Sendable {
        public var id: String
        public var title: LocalizedText
        public var icon: Icon?
        /// The raw `when` tree; `Conditions.Condition.parse` reads it.
        public var when: JSONValue?
        /// When QDuo may recommend the action: `{"text": …, "rule": …}`, or false
        /// for never. The rule is a `when` tree without `js`.
        public var suggest: JSONValue?
        /// The part of the selection the action works on, as written;
        /// `Conditions.TakenPart.parse` reads it. Nil: the selection as it is.
        public var takes: JSONValue?
        public var timeoutSeconds: Int?
        public var longRunning: Bool
        /// Reached only from a button the plugin put under a result
        /// (`qduo.ui.addButton`): QDuo does not offer it for the ring, and a ring
        /// action pointing at it is not shown.
        public var buttonOnly: Bool

        /// Seconds of the plugin's own working time before the call times out
        /// (docs section 9, "超时"): the declared value, else the default.
        public var effectiveTimeoutSeconds: Int {
            timeoutSeconds ?? (longRunning ? ManifestLimits.defaultLongRunningTimeoutSeconds
                                           : ManifestLimits.defaultTimeoutSeconds)
        }
    }

    public enum Icon: Equatable, Sendable {
        case symbol(String)   // "symbol:character.bubble"
        case file(String)     // "icon.png", relative to the plugin folder
    }

    public struct Translator: Equatable, Sendable {
        public var id: String
        public var title: LocalizedText
        /// Language codes in the system's form ("zh", "zh-TW", "en-GB").
        public var languages: [String]
    }

    public struct Preference: Equatable, Sendable {
        public enum Kind: String, Sendable, CaseIterable {
            case string, text, number, boolean, choice, secret
        }
        public struct Choice: Equatable, Sendable {
            public var value: String
            public var title: LocalizedText
        }
        public var id: String
        public var kind: Kind
        public var title: LocalizedText
        public var description: LocalizedText?
        public var required: Bool
        public var defaultValue: JSONValue?
        public var choices: [Choice]
    }

    /// Every file the manifest points at, relative to the plugin folder and
    /// normalized (no leading "./", no "a/./b"), so it matches the keys of
    /// `InstalledPlugin.pinnedFiles`: `main` or `command[0]`, `conditions`, icon
    /// files. `runtime` keeps `command` exactly as written (it is run as given).
    public var referencedFiles: [String] {
        var files: [String] = []
        func add(_ path: String) {
            let normalized = ManifestPath.normalized(path)
            if !files.contains(normalized) { files.append(normalized) }
        }
        switch runtime {
        case .js(let main): add(main)
        case .process(let command, _): add(command[0])
        }
        if let conditionsFile { add(conditionsFile) }
        for action in actions {
            if case .file(let path) = action.icon { add(path) }
        }
        return files
    }
}

/// Limits on manifest values (docs sections 4 and 9).
public enum ManifestLimits {
    public static let defaultTimeoutSeconds = 60
    public static let timeoutRange = 1...300
    public static let defaultLongRunningTimeoutSeconds = 30 * 60
    public static let longRunningTimeoutRange = 1...7200
}

/// Reads and checks a manifest. Pure: it never touches the file system — the
/// checks that need the files (do they exist, are they executable, do the exports
/// match) live in `PluginStore` and `PluginJSRuntime`.
public struct ManifestReader: Sendable {
    /// QDuo's running version, for `minQDuoVersion`.
    public var qduoVersion: SemanticVersion
    /// QDuo's own URL schemes, which a plugin may not ask to open.
    public var ownURLSchemes: [String]

    public init(qduoVersion: SemanticVersion, ownURLSchemes: [String]) {
        self.qduoVersion = qduoVersion
        self.ownURLSchemes = ownURLSchemes
    }

    public struct Outcome: Sendable {
        /// Nil when any error was found.
        public var manifest: PluginManifest?
        /// Errors and warnings, in document order.
        public var issues: [ValidationIssue]
    }

    /// Read the bytes of `qduo-plugin.json`.
    public func read(_ data: Data) -> Outcome {
        do {
            return read(try JSONValue.parse(data))
        } catch JSONParseError.invalidJSON(let offset) {
            return Outcome(manifest: nil, issues: [ValidationIssue(.error, "", .invalidJSON, [offset].compactMap { $0 }.map(String.init))])
        } catch {
            return Outcome(manifest: nil, issues: [ValidationIssue(.error, "", .notUTF8)])
        }
    }

    /// Read an already-parsed document (the parser's own errors are the caller's).
    public func read(_ document: JSONValue) -> Outcome {
        var walk = ManifestWalk(reader: self)
        let manifest = walk.read(document)
        return Outcome(manifest: walk.issues.hasErrors ? nil : manifest, issues: walk.issues)
    }
}

/// Lexical checks on a path written in a manifest. The symlink-resolving check
/// is `PluginStore.PathGuard`; this one runs without a file system.
public enum ManifestPath {
    /// False for "", absolute paths, any `..` component, a leading `~`, a
    /// backslash, or a path whose first component starts with `_` (reserved).
    public static func isSafeRelative(_ path: String) -> Bool {
        problem(path) == nil
    }

    /// "./a/./b.js" → "a/b.js". Only for paths that passed `isSafeRelative`.
    public static func normalized(_ path: String) -> String {
        components(path).joined(separator: "/")
    }

    enum Problem: Equatable { case empty, outside, reserved }

    static func components(_ path: String) -> [Substring] {
        path.split(separator: "/", omittingEmptySubsequences: true).filter { $0 != "." }
    }

    /// Why `path` may not be used, or nil when it may.
    static func problem(_ path: String) -> Problem? {
        if path.isEmpty { return .empty }
        if path.hasPrefix("/") || path.hasPrefix("~") || path.contains("\\") || path.contains("\0") { return .outside }
        let parts = components(path)
        guard let first = parts.first, !parts.contains("..") else { return .outside }
        return first.hasPrefix("_") ? .reserved : nil
    }
}

// MARK: - The walk

/// One pass over a manifest document, collecting every issue.
struct ManifestWalk {
    let reader: ManifestReader
    var issues: [ValidationIssue] = []

    init(reader: ManifestReader) { self.reader = reader }

    static let knownKeys: Set<String> = [
        "$schema", "id", "name", "version", "description", "author", "runtime", "main", "command",
        "requires", "conditions", "apiVersion", "minQDuoVersion", "permissions", "preferences",
        "actions", "services",
    ]

    mutating func error(_ path: String, _ code: IssueCode, _ arguments: [String] = []) {
        issues.append(ValidationIssue(.error, path, code, arguments))
    }

    mutating func warnUnknown(_ object: [String: JSONValue], known: Set<String>, prefix: String) -> [String] {
        let unknown = object.keys.filter { !known.contains($0) }.sorted()
        for key in unknown { issues.append(ValidationIssue(.warning, prefix + key, .unknownField, [key])) }
        return unknown
    }

    // MARK: Typed reads. Each returns nil after reporting when the value is unusable.

    mutating func string(_ o: [String: JSONValue], _ key: String, at path: String, required: Bool) -> String? {
        guard let v = o[key] else {
            if required { error(path, .missingField) }
            return nil
        }
        guard case .string(let s) = v else { error(path, .wrongType, ["string", v.typeName]); return nil }
        return s
    }

    mutating func bool(_ o: [String: JSONValue], _ key: String, at path: String) -> Bool? {
        guard let v = o[key] else { return nil }
        guard case .bool(let b) = v else { error(path, .wrongType, ["boolean", v.typeName]); return nil }
        return b
    }

    mutating func integer(_ o: [String: JSONValue], _ key: String, at path: String, required: Bool) -> Int? {
        guard let v = o[key] else {
            if required { error(path, .missingField) }
            return nil
        }
        guard let n = v.intValue else { error(path, .wrongType, ["integer", v.typeName]); return nil }
        return n
    }

    mutating func text(_ o: [String: JSONValue], _ key: String, at path: String, required: Bool) -> LocalizedText? {
        guard let v = o[key] else {
            if required { error(path, .missingField) }
            return nil
        }
        let (text, found) = LocalizedText.read(v, path: path)
        issues += found
        return text
    }

    /// An array field. Missing → nil (and an issue when required).
    mutating func array(_ o: [String: JSONValue], _ key: String, at path: String, required: Bool = false) -> [JSONValue]? {
        guard let v = o[key] else {
            if required { error(path, .missingField) }
            return nil
        }
        guard case .array(let items) = v else { error(path, .wrongType, ["array", v.typeName]); return nil }
        return items
    }

    /// Every element must be a string; nil when any is not.
    mutating func strings(_ items: [JSONValue], at path: String) -> [String]? {
        var out: [String] = []
        var ok = true
        for (i, item) in items.enumerated() {
            if case .string(let s) = item { out.append(s) } else {
                error("\(path)[\(i)]", .wrongType, ["string", item.typeName])
                ok = false
            }
        }
        return ok ? out : nil
    }

    /// A path written in the manifest; nil after reporting when it is unusable.
    mutating func filePath(_ path: String, at location: String) -> String? {
        switch ManifestPath.problem(path) {
        case nil: return path
        case .empty: error(location, .emptyValue)
        case .outside: error(location, .pathOutsidePlugin, [path])
        case .reserved: error(location, .reservedFileName, [path])
        }
        return nil
    }

    mutating func identifier(_ o: [String: JSONValue], at path: String, seen: inout Set<String>) -> String? {
        guard let id = string(o, "id", at: "\(path).id", required: true) else { return nil }
        guard LocalIdentifier.isValid(id) else { error("\(path).id", .invalidIdentifier, [id]); return nil }
        guard seen.insert(id).inserted else { error("\(path).id", .duplicateIdentifier, [id]); return nil }
        return id
    }

    // MARK: The document

    mutating func read(_ document: JSONValue) -> PluginManifest? {
        guard case .object(let o) = document else {
            error("", .wrongType, ["object", document.typeName])
            return nil
        }

        var id: PluginID?
        if let text = string(o, "id", at: "id", required: true) {
            switch PluginID.parse(text) {
            case .success(let parsed): id = parsed
            case .failure(let problem): error("id", .invalidPluginID, [text, problem.rawValue])
            }
        }
        let name = text(o, "name", at: "name", required: true)
        var version: SemanticVersion?
        if let text = string(o, "version", at: "version", required: true) {
            version = SemanticVersion(text)
            if version == nil { error("version", .invalidVersion, [text]) }
        }
        let description = text(o, "description", at: "description", required: false)
        let author = string(o, "author", at: "author", required: false)

        let runtime = readRuntime(o)

        var conditionsFile: String?
        if let path = string(o, "conditions", at: "conditions", required: false) {
            conditionsFile = filePath(path, at: "conditions")
        }

        var apiVersion: Int?
        if let n = integer(o, "apiVersion", at: "apiVersion", required: true) {
            let supported = PluginManifest.supportedAPIVersions
            if supported.contains(n) { apiVersion = n } else {
                let range = supported.lowerBound == supported.upperBound
                    ? "\(supported.lowerBound)" : "\(supported.lowerBound)-\(supported.upperBound)"
                error("apiVersion", .unsupportedAPIVersion, [String(n), range])
            }
        }

        var minQDuoVersion: SemanticVersion?
        if let text = string(o, "minQDuoVersion", at: "minQDuoVersion", required: false) {
            if let v = SemanticVersion(text) {
                minQDuoVersion = v
                if reader.qduoVersion < v {
                    error("minQDuoVersion", .requiresNewerQDuo, [v.description, reader.qduoVersion.description])
                }
            } else {
                error("minQDuoVersion", .invalidVersion, [text])
            }
        }

        let (permissions, permissionIssues) = Permissions.read(o["permissions"], path: "permissions",
                                                               ownURLSchemes: reader.ownURLSchemes)
        issues += permissionIssues

        let preferences = readPreferences(o)
        let (actions, actionsGiven) = readActions(o)
        let (translators, translatorsGiven) = readServices(o)
        if !actionsGiven && !translatorsGiven { error("", .nothingProvided) }

        let unknownKeys = warnUnknown(o, known: ManifestWalk.knownKeys, prefix: "")

        guard let id, let name, let version, let runtime, let apiVersion else { return nil }
        return PluginManifest(
            id: id, name: name, version: version, description: description, author: author,
            runtime: runtime, conditionsFile: conditionsFile, apiVersion: apiVersion,
            minQDuoVersion: minQDuoVersion, permissions: permissions, preferences: preferences,
            actions: actions, translators: translators, unknownKeys: unknownKeys)
    }

    // MARK: Runtime

    mutating func readRuntime(_ o: [String: JSONValue]) -> PluginManifest.Runtime? {
        var kind: String?
        if let text = string(o, "runtime", at: "runtime", required: true) {
            if text == "js" || text == "process" { kind = text } else { error("runtime", .invalidRuntime, [text]) }
        }

        // `main`, `command` and `requires` are checked whatever the runtime is, so
        // a manifest with a broken runtime still gets its paths checked.
        var main: String?
        if let path = string(o, "main", at: "main", required: kind == "js") {
            main = filePath(path, at: "main")
            if kind == "process" { error("main", .runtimeFieldMismatch, ["process"]) }
        }

        var command: [String]?
        if let items = array(o, "command", at: "command", required: kind == "process") {
            if kind == "js" { error("command", .runtimeFieldMismatch, ["js"]) }
            if items.isEmpty {
                error("command", .emptyValue)
            } else if let parts = strings(items, at: "command"), filePath(parts[0], at: "command[0]") != nil {
                command = parts
            }
        }

        var requires: [String] = []
        if let items = array(o, "requires", at: "requires") {
            if kind == "js" { error("requires", .runtimeFieldMismatch, ["js"]) }
            for (i, tool) in (strings(items, at: "requires") ?? []).enumerated() {
                if tool.isEmpty || tool.contains("/") {
                    error("requires[\(i)]", tool.isEmpty ? .emptyValue : .invalidIdentifier, tool.isEmpty ? [] : [tool])
                } else {
                    requires.append(tool)
                }
            }
        }

        switch kind {
        case "js": return main.map { .js(main: $0) }
        case "process": return command.map { .process(command: $0, requires: requires) }
        default: return nil
        }
    }

    // MARK: Preferences

    mutating func readPreferences(_ o: [String: JSONValue]) -> [PluginManifest.Preference] {
        guard let items = array(o, "preferences", at: "preferences") else { return [] }
        var out: [PluginManifest.Preference] = []
        var seen = Set<String>()
        for (i, item) in items.enumerated() {
            let path = "preferences[\(i)]"
            guard case .object(let p) = item else { error(path, .wrongType, ["object", item.typeName]); continue }
            let before = issues.count
            let id = identifier(p, at: path, seen: &seen)
            var kind: PluginManifest.Preference.Kind?
            if let text = string(p, "type", at: "\(path).type", required: true) {
                kind = .init(rawValue: text)
                if kind == nil { error("\(path).type", .invalidPreferenceType, [text]) }
            }
            let title = text(p, "title", at: "\(path).title", required: true)
            let description = text(p, "description", at: "\(path).description", required: false)
            let required = bool(p, "required", at: "\(path).required") ?? false

            var choices: [PluginManifest.Preference.Choice] = []
            if kind == .choice {
                choices = readChoices(p, at: path)
            }
            var known: Set<String> = ["id", "type", "title", "description", "required", "default"]
            if kind == .choice || kind == nil { known.insert("values") }

            let defaultValue = p["default"]
            if let value = defaultValue, let kind {
                checkDefault(value, kind: kind, choices: choices, at: "\(path).default")
            }
            _ = warnUnknown(p, known: known, prefix: "\(path).")

            if !Array(issues[before...]).hasErrors, let id, let kind, let title {
                out.append(.init(id: id, kind: kind, title: title, description: description, required: required,
                                 defaultValue: defaultValue, choices: choices))
            }
        }
        return out
    }

    mutating func readChoices(_ p: [String: JSONValue], at path: String) -> [PluginManifest.Preference.Choice] {
        guard let values = array(p, "values", at: "\(path).values"), !values.isEmpty else {
            if p["values"] == nil || p["values"]?.arrayValue != nil { error("\(path).values", .choiceWithoutValues) }
            return []
        }
        var choices: [PluginManifest.Preference.Choice] = []
        var seen = Set<String>()
        for (j, entry) in values.enumerated() {
            let at = "\(path).values[\(j)]"
            guard case .object(let c) = entry else { error(at, .wrongType, ["object", entry.typeName]); continue }
            let value = string(c, "value", at: "\(at).value", required: true)
            let title = text(c, "title", at: "\(at).title", required: true)
            _ = warnUnknown(c, known: ["value", "title"], prefix: "\(at).")
            if let value, !seen.insert(value).inserted {
                error("\(at).value", .duplicateIdentifier, [value])
            } else if let value, let title {
                choices.append(.init(value: value, title: title))
            }
        }
        return choices
    }

    mutating func checkDefault(_ value: JSONValue, kind: PluginManifest.Preference.Kind,
                               choices: [PluginManifest.Preference.Choice], at path: String) {
        let expected: String
        switch kind {
        case .secret:
            error(path, .secretWithDefault)
            return
        case .string, .text, .choice: expected = "string"
        case .number: expected = "number"
        case .boolean: expected = "boolean"
        }
        guard value.typeName == expected else { error(path, .defaultWrongType, [expected, value.typeName]); return }
        if kind == .choice, !choices.isEmpty, case .string(let s) = value, !choices.contains(where: { $0.value == s }) {
            error(path, .defaultNotInChoices, [s])
        }
    }

    // MARK: Actions

    /// The actions, and whether the manifest offered any (so a broken action
    /// list does not also produce "provides nothing").
    mutating func readActions(_ o: [String: JSONValue]) -> ([PluginManifest.Action], Bool) {
        guard let v = o["actions"] else { return ([], false) }
        guard let items = array(o, "actions", at: "actions") else { return ([], true) }
        var out: [PluginManifest.Action] = []
        var seen = Set<String>()
        for (i, item) in items.enumerated() {
            let path = "actions[\(i)]"
            guard case .object(let a) = item else { error(path, .wrongType, ["object", item.typeName]); continue }
            let before = issues.count
            let id = identifier(a, at: path, seen: &seen)
            let title = text(a, "title", at: "\(path).title", required: true)
            var icon: PluginManifest.Icon?
            if let text = string(a, "icon", at: "\(path).icon", required: false) {
                icon = readIcon(text, at: "\(path).icon")
            }
            let longRunning = bool(a, "longRunning", at: "\(path).longRunning") ?? false
            let buttonOnly = bool(a, "buttonOnly", at: "\(path).buttonOnly") ?? false
            let timeout = integer(a, "timeoutSeconds", at: "\(path).timeoutSeconds", required: false)
            if let timeout {
                let range = longRunning ? ManifestLimits.longRunningTimeoutRange : ManifestLimits.timeoutRange
                if !range.contains(timeout) {
                    error("\(path).timeoutSeconds", .timeoutOutOfRange,
                          [String(timeout), String(range.lowerBound), String(range.upperBound)])
                }
            }
            var when = a["when"]
            if when == .null { when = nil }
            let suggest = readSuggest(a["suggest"], at: "\(path).suggest")
            var takes = a["takes"]
            if takes == .null { takes = nil }
            _ = warnUnknown(a, known: ["id", "title", "icon", "when", "suggest", "takes", "timeoutSeconds", "longRunning", "buttonOnly"],
                            prefix: "\(path).")
            if !Array(issues[before...]).hasErrors, let id, let title {
                out.append(.init(id: id, title: title, icon: icon, when: when, suggest: suggest, takes: takes, timeoutSeconds: timeout,
                                 longRunning: longRunning, buttonOnly: buttonOnly))
            }
        }
        return (out, !items.isEmpty || v.arrayValue == nil)
    }

    /// `false`, or an object with a sentence and a rule. The rule itself is
    /// checked where `when` is.
    mutating func readSuggest(_ value: JSONValue?, at path: String) -> JSONValue? {
        guard let value, value != .null else { return nil }
        if value == .bool(false) { return value }
        guard case .object(let o) = value else { error(path, .wrongType, ["object or false", value.typeName]); return nil }
        _ = warnUnknown(o, known: ["text", "rule", "examples"], prefix: "\(path).")
        _ = text(o, "text", at: "\(path).text", required: false)
        // A plugin may not have the selection sent to a decision model, so a
        // sentence alone would never recommend anything.
        if o["rule"] == nil { error("\(path).rule", .missingField) }
        return value
    }

    mutating func readIcon(_ text: String, at path: String) -> PluginManifest.Icon? {
        if text.hasPrefix("symbol:") {
            let name = String(text.dropFirst("symbol:".count))
            if name.isEmpty { error(path, .emptyValue); return nil }
            return .symbol(name)
        }
        guard let file = filePath(text, at: path) else { return nil }
        guard file.lowercased().hasSuffix(".png") else { error(path, .iconInvalid, [file, "png-only"]); return nil }
        return .file(file)
    }

    // MARK: Services

    mutating func readServices(_ o: [String: JSONValue]) -> ([PluginManifest.Translator], Bool) {
        guard let v = o["services"] else { return ([], false) }
        guard case .object(let services) = v else {
            error("services", .wrongType, ["object", v.typeName])
            return ([], true)
        }
        _ = warnUnknown(services, known: ["translators"], prefix: "services.")
        guard let t = services["translators"] else { return ([], false) }
        guard let items = array(services, "translators", at: "services.translators") else { return ([], true) }
        var out: [PluginManifest.Translator] = []
        var seen = Set<String>()
        for (i, item) in items.enumerated() {
            let path = "services.translators[\(i)]"
            guard case .object(let tr) = item else { error(path, .wrongType, ["object", item.typeName]); continue }
            let before = issues.count
            let id = identifier(tr, at: path, seen: &seen)
            let title = text(tr, "title", at: "\(path).title", required: true)
            var languages: [String] = []
            if let list = array(tr, "languages", at: "\(path).languages", required: true) {
                if list.isEmpty { error("\(path).languages", .emptyValue) }
                for (j, code) in (strings(list, at: "\(path).languages") ?? []).enumerated() {
                    if LanguageCode.isValid(code) {
                        if !languages.contains(code) { languages.append(code) }
                    } else {
                        error("\(path).languages[\(j)]", .invalidLanguageCode, [code])
                    }
                }
            }
            _ = warnUnknown(tr, known: ["id", "title", "languages"], prefix: "\(path).")
            if !Array(issues[before...]).hasErrors, let id, let title {
                out.append(.init(id: id, title: title, languages: languages))
            }
        }
        return (out, !items.isEmpty || t.arrayValue == nil)
    }
}

/// Language codes in the form the system uses: a 2–3 letter language
/// ("zh", "yue"), optionally a script ("zh-Hans") and/or a region ("zh-TW",
/// "es-419").
public enum LanguageCode {
    public static func isValid(_ code: String) -> Bool {
        var parts = ArraySlice(code.split(separator: "-", omittingEmptySubsequences: false))
        guard let language = parts.popFirst(), (2...3).contains(language.count),
              language.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) }) else { return false }
        if let script = parts.first, script.count == 4, script.first!.isUppercase,
           script.allSatisfy(\.isASCIILetter), script.dropFirst().allSatisfy(\.isLowercase) {
            parts = parts.dropFirst()
        }
        if let region = parts.first {
            let isLetters = region.count == 2 && region.unicodeScalars.allSatisfy { ("A"..."Z").contains($0) }
            let isDigits = region.count == 3 && region.allSatisfy(\.isASCIIDigit)
            guard isLetters || isDigits else { return false }
            parts = parts.dropFirst()
        }
        return parts.isEmpty
    }
}
