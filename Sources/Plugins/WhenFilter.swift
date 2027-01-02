import Foundation
import PluginModel
import Conditions

/// What the popup knows about a selection, for `when` conditions
/// (docs/plugin-system.html section 9; docs/research-conditional-actions.html
/// section 3). Each fact is worked out at most once, on the evaluation thread.
final class AppSelectionFacts: SelectionFacts {
    let text: String
    let characterCount: Int
    let lineCount: Int
    let appBundleID: String?
    let isEditable: Bool?
    private let linkHint: Bool
    private lazy var language: String? = {
        let preferred = Locale.preferredLanguages
        let firstIsChinese = preferred.first.map { $0.hasPrefix("zh") } ?? false
        return LanguageDetection.resolve(text: text, preferred: preferred, firstIsChinese: firstIsChinese) {
            LanguageDetection.rawHypotheses($0, preferred: preferred)
        }
    }()
    private lazy var foundScripts: Set<TextScript> = Self.scripts(in: text)
    private lazy var link: Bool = linkHint || Self.detect(.link, in: text, whole: false)
    private var parts: [TakenPart: (part: SelectionPart, facts: AppSelectionFacts)?] = [:]
    /// Of letters, digits and signs without a space; no Chinese, which has none.
    private lazy var longestWord: Int = text.split { $0.isWhitespace || !$0.isASCII }.map(\.count).max() ?? 0

    /// `linkHint`: the selection came with links (rich text, a web address).
    /// `isEditable`: whether the selection can be rewritten where it is; nil when
    /// nothing said so either way.
    init(text: String, appBundleID: String?, linkHint: Bool, isEditable: Bool? = nil) {
        self.text = text
        self.isEditable = isEditable
        characterCount = text.count
        lineCount = text.isEmpty ? 0 : text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count
        self.appBundleID = appBundleID
        self.linkHint = linkHint
    }

    var hasLink: Bool { link }

    /// The one part an action takes, with what is known about it; nil when the
    /// action gets the selection itself, and when there is much around the part.
    func part(_ taken: TakenPart?) -> (part: SelectionPart, facts: AppSelectionFacts)? {
        // In a longer text only a long part can be most of it: JSON, or one word.
        guard let taken, characterCount <= PartFinder.longestAround || taken == .kind(.json)
                || longestWord >= characterCount - PartFinder.longestAround else { return nil }
        if let known = parts[taken] { return known }
        let found = PartFinder.part(taken, in: text).flatMap { part in
            part.before.count + part.after.count > PartFinder.longestAround ? nil
                : (part, AppSelectionFacts(text: part.text, appBundleID: appBundleID, linkHint: false, isEditable: isEditable))
        }
        parts[taken] = .some(found)
        return found
    }

    /// What `condition` says about the selection and, when that is no, about the
    /// part the action takes. What a pattern found needs no other condition.
    func answer(taking taken: TakenPart?, _ condition: (AppSelectionFacts) -> Tri) -> Tri {
        let answer = condition(self)
        guard answer == .no, let found = part(taken) else { return answer }
        if case .pattern? = taken { return .yes }
        return condition(found.facts)
    }

    func isLanguage(_ wanted: String, deadline: TimeInterval) -> Bool? {
        guard let language else { return nil }
        return Self.language(language, is: wanted)
    }

    func primaryLanguage(deadline: TimeInterval) -> String? { language }

    func scripts(deadline: TimeInterval) -> Set<TextScript>? { foundScripts }

    func matches(_ kind: TextKind, whole: Bool, deadline: TimeInterval) -> Bool? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .url:
            guard whole else { return Self.detect(.link, in: trimmed, whole: false) { !$0.hasPrefix("mailto:") } }
            let bare = URLTemplate.unwrapped(trimmed)
            return !Self.isFileName(bare)
                && (Self.detect(.link, in: bare, whole: true) { !$0.hasPrefix("mailto:") }
                    // `localhost:3000`, which the detector does not know. An IP
                    // address with no port or path is just a number.
                    || (bare.contains(where: { $0 == ":" || $0 == "/" }) && URLTemplate.webAddress(in: bare) != nil))
        case .email:
            return Self.detect(.link, in: whole ? URLTemplate.unwrapped(trimmed) : trimmed, whole: whole) { $0.hasPrefix("mailto:") }
        case .phone: return Self.detect(.phoneNumber, in: trimmed, whole: whole)
        case .date: return Self.detect(.date, in: trimmed, whole: whole)
        case .address: return Self.detect(.address, in: trimmed, whole: whole)
        case .path:
            let looksLikePath = { (s: Substring) in s.hasPrefix("/") || s.hasPrefix("~/") }
            return whole ? looksLikePath(Substring(trimmed))
                         : trimmed.split(whereSeparator: \.isWhitespace).contains(where: looksLikePath)
        case .number:
            return whole ? Double(trimmed.replacingOccurrences(of: ",", with: "")) != nil : trimmed.contains(where: \.isNumber)
        case .math, .json, .code:
            return whole ? TextShape.isWhole(kind, trimmed) : TextShape.contains(kind, trimmed)
        }
    }

    /// `README.md` and `main.py` are files: their endings are also countries'
    /// domains, so the system's detector takes them for addresses. An ending
    /// used mostly by sites (`.app`, `.io`) is left to it.
    static func isFileName(_ text: String) -> Bool {
        guard !text.contains("/"), !text.contains(":"), let dot = text.lastIndex(of: ".") else { return false }
        return ["md", "py", "sh", "zip", "rs", "pl", "mov", "ps", "mm"].contains(text[text.index(after: dot)...].lowercased())
    }

    /// "zh" matches zh-Hans and zh-Hant; "zh-Hant" matches only zh-Hant;
    /// "en" matches en-GB.
    static func language(_ detected: String, is wanted: String) -> Bool {
        let d = detected.lowercased(), w = wanted.lowercased()
        return d == w || d.hasPrefix(w + "-")
    }

    static func scripts(in text: String) -> Set<TextScript> {
        var found = Set<TextScript>()
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x41...0x5A, 0x61...0x7A, 0xC0...0x24F: found.insert(.latin)
            case 0x400...0x4FF: found.insert(.cyrillic)
            case 0x3040...0x309F: found.insert(.hiragana)
            case 0x30A0...0x30FF: found.insert(.katakana)
            case 0x1100...0x11FF, 0xAC00...0xD7AF: found.insert(.hangul)
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0x20000...0x2FFFF: found.insert(.han)
            default: break
            }
        }
        return found
    }

    static func detect(_ type: NSTextCheckingResult.CheckingType, in text: String, whole: Bool,
                       scheme: (String) -> Bool = { _ in true }) -> Bool {
        guard let detector = try? NSDataDetector(types: type.rawValue) else { return false }
        let range = NSRange(text.startIndex..., in: text)
        return detector.matches(in: text, range: range).contains { match in
            (!whole || match.range == range) && scheme(match.url?.absoluteString ?? "")
        }
    }
}

/// Which actions the popup shows for a selection.
///
///     each action (and, inside groups, each child):
///         its condition = its own `when`; for a plugin action without one, the
///                         manifest's `when` for that action
///         no condition → shown
///         a condition that does not parse → shown (the config check reports it)
///         evaluate it: no → hidden (with its children); yes or unknown → shown
///         no, but the action takes a part of the selection, and there is one
///                      → evaluate it about that part (a pattern found it: shown)
///     a group left with no children, that runs nothing itself → hidden
///
/// Runs on a background thread with one deadline for everything (30 ms after
/// the selection arrived); a leaf reached after it is unknown, so shown.
enum WhenFilter {
    /// The plugin manifests, by id, as the main thread last saw them.
    typealias Manifests = [String: PluginManifest]

    static func condition(of action: PopBarActionConfig, manifests: Manifests) -> JSONValue? {
        if let own = action.when { return own }
        guard action.kind == .plugin, let id = action.plugin, let name = action.pluginAction,
              let declared = manifests[id]?.actions.first(where: { $0.id == name })?.when else { return nil }
        return JSONValue(declared)
    }

    /// Whether any action needs evaluating; if none does the popup shows at once.
    static func needsEvaluation(_ actions: [PopBarActionConfig], manifests: Manifests) -> Bool {
        actions.contains { condition(of: $0, manifests: manifests) != nil || needsEvaluation($0.children, manifests: manifests) }
    }

    static func filter(_ actions: [PopBarActionConfig], manifests: Manifests, facts: AppSelectionFacts,
                       evaluator: ConditionEvaluator, runner: (String) -> JSConditionRunner?,
                       deadline: TimeInterval) -> [PopBarActionConfig] {
        actions.compactMap { action in
            if let value = condition(of: action, manifests: manifests) {
                let (parsed, _) = ConditionParser(allowJS: action.kind == .plugin).parse(value.plugin, path: "when")
                if let parsed {
                    let js = action.kind == .plugin ? action.plugin.flatMap(runner) : nil
                    let answer = facts.answer(taking: BuiltinSuggest.takes(action, manifests: manifests)) {
                        evaluator.evaluate(parsed, facts: $0, js: js, deadline: deadline)
                    }
                    if answer == .no { return nil }
                }
            }
            guard !action.children.isEmpty else { return action }
            var kept = action
            kept.children = filter(action.children, manifests: manifests, facts: facts, evaluator: evaluator,
                                   runner: runner, deadline: deadline)
            if kept.children.isEmpty, action.kind == .group { return nil }
            return kept
        }
    }
}
