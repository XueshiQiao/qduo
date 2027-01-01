import Foundation
import PluginModel

/// When QDuo's own actions are worth recommending. Known from what an action
/// is, so nothing has to be written, asked or stored: an action added years ago
/// has it too, and a better rule here reaches everybody.
///
///     the action's own `suggest`                       → that
///     a plugin action whose manifest has a `suggest`   → that
///     what the action is says enough (below)           → this table
///     anything else                                    → general
enum BuiltinSuggest {

    /// `languages`: what a plugin's sentence is picked in.
    static func setting(for action: PopBarActionConfig, manifests: [String: PluginManifest] = [:],
                        languages: [String] = Locale.preferredLanguages) -> SuggestSetting {
        // One that says nothing (a model found the action general) hides nothing.
        let own = SuggestSetting(action.suggest)
        return own == .general ? inherited(by: action, manifests: manifests, languages: languages) : own
    }

    /// What applies when the action says nothing itself.
    static func inherited(by action: PopBarActionConfig, manifests: [String: PluginManifest] = [:],
                          languages: [String] = Locale.preferredLanguages) -> SuggestSetting {
        guard !action.isUnsupported else { return .never }
        if action.kind == .plugin {
            guard let id = action.plugin, let name = action.pluginAction,
                  let declared = manifests[id]?.actions.first(where: { $0.id == name })?.suggest else { return .general }
            var setting = SuggestSetting(JSONValue(declared))
            if case .fits(var suggest) = setting {
                suggest.source = ActionSuggest.Source.plugin.rawValue
                // A manifest's sentence may be written in several languages.
                if let sentence = declared.objectValue?["text"], case .object = sentence {
                    suggest.text = LocalizedText.read(sentence, path: "").0?.resolved(preferredLanguages: languages) ?? ""
                }
                setting = .fits(suggest)
            }
            return setting
        }
        return builtin(action)
    }

    private static func builtin(_ action: PopBarActionConfig) -> SuggestSetting {
        switch action.kind {
        case .pause, .settings, .inspect: return .never
        case .group, .copy, .speak, .shortcut, .script, .keystroke, .plugin: return .general
        case .quickLook, .revealInFinder, .openFile: return fits("path", Rule.path)
        case .webPreview: return fits("link", Rule.webAddress)
        case .openURL: return openURL(action.url ?? "")
        case .transform: return transform(action.op.flatMap(TextTransform.init(rawValue:)))
        case .systemTranslate: return translation(to: action.targetLanguage)
        case .ai: return prompt(action.prompt)
        }
    }

    private static func fits(_ name: String, _ rule: JSONValue?) -> SuggestSetting {
        .fits(ActionSuggest(text: L("suggest.builtin.\(name)"), rule: rule, source: .builtin))
    }

    // MARK: - By kind

    private static func openURL(_ template: String) -> SuggestSetting {
        if URLTemplate.isSelectionOnly(template) { return fits("link", Rule.webAddress) }
        switch URLTemplate.writtenScheme(of: template) {
        case "dict", "eudic": return fits("word", Rule.foreignWord)
        case "mailto": return fits("email", ["is": "email"])
        case "tel", "facetime", "sms": return fits("phone", ["is": "phone"])
        case "maps": return fits("place", Rule.place)
        default: break
        }
        let host = URL(string: template.components(separatedBy: URLTemplate.placeholder)[0])?.host?.lowercased() ?? ""
        func isHost(_ names: String...) -> Bool { names.contains { host == $0 || host.hasSuffix("." + $0) } }
        if isHost("movie.douban.com", "imdb.com", "themoviedb.org", "book.douban.com", "goodreads.com") {
            return fits("title", Rule.markedTitle)
        }
        if isHost("merriam-webster.com", "dictionary.cambridge.org", "youdao.com", "dict.cn", "etymonline.com", "vocabulary.com") {
            return fits("word", Rule.foreignWord)
        }
        if isHost("maps.google.com", "maps.apple.com", "amap.com", "map.baidu.com") { return fits("place", Rule.place) }
        return .general
    }

    private static func transform(_ op: TextTransform?) -> SuggestSetting {
        switch op {
        case .jsonPretty: return fits("json", ["is": "json"])
        case .jsonMinify: return fits("longJSON", ["is": "json", "lines": ["min": 2]])
        case .urlDecode: return fits("encoded", ["regex": #"(?:%[0-9A-Fa-f]{2}){2,}|%[0-9A-Fa-f]{2}.*%[0-9A-Fa-f]{2}"#])
        case .cleanURL: return fits("tracking", Rule.trackedAddress)
        case .toSimplified: return fits("traditional", Rule.traditional)
        case .uniqueLines: return fits("repeatedLines", Rule.repeatedLines)
        case .joinLines: return fits("brokenLines", Rule.brokenLines)
        case .trim: return fits("outerSpace", Rule.outerSpace)
        case .spaceCJK:
            return fits("mixed", ["editable": true, "regex": #"\p{Han}[A-Za-z0-9]|[A-Za-z0-9]\p{Han}"#])
        case .count: return .never
        case .uppercase, .lowercase, .titleCase, .sentenceCase, .camelCase, .snakeCase, .kebabCase,
             .sortLines, .reverseLines, .toTraditional, .pinyin, .urlEncode, nil:
            return .general
        }
    }

    private static func translation(to target: String?) -> SuggestSetting {
        guard let target, !target.isEmpty else { return .general }
        return .fits(ActionSuggest(
            text: String(format: L("suggest.builtin.foreignText"), LocalizationOverride.locale.localizedString(forIdentifier: target) ?? target),
            rule: Rule.sentence(notIn: TranslateDecision.language(ofTargetID: target)), source: .builtin))
    }

    /// The prompts QDuo ships, recognised word for word: one the user changed
    /// may do something else.
    private static func prompt(_ prompt: String) -> SuggestSetting {
        typealias Prompts = ActionTemplates.Prompts
        switch prompt {
        case DefaultActions.translatePrompt: return fits("foreignSentence", Rule.sentence(notIn: "zh"))
        case DefaultActions.polishPrompt, Prompts.formal, Prompts.casual, Prompts.concise:
            return fits("ownWriting", Rule.ownWriting)
        case Prompts.grammar: return fits("ownWriting", Rule.ownWriting)
        case Prompts.summarize: return fits("longText", Rule.longText)
        case Prompts.analyze: return fits("foreignSentence", Rule.sentence(notIn: "zh"))
        case Prompts.explainCode: return fits("code", ["is": "code"])
        default: return .general
        }
    }

    // MARK: - Rules used more than once

    enum Rule {
        /// What reads as letters and is not language. JSON cut off half way, or
        /// written with single quotes, is not JSON and not language either.
        static let notLanguage: JSONValue = ["any": [
            ["is": ["url", "email", "path", "number", "phone", "math", "json", "code"]],
            ["regex": #"^\s*[\[{]\s*["'\[{]"#],
        ]]
        /// Up to four words that all start with a capital: a name.
        static let properName: JSONValue = ["regex": #"^\s*(?:\p{Lu}[\p{L}.'’-]*[\s,]*){1,4}$"#]

        static let path: JSONValue = ["is": "path", "lines": ["max": 1]]
        static let webAddress: JSONValue = ["is": "url", "lines": ["max": 1]]
        static let trackedAddress: JSONValue = [
            "has": "url", "regex": ["pattern": #"[?&](?:utm_\w+|fbclid|gclid|msclkid|igshid|spm|si|mc_cid|mc_eid|share_\w+)="#, "flags": "i"],
        ]

        /// Spaces or empty lines around the text. One line break at the end is
        /// how a whole line is selected; code begins with spaces for a reason.
        static let outerSpace: JSONValue = [
            "regex": #"^[ \t\u3000\u00A0]+\S|^[ \t]*\r?\n|\S[ \t\u3000\u00A0]+$|\n[ \t]*\r?\n[ \t]*$"#,
            "not": ["any": [["is": "code"], ["regex": #"^\s*$"#]]],
        ]

        /// The same line twice.
        static let repeatedLines: JSONValue = [
            "lines": ["min": 3], "regex": #"(?m)^(.{2,200})$(?=[\s\S]*^\1$)"#, "not": ["is": ["code", "json"]],
        ]

        /// A paragraph cut into lines, as one copied out of a PDF is: a line
        /// stops in the middle of a sentence and the next goes on.
        static let brokenLines: JSONValue = [
            "lines": ["min": 2], "not": ["is": ["code", "json"]],
            "regex": #"(?m)^.*\p{Ll}{2},?-?[ \t]*\n\p{Ll}{2}.{8,}|^.{16,}[\p{Han}，、][ \t]*\n\p{Han}.{6,}"#,
        ]

        /// Traditional Chinese, a line with a single traditional character in it
        /// too: language detection calls that one Simplified. These are the
        /// commonest characters Simplified writes differently. Japanese uses some.
        static let traditional: JSONValue = [
            "not": ["lang": "ja"],
            "any": [["lang": "zh-Hant"],
                    ["regex": "[這個們來時會說為請對過還點裡後東車馬門開關學國語書寫買賣讀話該誰讓變應當業務產質員問間見現視覺觀長張場報紙線級結給經網總統繼續體號處準備幾發動電腦軟機構樣標權歡樂區醫藥單嗎麼與無遠進運達選邊頁題類願飛飯館]"]],
        ]

        /// One word of a language that is not Chinese, or a short phrase. A
        /// phrase of Latin words starting with a capital is a name, and capitals
        /// inside a word (iPhone, useState, NASA) are not what a dictionary has.
        static let foreignWord: JSONValue = [
            "not": ["any": [["lang": "zh"], notLanguage]],
            "lines": ["max": 1], "length": ["min": 2, "max": 40],
            "regex": #"^[\s"'“‘「『（(]*(?:\p{L}[\p{Ll}\p{Lo}\p{Lm}'’-]+|\p{Ll}[\p{Ll}'’-]*(?:\s\p{L}[\p{Ll}'’-]*){1,3}|[\p{Han}\p{Hiragana}\p{Katakana}ー]{1,10})[\s\p{P}]*$"#,
        ]

        /// Something to read in a language other than `language`.
        static func sentence(notIn language: String) -> JSONValue {
            [
                "not": ["any": [["lang": .string(language)], notLanguage, properName]],
                "any": [
                    // Three words with spaces between them: `a3f9c2e` has none.
                    ["regex": #"(?<![\p{L}\p{N}_])\p{Latin}{2,}[\p{P}]*\s+(?:\S+\s+)*?\p{P}*\p{Latin}{2,}[\p{P}]*\s+(?:\S+\s+)*?\p{P}*\p{Latin}{2,}"#],
                    ["script": ["kana", "hangul", "cyrillic"], "length": ["min": 5]],
                    ["script": ["of": ["han"], "only": true], "length": ["min": 6]],
                ],
            ]
        }

        /// Text in a place that can be typed into, long enough to have a style.
        static let ownWriting: JSONValue = [
            "editable": true, "length": ["min": 12], "not": notLanguage,
        ]

        /// Long in Chinese is a few hundred characters, in English a thousand.
        static let longText: JSONValue = [
            "not": ["is": ["json", "code"]],
            "any": [["script": ["han", "kana", "hangul"], "length": ["min": 260]], ["length": ["min": 900]]],
        ]

        /// An address, or the name of a place. `路` and `区` alone say nothing:
        /// 思路, 评论区. They count with a house number, or after a city.
        static let place: JSONValue = [
            "length": ["max": 120], "lines": ["max": 3],
            "any": [
                ["is": "address"],
                ["regex": #"^\s*\p{Han}{2,}(?:路|街|大道|巷|弄|胡同)\s*\d+\s*(?:号|弄)"#],
                ["regex": #"^\s*\p{Han}{2,}[省市县州]\p{Han}{2,}[区县镇村路街道巷弄号园城]"#],
                ["regex": #"^\s*\p{Han}{2,8}(?:机场|火车站|高铁站|地铁站|汽车站|[东南西北]站|博物[馆院]|体育[馆场]|图书馆|美术馆|大桥|故居|古镇|大厦|广场|公园|医院|大学)\s*$"#],
                ["regex": #"^\s*[\p{Han}\p{Katakana}]{1,4}[都道府県][\p{Han}\p{Katakana}\p{Hiragana}]+[\d−‐-]+\s*$"#],
            ],
        ]

        /// A title in the marks Chinese and Japanese put around one. Without
        /// them, telling a title from a phrase takes a model.
        static let markedTitle: JSONValue = ["regex": #"^\s*[《『「][^《》『』「」]{1,40}[》』」]\s*$"#]
    }
}

// MARK: - Lists and objects read like the JSON they stand for

extension JSONValue: ExpressibleByArrayLiteral {
    init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
}
extension JSONValue: ExpressibleByDictionaryLiteral {
    init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
}
