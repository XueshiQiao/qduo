import Foundation

/// The rules of plugin translators (docs/plugin-system.html, section 10) that
/// need no plugin to check.
enum PluginTranslatorRules {
    static let prefix = "plugin:"

    /// `plugin:com.example.deepl/deepl` → ("com.example.deepl", "deepl").
    static func parse(engine: String?) -> (plugin: String, translator: String)? {
        guard let engine, engine.hasPrefix(prefix) else { return nil }
        let rest = engine.dropFirst(prefix.count)
        guard let slash = rest.firstIndex(of: "/") else { return nil }
        let plugin = String(rest[..<slash]), translator = String(rest[rest.index(after: slash)...])
        guard !plugin.isEmpty, !translator.isEmpty, !translator.contains("/") else { return nil }
        return (plugin, translator)
    }

    static func engine(plugin: String, translator: String) -> String { "\(prefix)\(plugin)/\(translator)" }

    /// The code from `languages` to send for `wanted`: the same code first,
    /// then one with the same base language (zh-TW → zh). nil: not supported.
    static func match(_ wanted: String, in languages: [String]) -> String? {
        if let exact = languages.first(where: { $0.caseInsensitiveCompare(wanted) == .orderedSame }) { return exact }
        let base = { (code: String) in code.split(separator: "-").first.map { String($0).lowercased() } ?? code.lowercased() }
        let wantedBase = base(wanted)
        return languages.first { base($0) == wantedBase }
    }
}
