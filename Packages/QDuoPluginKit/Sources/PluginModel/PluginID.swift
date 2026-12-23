/// A plugin's identity: reverse-DNS, e.g. `com.example.deepl`.
///
/// Rules (docs/plugin-system.html, section 4): lowercase letters, digits and `-`
/// in dot-separated segments; at least two segments; no empty segment; no segment
/// starting or ending with `-`; at most 100 characters in total. Prefixes in
/// `reservedPrefixes` belong to official plugins.
public struct PluginID: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let rawValue: String

    public static let maxLength = 100
    public static let reservedPrefixes = ["app.qduo.", "me.xueshi.", "dev.xueshi."]

    /// Why a string is not a valid id.
    public enum Problem: String, Error, Equatable, Sendable {
        case empty, tooLong, tooFewSegments, emptySegment, invalidCharacter, edgeHyphen
    }

    /// Nil plus the reason when `text` breaks the rules. Does NOT check the
    /// reserved prefixes: official plugins use them, so that check belongs to
    /// installation, not to parsing.
    public static func parse(_ text: String) -> Result<PluginID, Problem> {
        if text.isEmpty { return .failure(.empty) }
        let allowed = text.unicodeScalars.allSatisfy { s in
            ("a"..."z").contains(s) || ("0"..."9").contains(s) || s == "-" || s == "."
        }
        if !allowed { return .failure(.invalidCharacter) }
        if text.utf8.count > maxLength { return .failure(.tooLong) }
        let segments = text.split(separator: ".", omittingEmptySubsequences: false)
        if segments.count < 2 { return .failure(.tooFewSegments) }
        if segments.contains(where: \.isEmpty) { return .failure(.emptySegment) }
        if segments.contains(where: { $0.hasPrefix("-") || $0.hasSuffix("-") }) { return .failure(.edgeHyphen) }
        return .success(PluginID(unchecked: text))
    }

    /// The reserved prefix `rawValue` starts with, if any.
    public var reservedPrefix: String? { PluginID.reservedPrefixes.first { rawValue.hasPrefix($0) } }

    public static func < (lhs: PluginID, rhs: PluginID) -> Bool { lhs.rawValue < rhs.rawValue }
    public var description: String { rawValue }

    /// Only for tests and for ids already checked elsewhere.
    public init(unchecked rawValue: String) { self.rawValue = rawValue }
}

/// Identifiers inside one plugin: action ids, translator ids, preference ids,
/// condition function names. Letters, digits, `_` and `-`; 1 to 64 characters;
/// must start with a letter.
public enum LocalIdentifier {
    public static func isValid(_ text: String) -> Bool {
        let scalars = Array(text.unicodeScalars)
        guard (1...64).contains(scalars.count), let first = scalars.first,
              ("a"..."z").contains(first) || ("A"..."Z").contains(first) else { return false }
        return scalars.allSatisfy { s in
            ("a"..."z").contains(s) || ("A"..."Z").contains(s) || ("0"..."9").contains(s) || s == "_" || s == "-"
        }
    }
}
