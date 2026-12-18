/// Replaces secret values with `<secret>` before anything a plugin produced is
/// written to a log, printed by the CLI, or reported as a protocol problem
/// (docs section 12). This prevents ACCIDENTS (a plugin logging its own request
/// headers, `plugin run` echoing a reply); a plugin that wants to leak a secret
/// can still return it as its result, which the docs say plainly.
public struct SecretRedactor: Sendable {
    public static let placeholder = "<secret>"
    /// Registered values as UTF-8, longest first.
    private var values: [[UInt8]] = []

    public init() {}

    /// Values shorter than 4 characters are not registered (they would redact
    /// ordinary words).
    public mutating func register(_ value: String) {
        guard value.count >= 4 else { return }
        let bytes = Array(value.utf8)
        guard !values.contains(bytes) else { return }
        values.append(bytes)
        values.sort { $0.count > $1.count }
    }

    /// Longest values are replaced first, so a secret that contains another is
    /// removed whole.
    ///
    /// One pass over the text, so the placeholder itself is never searched
    /// again (a secret "secret" must not turn "<secret>" into "<<secret>>").
    /// Matching is on UTF-8 bytes; UTF-8 is self-synchronizing, so a match
    /// always starts and ends on a character boundary.
    public func redact(_ text: String) -> String {
        guard !values.isEmpty else { return text }
        let input = Array(text.utf8)
        let placeholder = Array(SecretRedactor.placeholder.utf8)
        var output: [UInt8] = []
        output.reserveCapacity(input.count)
        var i = 0
        var changed = false
        while i < input.count {
            if let match = values.first(where: { v in
                i + v.count <= input.count && input[i ..< i + v.count].elementsEqual(v)
            }) {
                output += placeholder
                i += match.count
                changed = true
            } else {
                output.append(input[i])
                i += 1
            }
        }
        return changed ? String(decoding: output, as: UTF8.self) : text
    }
    /// Every string inside, including object keys.
    public func redact(_ value: JSONValue) -> JSONValue {
        switch value {
        case .string(let s): return .string(redact(s))
        case .array(let items): return .array(items.map(redact))
        case .object(let members):
            var out: [String: JSONValue] = [:]
            for (key, v) in members { out[redact(key)] = redact(v) }
            return .object(out)
        case .null, .bool, .number: return value
        }
    }
}
