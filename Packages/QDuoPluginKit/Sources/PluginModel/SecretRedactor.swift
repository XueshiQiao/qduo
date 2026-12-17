/// Replaces secret values with `<secret>` before anything a plugin produced is
/// written to a log, printed by the CLI, or reported as a protocol problem
/// (docs section 12). This prevents ACCIDENTS (a plugin logging its own request
/// headers, `plugin run` echoing a reply); a plugin that wants to leak a secret
/// can still return it as its result, which the docs say plainly.
public struct SecretRedactor: Sendable {
    public static let placeholder = "<secret>"
    public init() {}

    /// Values shorter than 4 characters are not registered (they would redact
    /// ordinary words).
    public mutating func register(_ value: String) { unimplemented() }

    /// Longest values are replaced first, so a secret that contains another is
    /// removed whole.
    public func redact(_ text: String) -> String { unimplemented() }
    /// Every string inside, including object keys.
    public func redact(_ value: JSONValue) -> JSONValue { unimplemented() }
}
