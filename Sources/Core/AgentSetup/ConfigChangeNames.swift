import Foundation

/// What each setting in the config file is called in the settings window, so
/// the window that asks before a config is replaced (`ConfigChangeWindow`) can
/// say "Result text size: 14 → 17" instead of `popup.resultFontSize: 14 → 17`.
///
/// Only names of localized strings are kept here — the same strings the
/// settings pages show — so this file needs no UI and the tests can check it:
/// every setting in the schema has an entry, and every string named exists in
/// every language. A path that is not listed (a key a newer or older version
/// knows) is shown by its path.
enum ConfigChangeNames {

    /// How a value reads to a person.
    enum Value: Equatable {
        /// A number or a text, as it is.
        case plain
        /// A switch: on / off.
        case toggle
        /// `popup.enabled`: running / paused.
        case running
        /// A hotkey, shown the way the recorder shows it (⇧⌘S).
        case hotKey
        /// An interface language; null follows the system.
        case language
        /// A language to translate into, by its name.
        case translation
        /// One of a few choices, each with a localized name: the string
        /// `prefix.<value>`, or `prefix.<rename[value]>`.
        case choice(prefix: String, rename: [String: String] = [:])
        /// One of a few choices that are brand names.
        case brand([String: String])
        /// A list of apps, by bundle id: shown as what was added and removed.
        case apps
        /// Days a history record is kept; 0 is forever.
        case days
        /// A model provider, by its display name.
        case provider
        /// A speech reader, by its name.
        case reader
        /// `modelOverride`: provider and model, or the default model when absent.
        case model
    }

    struct Name: Equatable {
        /// The page or section of the settings window, as a localized string's name.
        var section: String?
        /// The control's label, as a localized string's name.
        let label: String
        var value: Value = .plain
        /// The label has a `%@` for the app's name.
        var takesAppName = false
    }

    private static func ring(_ style: String) -> [String: Name] {
        let section = "popbar.style.\(style)"
        return [
            "outerRadius": Name(section: section, label: "popbar.wheel.outer"),
            "innerRadius": Name(section: section, label: "popbar.wheel.inner"),
            "subSeam": Name(section: section, label: "popbar.wheel.subSeam"),
            "subThickness": Name(section: section, label: "popbar.wheel.subThickness"),
            "subItemWidth": Name(section: section, label: "popbar.wheel.subItemWidth"),
            "showIcons": Name(section: section, label: "popbar.wheel.showIcons", value: .toggle),
            "showLabels": Name(section: section, label: "popbar.wheel.showLabels", value: .toggle),
            "autoHideOnExit": Name(section: section, label: "popbar.wheel.autoHide", value: .toggle),
        ]
    }

    /// Every setting outside `actions` and `speech.readers`, by its path.
    static let settings: [String: Name] = {
        var names: [String: Name] = [
            "version": Name(label: "configChange.name.version"),
            "general.language": Name(section: "page.general", label: "Language", value: .language),
            "general.analytics": Name(section: "page.about", label: "about.analytics.toggle", value: .toggle),

            "popup.enabled": Name(section: "page.general", label: "configChange.name.status", value: .running),
            "popup.style": Name(section: "page.general", label: "popbar.display.header",
                                value: .choice(prefix: "popbar.style", rename: ["liquidGlass": "liquid"])),
            "popup.autoExpandHeight": Name(section: "popbar.result.header", label: "popbar.autoheight.label", value: .toggle),
            "popup.resultFontSize": Name(section: "popbar.result.header", label: "popbar.fontsize.label"),
            "popup.readingHighlight": Name(section: "popbar.result.header", label: "popbar.readingHighlight.label",
                                           value: .choice(prefix: "popbar.readingHighlight")),
            "popup.compareView": Name(section: "popbar.result.header", label: "configChange.name.compareView",
                                      value: .choice(prefix: "popbar.compare.view")),
            "popup.hotKeyEnabled": Name(section: "popbar.hotkey.header", label: "popbar.hotkey.enable.title", value: .toggle),
            "popup.hotKey": Name(section: "popbar.hotkey.header", label: "popbar.ocr.hotkey.label", value: .hotKey),
            "popup.simulateCopy": Name(section: "popbar.reading.header", label: "popbar.simulateCopy.title",
                                       value: .toggle, takesAppName: true),
            "popup.ignoreAddressBars": Name(section: "popbar.reading.header", label: "popbar.ignoreAddressBars.title", value: .toggle),
            "popup.copyFirstApps": Name(section: "page.advanced", label: "popbar.copyFirst.header", value: .apps),
            "popup.terminalApps": Name(section: "page.advanced", label: "popbar.terminals.header", value: .apps),
            "popup.excludedApps": Name(section: "page.advanced", label: "popbar.excluded.header", value: .apps),

            // Stored with the liquid-glass ring's knobs, but each belongs to its own style.
            "wheel.liquidDividers": Name(section: "popbar.style.liquid", label: "popbar.donut.dividers", value: .toggle),
            "wheel.appear": Name(section: "popbar.style.liquid", label: "popbar.appear", value: .choice(prefix: "popbar.appear")),
            "wheel.appearSpeed": Name(section: "popbar.style.liquid", label: "popbar.appearSpeed"),
            "wheel.donutDividers": Name(section: "popbar.style.donut", label: "popbar.donut.dividers", value: .toggle),

            "capsule.iconSize": Name(section: "popbar.style.capsule", label: "popbar.capsule.iconSize"),
            "capsule.labelSize": Name(section: "popbar.style.capsule", label: "popbar.capsule.labelSize"),
            "capsule.border": Name(section: "popbar.style.capsule", label: "popbar.capsule.border", value: .toggle),

            "ocr.enabled": Name(section: "page.ocr", label: "popbar.ocr.enable.title", value: .toggle),
            "ocr.autoCopy": Name(section: "page.ocr", label: "popbar.ocr.autocopy.label", value: .toggle),
            "ocr.hotKey": Name(section: "page.ocr", label: "popbar.ocr.hotkey.label", value: .hotKey),

            "suggest.enabled": Name(section: "page.suggest", label: "suggest.page.enabled", value: .toggle),
            "suggest.position": Name(section: "page.suggest", label: "suggest.page.position", value: .choice(prefix: "suggest.page.position")),
            "suggest.offerOthers": Name(section: "page.suggest", label: "suggest.page.offerOthers", value: .toggle),
            "suggest.next": Name(section: "page.suggest", label: "suggest.page.next", value: .toggle),
            "suggest.muted": Name(section: "page.suggest", label: "suggest.overview.mute"),
            "suggest.jev": Name(section: "page.suggest", label: "suggest.jev.title", value: .toggle),
            "suggest.autoWrite": Name(section: "page.suggest", label: "suggest.page.autoWrite", value: .toggle),
            "history.enabled": Name(section: "page.history", label: "history.settings.enable", value: .toggle),
            "history.retentionDays": Name(section: "page.history", label: "history.settings.retention", value: .days),
            "history.recordCopy": Name(section: "page.history", label: "history.settings.recordCopy", value: .toggle),
            "history.excludedApps": Name(section: "page.history", label: "history.settings.excluded", value: .apps),

            "webPreview.fallbackToSearch": Name(section: "popbar.webpreview.section", label: "popbar.webpreview.fallback", value: .toggle),
            "webPreview.searchEngine": Name(section: "popbar.webpreview.section", label: "popbar.webpreview.engine",
                                            value: .brand(["bing": "Bing", "google": "Google", "duckduckgo": "DuckDuckGo"])),

            "models.provider": Name(section: "page.models", label: "models.provider", value: .provider),
            "models.model": Name(section: "page.models", label: "models.model"),
            "models.apiURL": Name(section: "page.models", label: "models.baseURL"),
            "models.thinking": Name(section: "page.models", label: "models.thinking"),
            "models.custom.apiURL": Name(section: "models.custom", label: "models.baseURL"),
            "models.custom.model": Name(section: "models.custom", label: "models.model"),
            "models.custom.format": Name(section: "models.custom", label: "models.format", value: .choice(prefix: "models.format")),

            "speech.defaultReader": Name(section: "page.speech", label: "speech.default", value: .reader),

            // Each plugin's on/off switch and preferences, as one setting.
            "plugins": Name(section: "page.plugins", label: "page.plugins"),
        ]
        for (key, name) in ring("liquid") { names["wheel.\(key)"] = name }
        for (key, name) in ring("donut") { names["donut.\(key)"] = name }
        return names
    }()

    /// The fields of an action or a group, by name, as the action editor labels them.
    static let actionFields: [String: Name] = [
        "title": Name(label: "popbar.editor.title"),
        "kind": Name(label: "popbar.editor.kind",
                     value: .choice(prefix: "popbar.editor.kind",
                                    rename: ["webPreview": "webpreview", "quickLook": "quicklook", "revealInFinder": "reveal"])),
        "iconSymbol": Name(label: "popbar.editor.icon"),
        "iconImage": Name(label: "popbar.editor.icon.image"),
        "prompt": Name(label: "popbar.editor.prompt"),
        "output": Name(label: "popbar.editor.output", value: .choice(prefix: "popbar.editor.output")),
        "modelOverride": Name(label: "popbar.llm.model", value: .model),
        "url": Name(label: "popbar.editor.url"),
        "openIn": Name(label: "popbar.editor.openIn", value: .choice(prefix: "popbar.editor.openIn")),
        "op": Name(label: "popbar.editor.op"),
        "shortcut": Name(label: "popbar.editor.shortcut"),
        "script": Name(label: "popbar.editor.script"),
        "keys": Name(label: "popbar.editor.keys", value: .hotKey),
        "reader": Name(label: "popbar.editor.reader", value: .reader),
        "engine": Name(label: "popbar.editor.engine", value: .choice(prefix: "popbar.editor.engine")),
        "targetLanguage": Name(label: "popbar.editor.targetLanguage", value: .translation),
        "secondLanguage": Name(label: "popbar.editor.secondLanguage", value: .translation),
        "urlName": Name(label: "configChange.name.urlName"),
        "plugin": Name(label: "popbar.editor.plugin"),
        "action": Name(label: "popbar.editor.pluginAction"),
        "when": Name(label: "popbar.editor.when"),
        "suggest": Name(label: "suggest.header"),
        "takes": Name(label: "configChange.name.takes"),
    ]

    /// The fields of a speech reader, as the reader editor labels them.
    static let readerFields: [String: Name] = [
        "name": Name(label: "speech.reader.name"),
        "engine": Name(label: "models.provider"),
        "model": Name(label: "speech.reader.model"),
        "voice": Name(label: "speech.reader.voice"),
        "speed": Name(label: "speech.reader.speed"),
        "region": Name(label: "speech.reader.region", value: .choice(prefix: "speech.reader.region")),
    ]

    /// Fields that are bookkeeping, not something a person set: never shown.
    static let hiddenFields: Set<String> = ["id", "schemaVersion"]

    /// The fields of an added action worth showing, in this order: what it is
    /// and what it does. The rest (its icon, its title, already in the line)
    /// would only make the list longer.
    static let fieldsShownWhenAdded = ["kind", "prompt", "script", "url", "openIn", "op", "shortcut", "keys",
                                       "engine", "targetLanguage", "secondLanguage", "reader", "output",
                                       "modelOverride", "urlName", "plugin", "action", "when", "suggest", "takes",
                                       // a reader's
                                       "model", "voice", "region", "baseURL", "endpoint"]

    /// Every localized string this table names, for the test that checks they exist.
    static var localizationKeys: Set<String> {
        var keys: Set<String> = []
        for name in Array(settings.values) + Array(actionFields.values) + Array(readerFields.values) {
            keys.insert(name.label)
            if let section = name.section { keys.insert(section) }
        }
        return keys
    }
}
