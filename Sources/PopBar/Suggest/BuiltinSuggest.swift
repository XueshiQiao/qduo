import Foundation
import PluginModel
import Conditions

/// When QDuo's own actions are worth recommending. Known from what an action
/// is, so nothing has to be written, asked or stored: an action added years ago
/// has it too, and a better rule here reaches everybody.
///
///     the action's own `suggest`                       → that
///     a plugin action whose manifest has a `suggest`   → that
///     what the action is says enough (below)           → this table
///     anything else                                    → general
///
/// Three things a condition can be, and no more:
///
///     none (`general`)  → the action is never recommended: a web search suits
///                         any text, and whether to polish one is up to the person
///     a rule            → code tells, and its answer is final
///     only a sentence   → Jev is asked, and its answer is final
///
/// These are for everybody, so no language is written into them: "foreign" is
/// what is not this person's first language (`UserLanguages`), or the action's
/// own target.
enum BuiltinSuggest {

    /// `languages`: what a plugin's sentence is picked in.
    static func setting(for action: PopBarActionConfig, manifests: [String: PluginManifest] = [:],
                        languages: [String] = UserLanguages.preferred) -> SuggestSetting {
        // One that says nothing (a model found the action general) hides nothing.
        let own = SuggestSetting(action.suggest)
        return own == .general ? inherited(by: action, manifests: manifests, languages: languages) : own
    }

    /// What applies when the action says nothing itself.
    static func inherited(by action: PopBarActionConfig, manifests: [String: PluginManifest] = [:],
                          languages: [String] = UserLanguages.preferred) -> SuggestSetting {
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
        return builtin(action, languages: languages)
    }

    private static func builtin(_ action: PopBarActionConfig, languages: [String]) -> SuggestSetting {
        switch action.kind {
        case .pause, .settings, .inspect: return .never
        case .group, .copy, .speak, .shortcut, .script, .keystroke, .plugin: return .general
        case .quickLook, .revealInFinder, .openFile: return fits("path", Rule.path)
        case .webPreview, .qrCode: return fits("link", Rule.webAddress)
        case .addEvent: return fits("appointment", nil)
        case .openURL: return openURL(action.url ?? "", home: home(languages))
        case .transform: return transform(action.op.flatMap(TextTransform.init(rawValue:)), languages: languages)
        case .systemTranslate: return foreign(to: action.targetLanguage.map(TranslateDecision.language(ofTargetID:)) ?? home(languages))
        case .ai: return prompt(action.prompt, languages: languages)
        }
    }

    // MARK: - What the action works on

    /// The part of a selection an action takes; nil for all of it.
    ///
    ///     the action's own `takes`, also "selection"      → that
    ///     a plugin action whose manifest has a `takes`    → that
    ///     an address opened as it is, a mail, a parcel, a
    ///     flight, a file, JSON                            → that, here
    static func takes(_ action: PopBarActionConfig, manifests: [String: PluginManifest] = [:]) -> TakenPart? {
        guard !action.isUnsupported else { return nil }
        if let own = action.takes { return TakenPart.parse(own.plugin, path: "takes").0 }
        switch action.kind {
        case .plugin:
            guard let id = action.plugin, let name = action.pluginAction,
                  let declared = manifests[id]?.actions.first(where: { $0.id == name })?.takes else { return nil }
            return TakenPart.parse(declared, path: "takes").0
        case .openURL:
            let template = action.url ?? ""
            if URLTemplate.isSelectionOnly(template) { return .kind(.url) }
            // Not `mailto:?body={text}`, which sends the text.
            if template.lowercased().hasPrefix("mailto:" + URLTemplate.placeholder) { return .kind(.email) }
            switch site(of: template) {
            case .parcels: return Rule.parcelInText
            case .flights: return Rule.flightInText
            case nil: return nil
            }
        case .webPreview: return .kind(.url)
        case .quickLook, .revealInFinder, .openFile: return .kind(.path)
        case .transform:
            return [TextTransform.jsonPretty, .jsonMinify].contains(action.op.flatMap(TextTransform.init(rawValue:))) ? .kind(.json) : nil
        default: return nil
        }
    }

    /// Sites that look up one sort of number.
    private enum Site { case parcels, flights }

    private static func site(of template: String) -> Site? {
        let host = host(of: template)
        if isHost(host, "kuaidi100.com", "17track.net") { return .parcels }
        if isHost(host, "flightaware.com", "flightradar24.com", "variflight.com") { return .flights }
        return nil
    }

    private static func host(of template: String) -> String {
        URL(string: template.components(separatedBy: URLTemplate.placeholder)[0])?.host?.lowercased() ?? ""
    }

    private static func isHost(_ host: String, _ names: String...) -> Bool { names.contains { host == $0 || host.hasSuffix("." + $0) } }

    private static func fits(_ name: String, _ rule: JSONValue?) -> SuggestSetting {
        var suggest = ActionSuggest(text: L("suggest.builtin.\(name)"), rule: rule, source: .builtin)
        if rule == nil { suggest.question = questions[name] }
        return .fits(suggest)
    }

    /// For Jev, in English whatever language the app is in. On 252 made-up texts
    /// it took 1 for a place that was none; asked in Chinese, 7 (2027-01-01).
    /// Measure again before changing a word.
    static let questions = [
        "place": "The selection is an address, or the name of a place that can be found on a map",
        "title": "The selection is the title of a film, a series or a book",
        "appointment": "The selection is something to do or attend at a particular date or time",
        "mistakes": "The selection contains a spelling, typing or grammar mistake",
    ]

    // MARK: - Languages

    /// The first language this person reads, as text is recognised ("zh-Hans", "ja").
    private static func home(_ languages: [String]) -> String {
        TranslateDecision.systemPreferredLanguages(from: languages).first ?? "en"
    }

    /// Both ways of writing Chinese are one language to who reads either.
    private static func tested(_ language: String) -> String { TranslateDecision.isChinese(language) ? "zh" : language }

    private static func words(_ name: String, not language: String) -> String {
        let shown = LocalizationOverride.locale.localizedString(forIdentifier: tested(language)) ?? language
        return String(format: L("suggest.builtin.\(name)"), shown)
    }

    /// Something to read that is not in `language`.
    private static func foreign(to language: String) -> SuggestSetting {
        .fits(ActionSuggest(text: words("foreignText", not: language), rule: Rule.sentence(notIn: tested(language)), source: .builtin))
    }

    private static func word(notIn home: String) -> SuggestSetting {
        .fits(ActionSuggest(text: words("word", not: home), rule: Rule.word(notIn: tested(home)), source: .builtin))
    }

    // MARK: - By kind

    private static func openURL(_ template: String, home: String) -> SuggestSetting {
        if URLTemplate.isSelectionOnly(template) { return fits("oneLink", Rule.webAddress) }
        switch URLTemplate.writtenScheme(of: template) {
        case "dict", "eudic": return word(notIn: home)
        case "mailto": return fits("email", ["is": "email"])
        case "tel", "facetime", "sms": return fits("phone", ["is": "phone"])
        case "maps": return fits("place", nil)
        default: break
        }
        switch site(of: template) {
        case .parcels: return fits("parcel", Rule.parcel)
        case .flights: return fits("flight", Rule.flight)
        case nil: break
        }
        let host = host(of: template)
        if isHost(host, "douban.com", "imdb.com", "themoviedb.org", "goodreads.com") {
            return fits("title", nil)
        }
        if isHost(host, "merriam-webster.com", "dictionary.cambridge.org", "youdao.com", "dict.cn", "etymonline.com", "vocabulary.com") {
            return word(notIn: home)
        }
        if isHost(host, "maps.google.com", "maps.apple.com", "amap.com", "map.baidu.com") { return fits("place", nil) }
        return .general
    }

    private static func transform(_ op: TextTransform?, languages: [String]) -> SuggestSetting {
        let chinese = TranslateDecision.systemPreferredLanguages(from: languages).first(where: TranslateDecision.isChinese)
        switch op {
        // Into the way of writing this person uses.
        case .toSimplified: return chinese == "zh-Hans" ? fits("traditional", Rule.traditional) : .general
        case .toTraditional: return chinese == "zh-Hant" ? fits("simplified", Rule.simplified) : .general
        // For who is learning Chinese.
        case .pinyin: return chinese == nil ? fits("chinese", ["lang": "zh", "script": ["han"]]) : .general
        case .jsonPretty: return fits("json", ["is": "json"])
        case .jsonMinify: return fits("longJSON", ["is": "json", "lines": ["min": 2]])
        case .urlDecode: return fits("encoded", ["regex": #"(?:%[0-9A-Fa-f]{2}){2,}|%[0-9A-Fa-f]{2}.*%[0-9A-Fa-f]{2}"#])
        case .cleanURL: return fits("tracking", Rule.trackedAddress)
        case .uniqueLines: return fits("repeatedLines", Rule.repeatedLines)
        case .joinLines: return fits("brokenLines", Rule.brokenLines)
        case .trim: return fits("outerSpace", Rule.outerSpace)
        case .spaceCJK:
            return fits("mixed", ["editable": true, "regex": #"\p{Han}[A-Za-z0-9]|[A-Za-z0-9]\p{Han}"#])
        case .count: return .never
        case .uppercase, .lowercase, .titleCase, .sentenceCase, .camelCase, .snakeCase, .kebabCase,
             .sortLines, .reverseLines, .urlEncode, nil:
            return .general
        }
    }

    /// The prompts QDuo ships, recognised word for word: one the user changed
    /// may do something else.
    private static func prompt(_ prompt: String, languages: [String]) -> SuggestSetting {
        typealias Prompts = ActionTemplates.Prompts
        if let target = DefaultActions.target(ofTranslatePrompt: prompt) { return foreign(to: target) }
        if prompt.hasPrefix(Prompts.explainErrorTask) { return fits("error", Rule.errorMessage) }
        switch prompt {
        case Prompts.grammar: return fits("mistakes", nil)
        case Prompts.summarize: return fits("longText", Rule.longText)
        case Prompts.analyze(languages: languages), Prompts.analyze(languages: ["zh-Hans"]): return foreign(to: home(languages))
        case Prompts.explainCode: return fits("code", ["is": "code"])
        default: return .general
        }
    }

    // MARK: - What has none on purpose

    /// The actions QDuo ships without a condition. A new one that is in neither
    /// place was forgotten, and a test says so.
    static func hasNoneOnPurpose(_ action: PopBarActionConfig) -> Bool {
        switch action.kind {
        // Any text can be copied, read aloud or handed to a script.
        case .group, .copy, .speak, .shortcut, .script, .keystroke: return true
        case .openURL:
            let hosts = ["google.com", "baidu.com", "bing.com", "duckduckgo.com", "kagi.com", "wikipedia.org", "github.com", "chatgpt.com", "claude.ai"]
            let host = URL(string: (action.url ?? "").components(separatedBy: URLTemplate.placeholder)[0])?.host ?? ""
            return URLTemplate.writtenScheme(of: action.url ?? "") == "obsidian" || hosts.contains { host == $0 || host.hasSuffix("." + $0) }
        case .transform:
            switch action.op.flatMap(TextTransform.init(rawValue:)) {
            case .uppercase, .lowercase, .titleCase, .sentenceCase, .camelCase, .snakeCase, .kebabCase, .sortLines, .reverseLines,
                 .urlEncode, .toSimplified, .toTraditional, .pinyin: return true
            default: return false
            }
        // How to word a text is the writer's choice, not the text's.
        case .ai:
            return [DefaultActions.polishPrompt, DefaultActions.explainPrompt, ActionTemplates.Prompts.formal, ActionTemplates.Prompts.casual,
                    ActionTemplates.Prompts.concise].contains(action.prompt)
        default: return false
        }
    }

    // MARK: - Rules used more than once

    enum Rule {
        /// What reads as letters and is not language. JSON cut off half way, or
        /// written with single quotes, is not JSON and not language either.
        static let notLanguage: JSONValue = ["any": [
            ["is": ["url", "email", "path", "number", "phone", "math", "json", "code"]],
            ["regex": #"^\s*[\[{]\s*["'\[{]"#],
            // A token with its header: Authorization: Bearer eyJ…
            ["regex": #"\beyJ[\w-]{8,}\.eyJ"#],
        ]]
        /// Up to four words that all start with a capital: a name.
        static let properName: JSONValue = ["regex": #"^\s*(?:\p{Lu}[\p{L}.'’-]*[\s,]*){1,4}$"#]

        static let path: JSONValue = ["is": "path", "lines": ["max": 1]]
        static let webAddress: JSONValue = ["is": "url", "lines": ["max": 1]]
        static let trackedAddress: JSONValue = [
            "has": "url", "regex": ["pattern": #"[?&](?:utm_\w+|fbclid|gclid|msclkid|igshid|spm|si|mc_cid|mc_eid|share_\w+)="#, "flags": "i"],
        ]

        /// Numbers that say themselves whose they are. Most couriers' are only
        /// digits, which an order number or a time in milliseconds is as well.
        private static let parcelCode = #"(?:SF\d{12,15}|YT\d{13}|JT\d{13}|JD[A-Z]{0,3}\d{10,15}|DPK\d{12}|[A-Z]{2}\d{9}[A-Z]{2}|1Z[0-9A-Z]{16})"#
        static let parcel: JSONValue = ["lines": ["max": 1], "regex": .string(#"^\s*"# + parcelCode + #"\s*$"#)]
        /// Among words, digits alone are one too when the words right before them
        /// say so: 您的快递 773012345678901 已发出. Not 订单号.
        static let parcelInText = TakenPart.pattern(
            #"(?<![A-Za-z0-9])("# + parcelCode
                + #"|(?<=(?:快递|快件|运单|物流|包裹|(?<!订)单号|中通|圆通|申通|韵达|极兔|顺丰|邮政|(?i:EMS|parcel|package|tracking))[^\d\n]{0,15})\d{12,15})(?![A-Za-z0-9])"#,
            caseInsensitive: false)
        /// The codes of airlines, without those that are common abbreviations of
        /// something else (AM, AI, AC, TV).
        private static let flightCode = #"(?:CA|MU|CZ|HU|FM|MF|ZH|3U|SC|HO|9C|KN|GS|8L|G5|EU|GJ|QW|BK|CX|KA|HX|UO|CI|BR|NX|SQ|TR|TG|MH|AK|VN|VJ|PR|5J|GA|JL|NH|KE|OZ|7C|6E|UL|EK|EY|QR|TK|LH|LX|OS|BA|VS|AF|KL|IB|AZ|SK|AY|SU|LO|TP|FR|W6|UA|AA|DL|WN|B6|WS|QF|JQ|NZ|VA)\s?\d{3,4}"#
        static let flight: JSONValue = ["lines": ["max": 1], "regex": .string(#"^\s*"# + flightCode + #"\s*$"#)]
        /// Among words, `PR 1234` is a pull request and `CI 2027` a year: the text
        /// has to speak of flying as well.
        static let flightInText: TakenPart = {
            let flying = #"(?:航班|班机|航空|起飞|飞往|飞抵|降落|登机|值机|机场|机票|延误|(?i:\b(?:flight|airline|airport|boarding|depart|arriv|terminal)))"#
            return .pattern(#"(?<![A-Za-z0-9])("# + flightCode + #")(?![A-Za-z0-9])(?:(?=[\s\S]{0,200}"# + flying + #")|(?<="# + flying + #"[\s\S]{0,200}))"#,
                            caseInsensitive: false)
        }()
        /// How programs, compilers, shells and logs report that something failed.
        static let errorMessage: JSONValue = [
            "regex": #"(?m)^\s*(?:Traceback \(most recent call last\)|Exception in thread|npm ERR!|fatal(?: error)?:|panic:|(?:\S+: )?error(?:\[\w+\])?:|curl: \(\d+\)|zsh: |bash: )|\b\w*(?:Error|Exception)\b(?::|\s+at\b)|\bFatal error:|\bERROR\b|^\s+at \S+.*[(:]\S+:\d+|Segmentation fault|(?i:command not found|permission denied|no such file or directory)"#,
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

        /// The same the other way round, for who writes Traditional. Only characters
        /// Traditional never uses; 后 and 里 are in both.
        static let simplified: JSONValue = [
            "regex": "[这个们来时会说为请对过还点东车马门开关学国语书写买卖读话该谁让变应业务产质员问间见现视觉观长张场报纸线级结给经网总统继续体号处备动电脑软机构样标权欢乐区医药单吗么与无远进运达选边页题类愿飞饭馆]",
            "lang": "zh",
        ]

        /// One word of a language that is not `language`, or a short phrase. A
        /// phrase of Latin words starting with a capital is a name, and capitals
        /// inside a word (iPhone, useState, NASA) are not what a dictionary has.
        static func word(notIn language: String) -> JSONValue { [
            "not": ["any": [["lang": .string(language)], notLanguage]],
            "lines": ["max": 1], "length": ["min": 2, "max": 40],
            "regex": #"^[\s"'“‘「『（(]*(?:\p{L}[\p{Ll}\p{Lo}\p{Lm}'’-]+|\p{Ll}[\p{Ll}'’-]*(?:\s\p{L}[\p{Ll}'’-]*){1,3}|[\p{Han}\p{Hiragana}\p{Katakana}ー]{1,10})[\s\p{P}]*$"#,
        ] }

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

        /// Long in Chinese is a few hundred characters, in English a thousand.
        static let longText: JSONValue = [
            "not": ["is": ["json", "code"]],
            "any": [["script": ["han", "kana", "hangul"], "length": ["min": 260]], ["length": ["min": 900]]],
        ]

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
