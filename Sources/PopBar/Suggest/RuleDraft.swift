import Foundation

/// A condition as the rule editor shows it: a flat list of tests, all of which
/// (or any of which) must hold. Most conditions people write are this; one that
/// is not (a group inside a group, a plugin's own function) is edited as text.
struct RuleDraft: Equatable {

    enum Test: String, CaseIterable, Identifiable {
        case lang, `is`, has, length, lines, script, editable, app, link, regex
        var id: String { rawValue }
    }

    struct Row: Identifiable, Equatable {
        var id = UUID()
        var test: Test
        /// "is not", "does not contain"…
        var negated = false
        /// `lang`, `is`, `has`, `script`, `app`: what it may be, any of them.
        var values: [String] = []
        /// `script`: nothing but these.
        var only = false
        /// `length`, `lines`.
        var min: Int?
        var max: Int?
        /// `link`, `editable`.
        var flag = true
        /// `regex`.
        var pattern = ""
        var ignoresCase = false

        /// Two rows that say the same thing, whatever their ids.
        func says(_ other: Row) -> Bool {
            var same = other
            same.id = id
            return same == self
        }

        /// Filled in enough to be a condition.
        var isComplete: Bool {
            switch test {
            case .lang, .is, .has, .script, .app: return !values.isEmpty
            case .length, .lines: return (min != nil || max != nil) && (min ?? 0) <= (max ?? .max)
            case .link, .editable: return true
            case .regex: return !pattern.isEmpty && (try? NSRegularExpression(pattern: pattern)) != nil
            }
        }

        /// What a new row of this kind starts as.
        static func new(_ test: Test) -> Row {
            var row = Row(test: test)
            switch test {
            case .lang: row.values = ["en"]
            case .is, .has: row.values = ["url"]
            case .script: row.values = ["han"]
            case .length: row.max = 30
            case .lines: row.max = 1
            case .app, .link, .editable, .regex: break
            }
            return row
        }
    }

    var matchesAny = false
    var rows: [Row] = []

    init(matchesAny: Bool = false, rows: [Row] = []) {
        self.matchesAny = matchesAny
        self.rows = rows
    }

    // MARK: - From a condition

    /// Nil when the condition does not fit in a flat list. Nil stands for no
    /// condition: an empty list.
    init?(_ rule: JSONValue?) {
        guard let rule else { self.init(); return }
        if case .object(let object) = rule, object.count == 1, let any = object["any"] {
            guard let items = any.arrayValue, !items.isEmpty else { return nil }
            var rows: [Row] = []
            for item in items {
                guard let one = Self.rows(item), one.count == 1 else { return nil }
                rows += one
            }
            self.init(matchesAny: true, rows: rows)
        } else {
            guard let rows = Self.rows(rule), !rows.isEmpty else { return nil }
            self.init(rows: rows)
        }
    }

    /// The rows of a condition that is "all of" single tests; nil otherwise.
    private static func rows(_ rule: JSONValue) -> [Row]? {
        switch rule {
        case .array(let items):
            return collected(items.map(rows))
        case .object(let object):
            return collected(object.keys.sorted().map { key -> [Row]? in
                let value = object[key]!
                switch key {
                case "all":
                    guard case .array = value else { return nil }
                    return rows(value)
                case "not":
                    guard let inner = rows(value), inner.count == 1 else { return nil }
                    return [inner[0].inverted]
                default:
                    return row(key, value).map { [$0] }
                }
            })
        default:
            return nil
        }
    }

    private static func collected(_ parts: [[Row]?]) -> [Row]? {
        parts.contains { $0 == nil } ? nil : parts.flatMap { $0 ?? [] }
    }

    private static func row(_ key: String, _ value: JSONValue) -> Row? {
        guard let test = Test(rawValue: key) else { return nil }
        var row = Row(test: test)
        switch test {
        case .lang, .is, .has, .app:
            guard let values = strings(value) else { return nil }
            row.values = values
        case .script:
            if let object = value.objectValue {
                guard Set(object.keys).isSubset(of: ["of", "only"]), let values = object["of"].flatMap(strings) else { return nil }
                row.values = values
                row.only = object["only"]?.boolValue ?? false
            } else {
                guard let values = strings(value) else { return nil }
                row.values = values
            }
        case .length, .lines:
            guard let object = value.objectValue, Set(object.keys).isSubset(of: ["min", "max"]) else { return nil }
            row.min = object["min"]?.doubleValue.map { Int($0) }
            row.max = object["max"]?.doubleValue.map { Int($0) }
        case .link, .editable:
            guard case .bool(let flag) = value else { return nil }
            row.flag = flag
        case .regex:
            if let object = value.objectValue {
                guard Set(object.keys).isSubset(of: ["pattern", "flags"]), let pattern = object["pattern"]?.stringValue else { return nil }
                row.pattern = pattern
                row.ignoresCase = object["flags"]?.stringValue == "i"
            } else {
                guard case .string(let pattern) = value else { return nil }
                row.pattern = pattern
            }
        }
        return row.isComplete ? row : nil
    }

    private static func strings(_ value: JSONValue) -> [String]? {
        switch value {
        case .string(let one): return [one]
        case .array(let items):
            let all = items.compactMap { item -> String? in if case .string(let s) = item { return s }; return nil }
            return all.count == items.count && !all.isEmpty ? all : nil
        default: return nil
        }
    }

    // MARK: - To a condition

    /// Nil when nothing is filled in. Rows that are not complete are left out.
    var rule: JSONValue? {
        let complete = rows.filter(\.isComplete)
        guard !complete.isEmpty else { return nil }
        let parts = complete.map(\.json)
        if complete.count == 1 { return .object(parts[0]) }
        if matchesAny { return .object(["any": .array(parts.map(JSONValue.object))]) }
        // One object reads best; two tests of the same name need a list.
        let keys = parts.flatMap(\.keys)
        if Set(keys).count == keys.count { return .object(parts.reduce(into: [:]) { $0.merge($1) { a, _ in a } }) }
        return .array(parts.map(JSONValue.object))
    }
}

private extension RuleDraft.Row {

    var inverted: Self {
        var other = self
        switch test {
        case .link, .editable: other.flag.toggle()
        default: other.negated.toggle()
        }
        return other
    }

    var json: [String: JSONValue] {
        let value: JSONValue
        switch test {
        case .lang, .is, .has, .app: value = list
        case .script: value = only ? .object(["of": .array(values.map(JSONValue.string)), "only": true]) : list
        case .length, .lines:
            var bounds: [String: JSONValue] = [:]
            bounds["min"] = min.map { .number(Double($0)) }
            bounds["max"] = max.map { .number(Double($0)) }
            value = .object(bounds)
        case .link, .editable: value = .bool(flag)
        case .regex: value = ignoresCase ? .object(["pattern": .string(pattern), "flags": "i"]) : .string(pattern)
        }
        return negated ? ["not": .object([test.rawValue: value])] : [test.rawValue: value]
    }

    private var list: JSONValue { values.count == 1 ? .string(values[0]) : .array(values.map(JSONValue.string)) }
}
