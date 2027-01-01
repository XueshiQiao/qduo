import Foundation
import PluginModel

/// Everything QDuo can do that is not in the user's action list: its own
/// templates and the actions of installed plugins. All of it takes part in the
/// recommendations. Nobody adds "decode Base64" before the day they need it, and
/// on that day the text says so itself.
///
///     an action of the catalog is recommended when
///         it has a condition (`BuiltinSuggest` or its manifest), and that holds
///         and the user has nothing that does the same
///         and it is not switched off in the overview
///     never for what suits any text (a web search): it has no condition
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
            let title = action.title.lowercased()
            // An address of one's own for the same site or sort of thing is named
            // after it: 豆瓣评分, 地图搜索.
            guard action.kind != .ai || hasModel, !titles.contains(title),
                  !(action.kind == .openURL && titles.contains { $0.hasPrefix(title) }),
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
                  !suggest.isEmpty else { return false }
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
        // An error in English is for who reads English too.
        case .ai: return !action.prompt.hasPrefix(ActionTemplates.Prompts.explainErrorTask)
        case .systemTranslate: return true
        case .openURL: return ["dict", "eudic"].contains(URLTemplate.writtenScheme(of: action.url ?? "") ?? "")
        default: return false
        }
    }

    private static func symbol(_ icon: PluginManifest.Icon?) -> String {
        if case .symbol(let name)? = icon { return name }
        return "puzzlepiece.extension"
    }

    // MARK: - All of it

    private static func everything(manifests: [String: PluginManifest], switchedOff: Set<String>, languages: [String]) -> [PopBarActionConfig] {
        let templates = ActionTemplates.sections(languages: languages).flatMap(\.actions).flatMap { $0.children.isEmpty ? [$0] : $0.children }
            .map { template -> PopBarActionConfig in
                // The template leaves the language to the editor; here there is none.
                guard template.kind == .systemTranslate, template.targetLanguage == nil else { return template }
                var ready = template
                let home = TranslateDecision.systemPreferredLanguages(from: languages).first ?? "en"
                ready.targetLanguage = ["zh-Hans": "zh", "zh-Hant": "zh-TW"][home] ?? home
                return ready
            }
        let others = [
            DefaultActions.openURL(L("catalog.openLink"), "link", "{text}"),
            DefaultActions.openURL(L("catalog.mail"), "envelope", "mailto:{text}"),
            languages.first?.hasPrefix("zh") == true
                ? DefaultActions.openURL("豆瓣", "film", "https://www.douban.com/search?q={text}")
                : DefaultActions.openURL("IMDb", "film", "https://www.imdb.com/find/?q={text}"),
            DefaultActions.openURL(L("catalog.parcel"), "shippingbox", languages.first?.hasPrefix("zh") == true
                ? "https://www.kuaidi100.com/chaxun?nu={text}" : "https://t.17track.net/en#nums={text}"),
            DefaultActions.openURL(L("catalog.flight"), "airplane", "https://www.flightaware.com/live/flight/{text}"),
            PopBarActionConfig(title: L("catalog.addEvent"), iconSymbol: "calendar.badge.plus", kind: .addEvent),
            PopBarActionConfig(title: L("catalog.qrCode"), iconSymbol: "qrcode", kind: .qrCode),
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
