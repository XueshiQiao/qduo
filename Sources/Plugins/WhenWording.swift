import Foundation

/// An action's `when` in words, for the settings page and the action editor
/// ("Shows only when the selection is a web address, or in Safari, Chrome").
/// Unknown shapes are described as "a condition QDuo cannot describe" rather
/// than guessed at.
enum WhenWording {

    /// The whole sentence, or nil when there is no condition (always shown).
    static func sentence(_ when: JSONValue?) -> String? {
        guard let when else { return nil }
        return String(format: L("when.sentence"), describe(when))
    }

    /// `isBrief`: a long regular expression is only mentioned.
    static func describe(_ value: JSONValue, isBrief: Bool = false) -> String {
        switch value {
        case .array(let items):
            return join(items.map { describe($0, isBrief: isBrief) }, L("when.and"))
        case .object(let o):
            let parts = o.keys.sorted().map { key in leaf(key, o[key]!, isBrief) }
            return join(parts, L("when.and"))
        default:
            return L("when.unknown")
        }
    }

    private static func join(_ parts: [String], _ word: String) -> String {
        parts.count <= 1 ? (parts.first ?? L("when.always")) : parts.joined(separator: word)
    }

    private static func list(_ value: JSONValue) -> [String] {
        switch value {
        case .string(let s): return [s]
        case .array(let a): return a.compactMap(\.stringValue)
        default: return []
        }
    }

    private static func leaf(_ key: String, _ value: JSONValue, _ isBrief: Bool) -> String {
        switch key {
        case "all":
            return describe(value, isBrief: isBrief)
        case "any":
            guard case .array(let items) = value else { return L("when.unknown") }
            return join(items.map { describe($0, isBrief: isBrief) }, L("when.anyOf"))
        case "not":
            return String(format: L("when.not"), describe(value, isBrief: isBrief))
        case "lang":
            let names = list(value).map { LocalizationOverride.locale.localizedString(forIdentifier: $0) ?? $0 }
            return String(format: L("when.lang"), names.joined(separator: L("when.or")))
        case "script":
            var scripts = list(value), only = false
            if case .object(let o) = value {
                scripts = o["of"].map(list) ?? []
                only = o["only"]?.boolValue ?? false
            }
            let names = scripts.map { L("when.script.\($0)") }.joined(separator: L("when.or"))
            return String(format: L(only ? "when.script.only" : "when.script.has"), names)
        case "is", "has":
            let kinds = list(value).map { L("when.kind.\($0)") }.joined(separator: L("when.or"))
            return String(format: L(key == "is" ? "when.is" : "when.has"), kinds)
        case "regex":
            let pattern: String
            if case .object(let o) = value { pattern = o["pattern"]?.stringValue ?? "?" } else { pattern = value.stringValue ?? "?" }
            if isBrief, pattern.count > 20 { return L("when.regex.brief") }
            return String(format: L("when.regex"), pattern)
        case "length", "lines":
            guard case .object(let o) = value else { return L("when.unknown") }
            let unit = key == "length" ? "chars" : "lines"
            let min = o["min"]?.doubleValue.map { Int($0) }, max = o["max"]?.doubleValue.map { Int($0) }
            switch (min, max) {
            case let (lo?, hi?): return String(format: L("when.\(unit).between"), lo, hi)
            case let (lo?, nil): return String(format: L("when.\(unit).min"), lo)
            case let (nil, hi?): return String(format: L("when.\(unit).max"), hi)
            default: return L("when.unknown")
            }
        case "app":
            return String(format: L("when.app"), list(value).map(appName).joined(separator: L("when.list")))
        case "link":
            return L(value.boolValue == false ? "when.link.no" : "when.link.yes")
        case "editable":
            return L(value.boolValue == false ? "when.editable.no" : "when.editable.yes")
        case "js":
            return String(format: L("when.js"), value.stringValue ?? "?")
        default:
            return L("when.unknown")
        }
    }

    /// A bundle id's app name without asking Launch Services (no file access
    /// on the main thread): a few well-known ones, else the id's last part.
    static func appName(_ bundleID: String) -> String {
        let known = ["company.thebrowser.Browser": "Arc", "com.google.Chrome": "Chrome", "org.mozilla.firefox": "Firefox",
                     "com.microsoft.edgemac": "Edge", "com.brave.Browser": "Brave", "com.apple.Safari": "Safari"]
        return known[bundleID] ?? bundleID.split(separator: ".").last.map(String.init) ?? bundleID
    }
}
