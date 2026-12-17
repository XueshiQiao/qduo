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
        unimplemented()
    }

    /// The text to show. Tries each of `preferredLanguages` in order (exact tag,
    /// then the tag with its region/script dropped: "zh-Hans-CN" → "zh-Hans" →
    /// "zh"), then "en", then the plain string, then the entry whose key sorts
    /// first. Matching is case-insensitive.
    public func resolved(preferredLanguages: [String]) -> String {
        unimplemented()
    }
}
