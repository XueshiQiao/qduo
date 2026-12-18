import Foundation
import PluginModel

/// The app has its own `JSONValue` (config files, Codable); the plugin package
/// has another (manifests, the protocol). App code keeps using its own — Swift
/// prefers this module's declaration — and plugin glue converts at the border.
extension JSONValue {
    init(_ value: PluginModel.JSONValue) {
        switch value {
        case .null: self = .null
        case .bool(let b): self = .bool(b)
        case .number(let n): self = .number(n)
        case .string(let s): self = .string(s)
        case .array(let a): self = .array(a.map(JSONValue.init))
        case .object(let o): self = .object(o.mapValues(JSONValue.init))
        }
    }

    var plugin: PluginModel.JSONValue {
        switch self {
        case .null: return .null
        case .bool(let b): return .bool(b)
        case .number(let n): return .number(n)
        case .string(let s): return .string(s)
        case .array(let a): return .array(a.map(\.plugin))
        case .object(let o): return .object(o.mapValues(\.plugin))
        }
    }
}

extension JSONValue {
    /// Indented JSON with sorted keys, for showing a condition.
    var prettyText: String {
        guard let data = try? JSONEncoder.pretty.encode(self) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}

private extension JSONEncoder {
    static var pretty: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}
