import Foundation
import PluginModel

/// Everything QDuo can do that is not in the user's action list: its own
/// templates and the actions of installed plugins. All of it takes part in the
/// recommendations. Nobody adds "decode Base64" before the day they need it, and
/// on that day the text says so itself.
///
///     an action of the catalog is recommended when
///         the text clearly calls for it (`BuiltinSuggest` or its manifest has a
///             rule, and the rule is about a particular sort of text)
///         and the user has nothing that does the same
///         and it is not switched off in the overview
///     never for what suits any text (a web search): only a habit could tell,
///         and there is no habit with an action one does not have
enum ActionCatalog {

    static let idPrefix = "qduo.offer."
    static let moreID = "qduo.more"

    /// `hasModel`: a language model is set up; without one an AI action would
    /// only say so.
    static func missing(from all: [PopBarActionConfig], manifests: [String: PluginManifest], switchedOff: Set<String>,
                        languages: [String], hasModel: Bool) -> [PopBarActionConfig] {
        let own = all.flatMap { [$0] + $0.children }
        var marks = Set(own.map(\.suggestFingerprint))
        let titles = Set(own.map { $0.title.lowercased() })
        let opensLinks = own.contains { $0.kind == .webPreview || ($0.kind == .openURL && URLTemplate.isSelectionOnly($0.url ?? "")) }
        return everything(manifests: manifests, switchedOff: switchedOff, languages: languages).compactMap { action in
            guard action.kind != .ai || hasModel, !titles.contains(action.title.lowercased()),
                  !(opensLinks && URLTemplate.isSelectionOnly(action.url ?? "")),
                  marks.insert(action.suggestFingerprint).inserted else { return nil }
            var offered = action
            // The same every time, so that its uses add up in the history.
            offered.id = idPrefix + action.suggestFingerprint
            return offered
        }
    }

    /// Of `missing`, the ones a text can call for.
    static func recommendable(_ missing: [PopBarActionConfig], manifests: [String: PluginManifest], languages: [String]) -> [PopBarActionConfig] {
        missing.filter { action in
            guard case .fits(let suggest) = BuiltinSuggest.setting(for: action, manifests: manifests, languages: languages),
                  let rule = suggest.rule, rule != BuiltinSuggest.Rule.ownWriting else { return false }
            // To a reader of Traditional every Chinese text is one to convert.
            if action.op == TextTransform.toSimplified.rawValue { return languages.first.map(isSimplified) ?? false }
            return true
        }
    }

    /// Of `missing`, the tools that turn a text into another, for a place where
    /// one may want any of them: what to do with a result.
    static func tools(_ missing: [PopBarActionConfig]) -> [PopBarActionConfig] {
        missing.filter { $0.kind == .transform || $0.kind == .plugin }
    }

    /// Whether the person decides rather than the text. An English sentence can
    /// be translated, explained or looked up: with an action of their own that
    /// suits it, they have chosen already.
    static func isPersonal(_ action: PopBarActionConfig) -> Bool {
        switch action.kind {
        case .ai, .systemTranslate: return true
        case .openURL: return ["dict", "eudic"].contains(URLTemplate.writtenScheme(of: action.url ?? "") ?? "")
        default: return false
        }
    }

    private static func isSimplified(_ language: String) -> Bool {
        language.hasPrefix("zh") && !["Hant", "TW", "HK", "MO"].contains { language.contains($0) }
    }

    private static func symbol(_ icon: PluginManifest.Icon?) -> String {
        if case .symbol(let name)? = icon { return name }
        return "puzzlepiece.extension"
    }

    // MARK: - All of it

    private static func everything(manifests: [String: PluginManifest], switchedOff: Set<String>, languages: [String]) -> [PopBarActionConfig] {
        let templates = ActionTemplates.sections().flatMap(\.actions).flatMap { $0.children.isEmpty ? [$0] : $0.children }
        let others = [
            DefaultActions.openURL(L("catalog.openLink"), "link", "{text}"),
            DefaultActions.openURL(L("catalog.mail"), "envelope", "mailto:{text}"),
            PopBarActionConfig(title: L("catalog.openFile"), iconSymbol: "arrow.up.forward.app", kind: .openFile),
            PopBarActionConfig(title: L("catalog.quickLook"), iconSymbol: "eye", kind: .quickLook),
            PopBarActionConfig(title: L("catalog.finder"), iconSymbol: "folder", kind: .revealInFinder),
        ]
        let plugins = manifests.keys.sorted().filter { !switchedOff.contains($0) }.flatMap { id in
            (manifests[id]?.actions ?? []).filter { !$0.buttonOnly }.map { declared -> PopBarActionConfig in
                var action = PopBarActionConfig(title: declared.title.resolved(preferredLanguages: languages),
                                                iconSymbol: symbol(declared.icon), kind: .plugin)
                action.plugin = id
                action.pluginAction = declared.id
                return action
            }
        }
        // What works on the text itself first, then what opens something.
        return plugins + templates + others
    }
}
