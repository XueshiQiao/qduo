import Foundation
import PluginModel

/// What an action works on, when that can be a part of the selection: the
/// address in "have a look at https://example.com, it is good". Written as
/// `takes`, on an action of the config and in a plugin's manifest.
///
///     the selection → the one part the action takes → its conditions → the action
///
/// Forms:
///  - `"url"`, `"email"`, `"phone"`, `"date"`, `"address"`, `"path"`, `"json"`:
///    what to look for. Whether it suits the action is still up to its conditions;
///  - `{"regex": …}`, as in `when`: what to look for and the condition in one.
///    With a group in it, the part is what the first group holds, so that the
///    words around it can be asked for;
///  - `"selection"`: always the selection as it is.
public enum TakenPart: Hashable, Sendable {
    case kind(TextKind)
    case pattern(String, caseInsensitive: Bool)

    /// The kinds that can be told from the words around them.
    public static let kinds: [TextKind] = [.url, .email, .phone, .date, .address, .path, .json]
    public static let wholeSelection = "selection"

    /// Nil without an issue: the selection as it is.
    public static func parse(_ value: JSONValue, path: String) -> (TakenPart?, [ValidationIssue]) {
        switch value {
        case .string(wholeSelection):
            return (nil, [])
        case .string(let name):
            if let kind = TextKind(rawValue: name), kinds.contains(kind) { return (.kind(kind), []) }
            let known = (kinds.map(\.rawValue) + [wholeSelection]).joined(separator: ", ")
            return (nil, [ValidationIssue(.error, path, .invalidCondition, ["cannot take \"\(name)\"; one of \(known), or {\"regex\": …}"])])
        case .object:
            let (condition, issues) = ConditionParser(allowJS: false).parse(value, path: path)
            guard let condition else { return (nil, issues) }
            guard case .regex(let pattern, let caseInsensitive) = condition else {
                return (nil, issues + [ValidationIssue(.error, path, .invalidCondition, ["only \"regex\" can say which part"])])
            }
            return (.pattern(pattern, caseInsensitive: caseInsensitive), issues)
        default:
            return (nil, [ValidationIssue(.error, path, .wrongType, ["string or object", value.typeName])])
        }
    }
}
