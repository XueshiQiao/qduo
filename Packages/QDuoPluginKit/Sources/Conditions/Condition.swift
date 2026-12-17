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
    /// A function exported by the plugin's `conditions.js`.
    case js(String)

    /// Every `js` function name used anywhere in the tree.
    public var jsFunctionNames: Set<String> { unimplemented() }
}

public enum TextScript: String, Sendable, CaseIterable {
    case han, kana, hiragana, katakana, hangul, latin, cyrillic
}

public enum TextKind: String, Sendable, CaseIterable {
    case url, email, phone, date, address, path, number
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
///  - `link`: a boolean; `js`: a function name.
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
        unimplemented()
    }
}
