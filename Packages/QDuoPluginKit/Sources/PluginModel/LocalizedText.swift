/// A manifest string that is either one plain string or a table keyed by language
/// ("en", "zh-Hans", "zh-Hant"…).
public struct LocalizedText: Equatable, Sendable {
    /// Language tag → text. A plain string is stored under `""`.
    public private(set) var values: [String: String]

    public init(_ plain: String) { values = ["": plain] }
    public init(table: [String: String]) { values = table }

    /// Read from a manifest value. A string, or an object of strings. An empty
    /// object, an empty string, or a non-string entry is reported at `path`.
    public static func read(_ value: JSONValue, path: String) -> (LocalizedText?, [ValidationIssue]) {
        switch value {
        case .string(let s):
            if s.isEmpty { return (nil, [ValidationIssue(.error, path, .emptyValue)]) }
            return (LocalizedText(s), [])
        case .object(let table):
            if table.isEmpty { return (nil, [ValidationIssue(.error, path, .emptyValue)]) }
            var issues: [ValidationIssue] = []
            var values: [String: String] = [:]
            for key in table.keys.sorted() {
                switch table[key]! {
                case .string(let s) where !s.isEmpty: values[key] = s
                case .string: issues.append(ValidationIssue(.error, "\(path).\(key)", .emptyValue))
                case let other: issues.append(ValidationIssue(.error, "\(path).\(key)", .wrongType, ["string", other.typeName]))
                }
            }
            return issues.isEmpty ? (LocalizedText(table: values), []) : (nil, issues)
        default:
            return (nil, [ValidationIssue(.error, path, .wrongType, ["string or object", value.typeName])])
        }
    }

    /// The text to show. Tries each of `preferredLanguages` in order (exact tag,
    /// then the tag with its region/script dropped: "zh-Hans-CN" → "zh-Hans" →
    /// "zh"), then "en", then the plain string, then the entry whose key sorts
    /// first. Matching is case-insensitive.
    public func resolved(preferredLanguages: [String]) -> String {
        var byLowercasedKey: [String: String] = [:]
        for (key, text) in values { byLowercasedKey[key.lowercased()] = text }
        for language in preferredLanguages {
            var parts = language.replacingOccurrences(of: "_", with: "-").lowercased()
                .split(separator: "-").map(String.init)
            while !parts.isEmpty {
                if let text = byLowercasedKey[parts.joined(separator: "-")] { return text }
                parts.removeLast()
            }
        }
        if let text = byLowercasedKey["en"] ?? values[""] { return text }
        // `init(table:)` with an empty table is the only way to get here empty.
        guard let first = values.keys.min() else { return "" }
        return values[first]!
    }
}
