import Foundation
import PluginModel

/// "When to show this action" (docs/plugin-system.html, section 9;
/// docs/research-conditional-actions.html, section 5).
///
/// A small tree: leaves are single tests, `all` / `any` / `not` combine them.
/// Used by plugin actions AND ordinary actions (user decision, 2026-12-17); only
/// plugin actions may use the `js` leaf.
public indirect enum Condition: Equatable, Sendable {
    case all([Condition])
    case any([Condition])
    case not(Condition)

    /// The selection is in one of these languages (BCP-47: "en", "ja", "zh",
    /// "zh-Hans"). "zh" matches both scripts; "zh-Hans"/"zh-Hant" match one.
    case lang([String])
    /// The selection uses one of these scripts; with `only`, it uses nothing but
    /// them (ignoring digits, spaces and punctuation).
    case script([TextScript], only: Bool)
    /// The WHOLE selection is one of these kinds.
    case isKind([TextKind])
    /// The selection CONTAINS one of these kinds.
    case hasKind([TextKind])
    case regex(pattern: String, caseInsensitive: Bool)
    /// Character count (grapheme clusters), bounds inclusive.
    case length(min: Int?, max: Int?)
    case lines(min: Int?, max: Int?)
    /// The frontmost app is one of these bundle ids.
    case app([String])
    /// The selection carries a link (in the text or resolved by QDuo).
    case link(Bool)
    /// The selection is in a place that can be typed into, so it can be rewritten.
    case editable(Bool)
    /// A function exported by the plugin's `conditions.js`.
    case js(String)

    /// Every `js` function name used anywhere in the tree.
    public var jsFunctionNames: Set<String> {
        switch self {
        case .all(let children), .any(let children): return children.reduce(into: []) { $0.formUnion($1.jsFunctionNames) }
        case .not(let child): return child.jsFunctionNames
        case .js(let name): return [name]
        case .lang, .script, .isKind, .hasKind, .regex, .length, .lines, .app, .link, .editable: return []
        }
    }
}

public enum TextScript: String, Sendable, CaseIterable {
    case han, kana, hiragana, katakana, hangul, latin, cyrillic
}

public enum TextKind: String, Sendable, CaseIterable {
    case url, email, phone, date, address, path, number
    /// Told from the text's shape (`TextShape`).
    case math, json, code
}

/// Reads a `when` value.
///
/// Forms (all errors are collected, with paths):
///  - an array = `all` of its elements;
///  - an object with one key = that leaf or combinator;
///  - an object with several keys = `all` of them, in key order;
///  - `all` / `any`: an array (empty is an error); `not`: one condition;
///  - `lang`, `app`, `is`, `has`: a string or a non-empty array of strings;
///  - `script`: a string, an array, or `{"of": [...], "only": true}`;
///  - `regex`: a pattern string, or `{"pattern": "...", "flags": "i"}`;
///  - `length`, `lines`: `{"min": n, "max": n}` with at least one bound, both ≥ 0, min ≤ max;
///  - `link`, `editable`: a boolean; `js`: a function name.
public struct ConditionParser: Sendable {
    /// False for ordinary (non-plugin) actions: `js` leaves are an error.
    public var allowJS: Bool
    /// When known (the plugin's conditions.js was loaded), `js` names not in this
    /// set are an error. Nil = not checked here.
    public var knownJSFunctions: Set<String>?

    public init(allowJS: Bool, knownJSFunctions: Set<String>? = nil) {
        self.allowJS = allowJS
        self.knownJSFunctions = knownJSFunctions
    }

    public func parse(_ value: JSONValue, path: String) -> (Condition?, [ValidationIssue]) {
        var walk = ConditionWalk(parser: self)
        let condition = walk.node(value, path: path)
        return walk.issues.hasErrors ? (nil, walk.issues) : (condition, walk.issues)
    }
}

// MARK: - The walk

struct ConditionWalk {
    let parser: ConditionParser
    var issues: [ValidationIssue] = []

    init(parser: ConditionParser) { self.parser = parser }

    mutating func error(_ path: String, _ code: IssueCode, _ arguments: [String] = []) {
        issues.append(ValidationIssue(.error, path, code, arguments))
    }

    mutating func invalid(_ path: String, _ reason: String) {
        error(path, .invalidCondition, [reason])
    }

    /// A whole condition: an array (all), or an object of one or more tests.
    mutating func node(_ value: JSONValue, path: String) -> Condition? {
        switch value {
        case .array(let items):
            if items.isEmpty { error(path, .emptyValue); return nil }
            return children(items, path: path).map(Condition.all)
        case .object(let tests):
            if tests.isEmpty { error(path, .emptyValue); return nil }
            let keys = tests.keys.sorted()
            var parsed: [Condition] = []
            var ok = true
            for key in keys {
                if let c = test(key, tests[key]!, path: "\(path).\(key)") { parsed.append(c) } else { ok = false }
            }
            guard ok else { return nil }
            return parsed.count == 1 ? parsed[0] : .all(parsed)
        default:
            error(path, .wrongType, ["object or array", value.typeName])
            return nil
        }
    }

    mutating func children(_ items: [JSONValue], path: String) -> [Condition]? {
        var out: [Condition] = []
        var ok = true
        for (i, item) in items.enumerated() {
            if let c = node(item, path: "\(path)[\(i)]") { out.append(c) } else { ok = false }
        }
        return ok ? out : nil
    }

    mutating func test(_ key: String, _ value: JSONValue, path: String) -> Condition? {
        switch key {
        case "all", "any":
            guard case .array(let items) = value else { error(path, .wrongType, ["array", value.typeName]); return nil }
            if items.isEmpty { error(path, .emptyValue); return nil }
            return children(items, path: path).map { key == "all" ? .all($0) : .any($0) }
        case "not":
            return node(value, path: path).map(Condition.not)
        case "lang":
            return stringList(value, path: path) { walk, code, at in
                if LanguageCode.isValid(code) { return code }
                walk.error(at, .invalidLanguageCode, [code])
                return nil
            }.map(Condition.lang)
        case "app":
            return stringList(value, path: path) { _, id, _ in id }.map(Condition.app)
        case "is", "has":
            return stringList(value, path: path) { walk, name, at in
                if let kind = TextKind(rawValue: name) { return kind }
                walk.invalid(at, "unknown kind: \(name)")
                return nil
            }.map { key == "is" ? .isKind($0) : .hasKind($0) }
        case "script":
            return script(value, path: path)
        case "regex":
            return regex(value, path: path)
        case "length", "lines":
            guard let (min, max) = bounds(value, path: path) else { return nil }
            return key == "length" ? .length(min: min, max: max) : .lines(min: min, max: max)
        case "link":
            guard case .bool(let b) = value else { error(path, .wrongType, ["boolean", value.typeName]); return nil }
            return .link(b)
        case "editable":
            guard case .bool(let b) = value else { error(path, .wrongType, ["boolean", value.typeName]); return nil }
            return .editable(b)
        case "js":
            return js(value, path: path)
        default:
            invalid(path, "unknown test: \(key)")
            return nil
        }
    }

    /// A string, or a non-empty array of strings, each passed through `convert`
    /// (which reports its own problems and returns nil).
    mutating func stringList<T>(_ value: JSONValue, path: String,
                                _ convert: (inout ConditionWalk, String, String) -> T?) -> [T]? {
        let entries: [(String, String)]
        switch value {
        case .string(let s):
            entries = [(s, path)]
        case .array(let items):
            if items.isEmpty { error(path, .emptyValue); return nil }
            var collected: [(String, String)] = []
            var ok = true
            for (i, item) in items.enumerated() {
                if case .string(let s) = item { collected.append((s, "\(path)[\(i)]")) } else {
                    error("\(path)[\(i)]", .wrongType, ["string", item.typeName])
                    ok = false
                }
            }
            guard ok else { return nil }
            entries = collected
        default:
            error(path, .wrongType, ["string or array", value.typeName])
            return nil
        }
        var out: [T] = []
        var ok = true
        for (text, at) in entries {
            if text.isEmpty { error(at, .emptyValue); ok = false; continue }
            if let converted = convert(&self, text, at) { out.append(converted) } else { ok = false }
        }
        return ok ? out : nil
    }

    mutating func script(_ value: JSONValue, path: String) -> Condition? {
        var only = false
        var list = value
        var listPath = path
        if case .object(let o) = value {
            for key in o.keys.sorted() where key != "of" && key != "only" {
                issues.append(ValidationIssue(.warning, "\(path).\(key)", .unknownField, [key]))
            }
            if let v = o["only"] {
                guard case .bool(let b) = v else { error("\(path).only", .wrongType, ["boolean", v.typeName]); return nil }
                only = b
            }
            guard let of = o["of"] else { error("\(path).of", .missingField); return nil }
            list = of
            listPath = "\(path).of"
        }
        return stringList(list, path: listPath) { walk, name, at in
            if let s = TextScript(rawValue: name) { return s }
            walk.invalid(at, "unknown script: \(name)")
            return nil
        }.map { .script($0, only: only) }
    }

    mutating func regex(_ value: JSONValue, path: String) -> Condition? {
        var pattern: String
        var patternPath = path
        var caseInsensitive = false
        switch value {
        case .string(let s):
            pattern = s
        case .object(let o):
            for key in o.keys.sorted() where key != "pattern" && key != "flags" {
                issues.append(ValidationIssue(.warning, "\(path).\(key)", .unknownField, [key]))
            }
            patternPath = "\(path).pattern"
            guard let p = o["pattern"] else { error(patternPath, .missingField); return nil }
            guard case .string(let s) = p else { error(patternPath, .wrongType, ["string", p.typeName]); return nil }
            pattern = s
            if let f = o["flags"] {
                guard case .string(let flags) = f else { error("\(path).flags", .wrongType, ["string", f.typeName]); return nil }
                let unsupported = flags.filter { $0 != "i" }
                if !unsupported.isEmpty { invalid("\(path).flags", "unsupported flags: \(unsupported)"); return nil }
                caseInsensitive = !flags.isEmpty
            }
        default:
            error(path, .wrongType, ["string or object", value.typeName])
            return nil
        }
        if pattern.isEmpty { error(patternPath, .emptyValue); return nil }
        guard (try? NSRegularExpression(pattern: pattern)) != nil else {
            error(patternPath, .invalidRegex, [pattern])
            return nil
        }
        return .regex(pattern: pattern, caseInsensitive: caseInsensitive)
    }

    mutating func bounds(_ value: JSONValue, path: String) -> (Int?, Int?)? {
        guard case .object(let o) = value else { error(path, .wrongType, ["object", value.typeName]); return nil }
        for key in o.keys.sorted() where key != "min" && key != "max" {
            issues.append(ValidationIssue(.warning, "\(path).\(key)", .unknownField, [key]))
        }
        var ok = true
        func bound(_ key: String, _ walk: inout ConditionWalk) -> Int? {
            guard let v = o[key] else { return nil }
            guard let n = v.intValue else {
                walk.error("\(path).\(key)", .wrongType, ["integer", v.typeName]); ok = false; return nil
            }
            if n < 0 { walk.invalid("\(path).\(key)", "must be ≥ 0"); ok = false; return nil }
            return n
        }
        let min = bound("min", &self)
        let max = bound("max", &self)
        guard ok else { return nil }
        if min == nil && max == nil { invalid(path, "needs min or max"); return nil }
        if let min, let max, min > max { invalid(path, "min > max"); return nil }
        return (min, max)
    }

    mutating func js(_ value: JSONValue, path: String) -> Condition? {
        guard parser.allowJS else { error(path, .jsConditionNotAllowed); return nil }
        guard case .string(let name) = value else { error(path, .wrongType, ["string", value.typeName]); return nil }
        guard LocalIdentifier.isValid(name) else { error(path, .invalidIdentifier, [name]); return nil }
        if let known = parser.knownJSFunctions, !known.contains(name) {
            error(path, .jsConditionUnknownFunction, [name])
            return nil
        }
        return .js(name)
    }
}
