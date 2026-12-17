import Foundation

/// A JSON document as a tree. The plugin system reads manifests and protocol
/// messages written by someone else's code, so it never decodes them straight into
/// typed structs: it parses to this tree first, then walks it with paths, which is
/// what lets the manifest checker report EVERY problem with its location instead
/// of stopping at the first `DecodingError`.
///
/// The app has a type of the same name (Sources/Core/Config/JSONValue.swift). When
/// the app starts linking this package, that file is deleted and the app uses this
/// one (docs/plugin-system.html, section 16).
public enum JSONValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])
}

// MARK: - Parsing and writing

public enum JSONParseError: Error, Equatable {
    /// The bytes are not UTF-8 (a UTF-8 byte-order mark is allowed and skipped).
    case notUTF8
    /// The text is not JSON. `offset` is the byte offset the parser reported, if any.
    case invalidJSON(offset: Int?)
}

extension JSONValue {
    /// Parse a whole JSON document. Top-level scalars are allowed. A UTF-8 BOM is
    /// skipped; UTF-16 and UTF-32 are refused (`notUTF8`), because a manifest in
    /// those encodings is almost always a mistake by an editor.
    public static func parse(_ data: Data) throws -> JSONValue {
        unimplemented()
    }

    /// One line of compact JSON: keys sorted, no whitespace, no trailing newline,
    /// `/` not escaped. Deterministic, so it doubles as the canonical form that the
    /// install record's HMAC is computed over.
    public func serialized() -> Data {
        unimplemented()
    }
}

// MARK: - Reading

extension JSONValue {
    public var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    public var numberValue: Double? {
        if case .number(let n) = self { return n }
        return nil
    }

    /// The number as an `Int` when it is a whole number that fits exactly
    /// (|n| ≤ 2^53); nil otherwise.
    public var intValue: Int? {
        unimplemented()
    }

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    /// A short name of the JSON type, for error messages: "null", "boolean",
    /// "number", "string", "array", "object".
    public var typeName: String {
        unimplemented()
    }
}

// MARK: - Literals

extension JSONValue: ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
                     ExpressibleByFloatLiteral, ExpressibleByStringLiteral,
                     ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral {
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(floatLiteral value: Double) { self = .number(value) }
    public init(stringLiteral value: String) { self = .string(value) }
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
    public init(nilLiteral: ()) { self = .null }
}
