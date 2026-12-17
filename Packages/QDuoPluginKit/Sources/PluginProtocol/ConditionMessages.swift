import Foundation
import PluginModel

/// QDuo ↔ QDuoConditionHost (docs/plugin-system.html, section 9):
///  - `conditions.load {plugin, source}` → `{functions: [names]}`; replaces any
///    earlier source for that plugin. Errors: syntax error, file too large.
///  - `conditions.unload {plugin}` (notification).
///  - `conditions.evaluate {plugin, functions, selection, timeLimit}` →
///    `{results: {name: {result: "yes"|"no"|"unknown", reason?}}}`. All the
///    functions share ONE fresh context; `timeLimit` applies to each.
///  - `shutdown`.
public enum ConditionMessages {
    public static let unload = "conditions.unload"

    public enum Verdict: Equatable, Sendable {
        case yes, no
        case unknown(Reason)
        public enum Reason: String, Sendable { case timedOut, threw, notBoolean, functionMissing }
    }

    public static func loadParams(plugin: PluginID, source: String) -> JSONValue { unimplemented() }
    public static func parseLoadParams(_ params: JSONValue?) -> Result<(PluginID, String), RPCError> { unimplemented() }
    public static func loadResult(functions: [String]) -> JSONValue { unimplemented() }
    public static func parseLoadResult(_ result: JSONValue) -> [String]? { unimplemented() }

    public static func evaluateParams(plugin: PluginID, functions: [String], selection: JSONValue,
                                      timeLimit: TimeInterval) -> JSONValue { unimplemented() }
    public static func parseEvaluateParams(_ params: JSONValue?)
        -> Result<(plugin: PluginID, functions: [String], selection: JSONValue, timeLimit: TimeInterval), RPCError> { unimplemented() }
    public static func evaluateResult(_ verdicts: [String: Verdict]) -> JSONValue { unimplemented() }
    /// Nil when the shape is wrong; entries with an unknown result are left out.
    public static func parseEvaluateResult(_ result: JSONValue) -> [String: Verdict]? { unimplemented() }

    public static func verdictJSON(_ v: Verdict) -> JSONValue { unimplemented() }
    public static func parseVerdict(_ value: JSONValue) -> Verdict? { unimplemented() }
}
