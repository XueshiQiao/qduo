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

    public static func loadParams(plugin: PluginID, source: String) -> JSONValue {
        ["plugin": .string(plugin.rawValue), "source": .string(source)]
    }

    public static func parseLoadParams(_ params: JSONValue?) -> Result<(PluginID, String), RPCError> {
        reading {
            let f = try Fields(params)
            return (try f.pluginID("plugin"), try f.string("source"))
        }
    }

    public static func loadResult(functions: [String]) -> JSONValue {
        ["functions": .array(functions.map(JSONValue.string))]
    }

    public static func parseLoadResult(_ result: JSONValue) -> [String]? {
        try? reading { try Fields(result).strings("functions") }.get()
    }

    public static func evaluateParams(plugin: PluginID, functions: [String], selection: JSONValue,
                                      timeLimit: TimeInterval) -> JSONValue {
        ["plugin": .string(plugin.rawValue), "functions": .array(functions.map(JSONValue.string)),
         "selection": selection, "timeLimit": .number(timeLimit)]
    }

    /// `timeLimit` must be a positive number of seconds.
    public static func parseEvaluateParams(_ params: JSONValue?)
        -> Result<(plugin: PluginID, functions: [String], selection: JSONValue, timeLimit: TimeInterval), RPCError> {
        reading {
            let f = try Fields(params)
            let plugin = try f.pluginID("plugin")
            let functions = try f.strings("functions")
            let selection = JSONValue.object(try f.dictionary("selection"))
            guard let limit = try f.optionalNumber("timeLimit"), limit > 0 else { throw f.bad("timeLimit", "a positive number") }
            return (plugin, functions, selection, limit)
        }
    }

    public static func evaluateResult(_ verdicts: [String: Verdict]) -> JSONValue {
        ["results": .object(verdicts.mapValues(verdictJSON))]
    }

    /// Nil when the shape is wrong; entries with an unknown result are left out.
    public static func parseEvaluateResult(_ result: JSONValue) -> [String: Verdict]? {
        guard case .object(let results)? = result.objectValue?["results"] else { return nil }
        return results.compactMapValues(parseVerdict)
    }

    public static func verdictJSON(_ v: Verdict) -> JSONValue {
        switch v {
        case .yes: return ["result": "yes"]
        case .no: return ["result": "no"]
        case .unknown(let reason): return ["result": "unknown", "reason": .string(reason.rawValue)]
        }
    }

    /// An `unknown` needs a known reason; anything else is not a verdict.
    public static func parseVerdict(_ value: JSONValue) -> Verdict? {
        switch value.objectValue?["result"] {
        case "yes"?: return .yes
        case "no"?: return .no
        case "unknown"?:
            guard case .string(let r)? = value.objectValue?["reason"], let reason = Verdict.Reason(rawValue: r) else { return nil }
            return .unknown(reason)
        default: return nil
        }
    }
}
