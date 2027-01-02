import Foundation

/// What running an action *presents* — the open-ended output axis. An action's job
/// is to produce one of these; the session's `present(_:)` routes each case to its
/// surface (nothing / the result panel / the web-preview window). Adding a future
/// output type (e.g. `case markdownPreview(String)`, `case image(URL)`) is a new
/// case here + one routing branch — the action-execution and selection layers don't
/// change.
enum PopBarPresentation {
    /// No UI — just dismiss (e.g. Copy).
    case none
    /// A text/Markdown page in the popup panel that is a report about the
    /// selection rather than a result made from it (a character count).
    case result(String)
    /// The action failed; the message says why. Shown exactly like `result` —
    /// kept apart so the run is known to have failed (the History page marks it).
    case error(String)
    /// The selection's associated link, in the floating mini-browser.
    case webPreview(URL)
    /// A local file, in the floating Quick Look window.
    case quickLook(URL)
    /// A local path, shown in Finder. A folder opens in place; a file is revealed
    /// and selected inside its parent — two different `NSWorkspace` calls, so the
    /// flag is carried here rather than re-checked on disk at present time.
    case revealInFinder(URL, isDirectory: Bool)
    /// A local file, in the app macOS opens it with.
    case openFile(URL, at: PathResolver.Place?)
    /// An appointment, as a file for the calendar app, and what it is about.
    case event(URL, summary: String)
    /// A web address as a QR code.
    case qrCode(String)
    /// Text an action PRODUCED (an AI answer, a transform, a shortcut's output),
    /// as opposed to a message about it. Where it goes — the panel, in place of
    /// the selection, after it, or the clipboard — is the action's `output`, so
    /// the session routes it, not the action.
    case output(String)
    /// A URL for another app to open: the browser, the dictionary, Obsidian…
    case openExternal(URL)
    /// Read the text aloud (or stop reading, if something already is).
    case speak(String)
    /// Pause the popup, exactly as the menu bar's Pause does.
    case pause
    /// Show what the selection's element is to the accessibility API.
    case inspect
    /// Open the app's settings window.
    case openSettings
}

/// Where an action's produced text goes. Stored as a string on the action (see
/// `PopBarActionConfig.output`), so a value added by a newer build survives an
/// older one rewriting the file; an unknown value behaves as `.panel`.
enum ActionOutput: String, CaseIterable {
    /// Shown in the result panel, which offers a Replace button when the
    /// selection can take one. The default: nothing is written into a document
    /// unless the action says so.
    case panel
    /// Shown in the result panel as the selection above the result, with what was
    /// removed and what was added marked, so a rewrite is checked before Replace
    /// puts it in place (issue #12). The panel can also show the result alone.
    case compare
    /// Put in place of the selection.
    case replace
    /// Put after the selection, which is kept.
    case append
    /// Put on the clipboard; nothing is shown.
    case copy
}

/// Where the `openURL` kind opens its page. Stored as a string, like `output`.
enum OpenURLTarget: String, CaseIterable {
    /// The default browser — or, for a non-web scheme (`dict://`, `obsidian://`),
    /// whatever app owns that scheme.
    case browser
    /// The popup's own floating mini-browser. Web pages only.
    case preview
}

/// Optional per-action model override. The API key is resolved per-provider from
/// the Keychain, so an override only names provider / model / thinking — you set
/// each provider's key once in settings and any action can use it.
struct ModelOverride: Codable, Equatable {
    var provider: String
    var model: String
    var reasoningEffort: String
}

/// A user-configurable capsule action, persisted as JSON. The list is fully
/// editable (add / edit / delete / reorder); the defaults below are just the
/// initial seed.
struct PopBarActionConfig: Codable, Identifiable, Equatable {

    enum Kind: String, Codable {
        case copy           // local: write the selection to the clipboard
        case ai             // send `prompt` + the selection to a model
        case webPreview     // local: open the selection's associated link in the mini-browser
        case quickLook      // local: Quick Look the selected path (folders open in Finder)
        case revealInFinder // local: show the selected path in Finder
        case openFile       // local: open the selected path in the app macOS opens it with
        case addEvent       // local: the appointment in the text, handed to the calendar app
        case qrCode         // local: the selected address as a QR code
        case openURL        // local: fill `url`'s {text} with the selection and open it
        case speak          // read the selection aloud with a reader (system voice or a cloud TTS)
        case transform      // local: a `TextTransform` named by `op`
        case shortcut       // run the macOS Shortcut named `shortcut` on the selection
        case script         // run the shell command `script` on the selection
        case keystroke      // press the one key combination in `keys`, in the app the text was selected in
        case systemTranslate // a translation engine, no key or prompt: macOS's own (15+) or Bilibili's (`engine`)
        case pause          // pause the popup, like the menu bar's Pause (the selection is ignored)
        case inspect        // debug: show the selection's accessibility element and its path
        case settings       // open the app's settings window (the selection is ignored)
        /// An action of an installed plugin: `plugin` (its id) and `action` (the
        /// action's id in its manifest). docs/plugin-system.html, section 9.
        case plugin
        /// A group that runs nothing itself: it only holds `children`. On the
        /// wheel it unfolds a second ring; in the capsule it opens a dropdown.
        /// A group that also DOES something when clicked has that kind instead
        /// (issue #16) — see `isGroup`.
        case group
    }

    var schemaVersion: Int
    var id: String
    var title: String
    var iconSymbol: String
    /// The user's own picture for this action: a file name in
    /// `ActionIconStore.directory`, or a path. nil = draw `iconSymbol`, which is
    /// also what is drawn when the file cannot be read and by a build that does
    /// not know this key.
    var iconImage: String?
    var kind: Kind
    /// System prompt (used when `kind == .ai`).
    var prompt: String
    /// nil = use the global default model.
    var modelOverride: ModelOverride?

    // Kind-specific parameters. Flat, like `prompt`, and each one optional so it
    // is only written for the kind that uses it. The ones with a fixed set of
    // values (`openIn`, `op`, `output`) are held as the RAW STRING rather than an
    // enum: once a key is known to this build, `extra` no longer protects its
    // value, and decoding an enum would drop or rewrite a value a newer build
    // wrote — the same trap `unsupportedKindRaw` exists for.

    /// `openURL`: the address, with `{text}` standing for the selection
    /// (encoded as one query value).
    var url: String?
    /// `openURL`: an `OpenURLTarget` raw value. nil = browser.
    var openIn: String?
    /// `transform`: a `TextTransform` raw value.
    var op: String?
    /// `shortcut`: the name of the Shortcut to run.
    var shortcut: String?
    /// `script`: a shell command, run by the user's login shell with the
    /// selection on standard input.
    var script: String?
    /// `keystroke`: one key combination, written the same way as `popup.hotKey`
    /// (`"delete"`, `"shift+cmd+k"`). A string, not a `KeyCombo`: a value this
    /// build cannot parse is kept and written back unchanged.
    var keys: String?
    /// `speak`: the id of the reader to use (`SpeechSettingsStore`). nil = the
    /// default reader chosen in settings.
    var reader: String?
    /// `systemTranslate`: the language to translate into, as the system names
    /// it ("zh", "zh-TW", "en-GB"). Chosen by the user; nil until they do.
    var targetLanguage: String?
    /// `systemTranslate`: what to do when the text is already in `targetLanguage`.
    /// nil follows the system's second language. "none" does not translate and
    /// shows the "already in this language" message. Any other value is a
    /// language id in the same form as `targetLanguage`.
    var secondLanguage: String?
    /// `systemTranslate`: which translator. nil = macOS's own (macOS 15+);
    /// "bilibili" = Bilibili's free online Index-Translate (`BilibiliTranslator`).
    var engine: String?
    /// `ai`, `transform`, `shortcut`, `script`, `systemTranslate`, `plugin`: an
    /// `ActionOutput` raw value. nil = the panel.
    var output: String?
    /// `plugin`: the plugin's id, e.g. "com.example.deepl".
    var plugin: String?
    /// `plugin`: the id of the action in the plugin's manifest. Written as `"action"`.
    var pluginAction: String?
    /// When the action shows up (any kind): a condition tree, the same form as a
    /// plugin manifest's `when` (docs/plugin-system.html, section 9). nil = always.
    /// For a plugin action, nil means the manifest's own `when` applies.
    var when: JSONValue?
    /// When the action is worth recommending (any kind): an object, or false for
    /// never. Read it through `BuiltinSuggest.setting(for:)`, which knows what
    /// applies when it is absent. Kept raw, so a form this build does not know
    /// is written back unchanged.
    var suggest: JSONValue?
    /// The part of the selection the action works on (any kind), in the form
    /// `TakenPart` reads: "url", a pattern, or "selection" for all of it. Read it
    /// through `BuiltinSuggest.takes(_:)`, which knows what applies when it is absent.
    var takes: JSONValue?

    /// Where this action's produced text goes. `count` is a report about the
    /// selection, never a stand-in for it, so it always goes to the panel.
    var outputMode: ActionOutput {
        if kind == .transform, op == TextTransform.count.rawValue { return .panel }
        return output.flatMap(ActionOutput.init(rawValue:)) ?? .panel
    }

    /// Whether this kind produces text that `output` applies to. `keystroke`
    /// presses a key and produces nothing, so it is not in this list.
    var hasOutput: Bool { [.ai, .transform, .shortcut, .script, .systemTranslate, .plugin].contains(kind) }

    var openTarget: OpenURLTarget { openIn.flatMap(OpenURLTarget.init(rawValue:)) ?? .browser }

    /// Sub-actions, shown on the wheel's second ring when this one is hovered.
    /// Empty = an ordinary action.
    ///
    /// Exactly ONE level deep, by design and by enforcement: a child's own
    /// children are dropped on decode. The wheel can draw two rings and no more, so
    /// a deeper file (hand-edited, or written by some future build) degrades to
    /// something this UI can actually show instead of silently hiding actions.
    var children: [PopBarActionConfig] = []

    /// The name other apps run this action by, through the app's URL scheme
    /// (`ActionURL`). nil = it cannot be run that way, which is how every action
    /// starts: each one is turned on by itself.
    var urlName: String?

    /// It has sub-actions right now, so the popup unfolds it.
    var hasChildren: Bool { !children.isEmpty }

    /// This is a copy shown among the recommendations. Only in memory: never
    /// read from the config or written to it.
    var isSuggested = false
    /// Why it is recommended, and who said so. Only in memory as well.
    var suggestReason: String?
    /// In the "Recommended" button, which has an id of its own: the id of the
    /// action it shows. Only in memory.
    var standsForID: String?

    /// Marks an action of any other kind as a group while it has no children
    /// yet (or no longer): without it, a group that was given something to do on
    /// click and then emptied would stop being a place to drop actions into.
    /// Written as `"group": true`; never needed for `kind: group`.
    var marksGroup: Bool?

    /// A group: an action that holds others, or is there to. Pointing at it
    /// unfolds its children; clicking it runs it, unless its kind is `.group`,
    /// which runs nothing (issue #16).
    var isGroup: Bool { kind == .group || hasChildren || marksGroup == true }

    /// A group whose click does something, as opposed to one that only unfolds.
    var isGroupThatRuns: Bool { isGroup && kind != .group }

    /// The literal `kind` string from disk when THIS build does not recognise it —
    /// i.e. the action was written by a newer build. Nil for every kind this
    /// build understands.
    ///
    /// It exists so an older build cannot destroy a newer one's actions. The
    /// released app and a dev build read the SAME `popbar-actions.json` (it is not
    /// scoped by bundle id), so the older one routinely loads kinds it has never
    /// heard of. Decoding those as `.ai` is fine — there is nothing else it could
    /// do — but the *synthesised* encoder would then write `"kind":"ai"` back on
    /// the very next save, so reordering or editing an unrelated action would
    /// silently and permanently rewrite the newer ones. Round-tripping the
    /// original string means a save leaves them exactly as they were found.
    private var unsupportedKindRaw: String?

    /// Written by a newer build than this one, so it cannot be run here.
    var isUnsupported: Bool { unsupportedKindRaw != nil }

    /// Every key found on this action that this build does not know about.
    ///
    /// Same purpose as `unsupportedKindRaw`, generalized from one field to all of
    /// them. The actions live in a config file people edit by hand, and the rest
    /// of that file preserves unknown keys by being held as a JSON tree — but an
    /// action is decoded into THIS struct, so without somewhere to keep them, a
    /// key a newer build (or the user) put on an action would be dropped the next
    /// time anything in the list was edited, reordered or deleted.
    private var extra: [String: JSONValue] = [:]

    init(id: String = UUID().uuidString, title: String, iconSymbol: String,
         kind: Kind, prompt: String = "", modelOverride: ModelOverride? = nil) {
        self.schemaVersion = 1
        self.id = id
        self.title = title
        self.iconSymbol = iconSymbol
        self.kind = kind
        self.prompt = prompt
        self.modelOverride = modelOverride
        self.unsupportedKindRaw = nil
    }

    /// An unsupported action decodes as `.ai`, but it must not be RUN as one —
    /// it has no prompt and was never meant for the model.
    var isAI: Bool { kind == .ai && !isUnsupported }
    var isWebPreview: Bool { kind == .webPreview }
    /// Acts on a local file/folder named by the selection (`PathResolver`).
    var isPathAction: Bool { kind == .quickLook || kind == .revealInFinder || kind == .openFile }

    // Forward-compatible decode: tolerate older/newer payloads missing fields.
    enum CodingKeys: String, CodingKey, CaseIterable {
        case schemaVersion, id, title, iconSymbol, iconImage, kind, prompt, modelOverride, children
        case url, openIn, op, shortcut, script, keys, output, reader, targetLanguage, secondLanguage, engine
        case marksGroup = "group"
        case urlName
        case plugin, when, suggest, takes
        case pluginAction = "action"
    }
    private static let knownKeys = Set(CodingKeys.allCases.map(\.stringValue))
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = (try? c.decode(Int.self, forKey: .schemaVersion)) ?? 1
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        iconSymbol = (try? c.decode(String.self, forKey: .iconSymbol)) ?? "sparkles"
        iconImage = try? c.decodeIfPresent(String.self, forKey: .iconImage)
        let rawKind = try? c.decode(String.self, forKey: .kind)
        let knownKind = rawKind.flatMap(Kind.init(rawValue:))
        kind = knownKind ?? .ai
        // Only a kind that was PRESENT but unreadable came from a newer build. A
        // MISSING one is just an old or partial record, and stays a plain AI
        // action exactly as it always did.
        unsupportedKindRaw = (knownKind == nil) ? rawKind : nil
        prompt = (try? c.decode(String.self, forKey: .prompt)) ?? ""
        modelOverride = try? c.decodeIfPresent(ModelOverride.self, forKey: .modelOverride)
        url = try? c.decodeIfPresent(String.self, forKey: .url)
        openIn = try? c.decodeIfPresent(String.self, forKey: .openIn)
        op = try? c.decodeIfPresent(String.self, forKey: .op)
        shortcut = try? c.decodeIfPresent(String.self, forKey: .shortcut)
        script = try? c.decodeIfPresent(String.self, forKey: .script)
        keys = try? c.decodeIfPresent(String.self, forKey: .keys)
        output = try? c.decodeIfPresent(String.self, forKey: .output)
        reader = try? c.decodeIfPresent(String.self, forKey: .reader)
        targetLanguage = try? c.decodeIfPresent(String.self, forKey: .targetLanguage)
        secondLanguage = try? c.decodeIfPresent(String.self, forKey: .secondLanguage)
        engine = try? c.decodeIfPresent(String.self, forKey: .engine)
        marksGroup = try? c.decodeIfPresent(Bool.self, forKey: .marksGroup)
        urlName = try? c.decodeIfPresent(String.self, forKey: .urlName)
        plugin = try? c.decodeIfPresent(String.self, forKey: .plugin)
        pluginAction = try? c.decodeIfPresent(String.self, forKey: .pluginAction)
        when = try? c.decodeIfPresent(JSONValue.self, forKey: .when)
        suggest = try? c.decodeIfPresent(JSONValue.self, forKey: .suggest)
        takes = try? c.decodeIfPresent(JSONValue.self, forKey: .takes)
        // Flatten anything deeper than one level (see `children`). Decoding is
        // deliberately lenient here for the same reason every other field is: a
        // malformed children array must not throw away the whole action list.
        let decodedChildren = (try? c.decode([PopBarActionConfig].self, forKey: .children)) ?? []
        children = decodedChildren.map { child in
            var flat = child
            flat.children = []
            return flat
        }
        // An action that arrives holding others is a group for good: marked, so
        // that dragging its last child out does not quietly turn it back into
        // an ordinary action that nothing can be dropped into.
        if kind != .group, !children.isEmpty { marksGroup = true }

        // Anything else the object carried. Read through a container keyed by a
        // key type that accepts any string, minus the fields above.
        if let any = try? decoder.container(keyedBy: AnyCodingKey.self) {
            var found: [String: JSONValue] = [:]
            for key in any.allKeys where !Self.knownKeys.contains(key.stringValue) {
                if let value = try? any.decode(JSONValue.self, forKey: key) {
                    found[key.stringValue] = value
                }
            }
            extra = found
        }
    }

    /// Hand-written ONLY so `kind` can round-trip a value this build does not
    /// recognise (see `unsupportedKindRaw`). Every other field is encoded exactly
    /// as the synthesised version would.
    func encode(to encoder: Encoder) throws {
        // One container for both the known fields and `extra`, keyed by a type
        // that accepts any string — asking the same encoder for a second keyed
        // container of a different key type is a trick that works until it does
        // not, and there is nothing to gain from it here.
        var c = encoder.container(keyedBy: AnyCodingKey.self)
        func key(_ k: CodingKeys) -> AnyCodingKey { AnyCodingKey(k.stringValue) }

        try c.encode(schemaVersion, forKey: key(.schemaVersion))
        try c.encode(id, forKey: key(.id))
        try c.encode(title, forKey: key(.title))
        try c.encode(iconSymbol, forKey: key(.iconSymbol))
        try c.encodeIfPresent(iconImage, forKey: key(.iconImage))
        try c.encode(unsupportedKindRaw ?? kind.rawValue, forKey: key(.kind))
        // Only an action that has a prompt writes one: a Speak or Search action
        // carrying `"prompt": ""` is noise in a file people read. Decoding already
        // treats a missing prompt as empty, so nothing is lost.
        if !prompt.isEmpty { try c.encode(prompt, forKey: key(.prompt)) }
        try c.encodeIfPresent(modelOverride, forKey: key(.modelOverride))
        try c.encodeIfPresent(url, forKey: key(.url))
        try c.encodeIfPresent(openIn, forKey: key(.openIn))
        try c.encodeIfPresent(op, forKey: key(.op))
        try c.encodeIfPresent(shortcut, forKey: key(.shortcut))
        try c.encodeIfPresent(script, forKey: key(.script))
        try c.encodeIfPresent(keys, forKey: key(.keys))
        try c.encodeIfPresent(output, forKey: key(.output))
        try c.encodeIfPresent(reader, forKey: key(.reader))
        try c.encodeIfPresent(targetLanguage, forKey: key(.targetLanguage))
        try c.encodeIfPresent(secondLanguage, forKey: key(.secondLanguage))
        try c.encodeIfPresent(engine, forKey: key(.engine))
        if marksGroup == true { try c.encode(true, forKey: key(.marksGroup)) }
        try c.encodeIfPresent(urlName, forKey: key(.urlName))
        try c.encodeIfPresent(plugin, forKey: key(.plugin))
        try c.encodeIfPresent(pluginAction, forKey: key(.pluginAction))
        try c.encodeIfPresent(when, forKey: key(.when))
        try c.encodeIfPresent(suggest, forKey: key(.suggest))
        try c.encodeIfPresent(takes, forKey: key(.takes))
        // Only written when there is something to write, so an action that never
        // had children does not grow an empty array.
        if !children.isEmpty { try c.encode(children, forKey: key(.children)) }

        // Written last, and never allowed to shadow a field this build owns.
        for (name, value) in extra.sorted(by: { $0.key < $1.key })
        where !Self.knownKeys.contains(name) {
            try c.encode(value, forKey: AnyCodingKey(name))
        }
    }
}

/// Default system prompts + the seed action set (localized titles at seed time;
/// thereafter they are user-editable free text).
///
/// Translate and Explain ask for the key phrases in bold (2026-12-06): the result
/// is skimmed, and the panel draws Markdown. A bold request merely appended after
/// "Output ONLY the translation" was ignored by the model in every trial; a
/// separate rule with an example was followed in every paragraph.
enum DefaultActions {

    /// Into the first language this person reads; what is in it already, into the
    /// second, as the system translator does.
    static var translatePrompt: String { translatePrompt(languages: UserLanguages.preferred) }

    static func translatePrompt(languages: [String]) -> String {
        let first = TranslateDecision.systemPreferredLanguages(from: languages).first ?? "en"
        // Chinese has gone into English since the first version.
        let second = first == "zh-Hans" ? "en" : TranslateDecision.systemSecondLanguage(locales: languages)
        return translatePrompt(from: englishName(first, isBroad: true), other: englishName(second), into: englishName(first))
    }

    /// The language a prompt made by `translatePrompt` translates into; nil for
    /// any other prompt.
    static func target(ofTranslatePrompt prompt: String) -> String? {
        let parts = translatePrompt(from: "\u{1}", other: "\u{1}", into: "\u{1}").components(separatedBy: "\u{1}")
        guard prompt.hasPrefix(parts[0]), prompt.hasSuffix(parts[3]), let from = prompt.range(of: parts[2]),
              from.upperBound <= prompt.index(prompt.endIndex, offsetBy: -parts[3].count) else { return nil }
        return codesByName[String(prompt[from.upperBound..<prompt.index(prompt.endIndex, offsetBy: -parts[3].count)])]
    }

    private static let codesByName = Dictionary(LanguageDetection.codes.map { (englishName($0), $0) }, uniquingKeysWith: { a, _ in a })

    /// `isBroad`: "Chinese", however it is written.
    static func englishName(_ language: String, isBroad: Bool = false) -> String {
        if TranslateDecision.isChinese(language) { return isBroad ? "Chinese" : language == "zh-Hant" ? "Traditional Chinese" : "Simplified Chinese" }
        return Locale(identifier: "en").localizedString(forIdentifier: language) ?? language
    }

    private static func translatePrompt(from source: String, other: String, into target: String) -> String { """
    You are a translation engine. Detect the language of the user's text: if it is \
    \(source), translate it into natural \(other); otherwise translate it into natural \
    \(target). Keep the layout of the original: every line break and blank \
    line stays where it is, so paragraphs and list items are neither merged nor split. \
    Output only the translation — no quotes, labels, or explanation.

    Bold rule (always apply): the translation is displayed as Markdown, and the \
    reader skims it. In EACH paragraph, wrap the single most important phrase — at \
    most two — in **double asterisks**, e.g. 这些发现**不影响 NIST 的后量子标准**。\
    A paragraph without a bold phrase is a mistake.
    """ }

    static let polishPrompt = """
    You are a writing editor. Rewrite the user's text to be clearer, more fluent and \
    natural, preserving its original language and meaning. Output ONLY the polished \
    text, with no quotes, labels, or explanation.
    """

    static let explainPrompt = """
    You are a concise explainer. Explain the meaning of the user's selected text (and \
    any notable terms or context) in 2-4 sentences. Respond in the same language as \
    the text. Output ONLY the explanation, and in it wrap the one or two key terms \
    or conclusions in Markdown bold, like **this**.
    """

    static func seed() -> [PopBarActionConfig] {
        [
            PopBarActionConfig(title: L("popbar.action.translate"), iconSymbol: "character.bubble",
                               kind: .ai, prompt: translatePrompt),
            polishAction(),
            PopBarActionConfig(title: L("popbar.action.explain"), iconSymbol: "lightbulb",
                               kind: .ai, prompt: explainPrompt),
            calculatorAction(),
            toolsGroup(),
            searchAction(),
            speakAction(),
            PopBarActionConfig(title: L("popbar.action.copy"), iconSymbol: "doc.on.doc",
                               kind: .copy),
        ]
    }

    /// The built-in calculator plugin (plugins/builtin): shows only when the
    /// selection looks like an expression, so it costs the ring nothing otherwise.
    static let calculatorPlugin = "dev.xueshi.calc"

    static func calculatorAction() -> PopBarActionConfig {
        var a = PopBarActionConfig(title: L("popbar.action.calculate"), iconSymbol: "function", kind: .plugin)
        a.plugin = calculatorPlugin
        a.pluginAction = "calculate"
        return a
    }

    /// Polish rewrites the selection, so it shows what it changed before Replace
    /// puts it in place (issue #12).
    static func polishAction() -> PopBarActionConfig {
        var a = PopBarActionConfig(title: L("popbar.action.polish"), iconSymbol: "wand.and.stars",
                                   kind: .ai, prompt: polishPrompt)
        a.output = ActionOutput.compare.rawValue
        return a
    }

    /// The seed's "Tools" group: actions used less often than the ring's own,
    /// folded together so they take one slot, not three. Only changes what a
    /// fresh config starts with; saved actions are the user's and stay as they are.
    static func toolsGroup() -> PopBarActionConfig {
        var group = PopBarActionConfig(title: L("popbar.action.tools"), iconSymbol: "wrench.and.screwdriver", kind: .group)
        group.children = [webPreviewAction(), settingsAction(), chatGPTAction()]
        return group
    }

    /// Open ChatGPT with the selection as the question — the "Ask ChatGPT"
    /// template, titled by the brand alone so it fits a ring slot in any language.
    static func chatGPTAction() -> PopBarActionConfig {
        openURL("ChatGPT", "bubble.left.and.bubble.right", "https://chatgpt.com/?q={text}")
    }

    /// The seed / migration "Web Preview" action.
    static func webPreviewAction() -> PopBarActionConfig {
        PopBarActionConfig(title: L("popbar.action.webpreview"), iconSymbol: "safari", kind: .webPreview)
    }

    /// Search the web for the selection, in the default browser.
    static func searchAction() -> PopBarActionConfig {
        openURL(L("popbar.action.search"), "magnifyingglass", "https://www.google.com/search?q={text}")
    }

    /// Read the selection aloud.
    static func speakAction() -> PopBarActionConfig {
        PopBarActionConfig(title: L("popbar.action.speak"), iconSymbol: "speaker.wave.2.fill", kind: .speak)
    }

    /// Translate with macOS's own translator. From the templates, on macOS 15+.
    /// No target language: the user picks one before it can be saved.
    static func systemTranslateAction() -> PopBarActionConfig {
        PopBarActionConfig(title: L("template.systemTranslate"), iconSymbol: "translate", kind: .systemTranslate)
    }

    /// Translate with Bilibili's free online service: no key, no account, any
    /// macOS. Ready to use as it comes: the target is the first of the user's
    /// languages the service has (English otherwise), and text already in it
    /// goes to the second language, as with the system translator.
    static func bilibiliTranslateAction(languages: [String] = UserLanguages.preferred) -> PopBarActionConfig {
        var action = PopBarActionConfig(title: L("template.bilibiliTranslate"), iconSymbol: "character.bubble",
                                        kind: .systemTranslate)
        action.engine = BilibiliTranslator.engineID
        action.targetLanguage = bilibiliDefaultTarget(locales: languages)
        return action
    }

    /// The seed's Translate, unchanged: an AI action with the seed's prompt, no
    /// model of its own and the default output.
    static func isUntouchedSeedTranslate(_ action: PopBarActionConfig) -> Bool {
        action.kind == .ai && target(ofTranslatePrompt: action.prompt) != nil && action.modelOverride == nil
            && action.output == nil && (action.children ?? []).isEmpty
    }

    /// `action` (the seed's Translate) as Bilibili's free translator. Everything
    /// else it has (id, name, icon, its name for URL runs) stays, so it keeps
    /// its place in the ring.
    static func freeTranslate(replacing action: PopBarActionConfig) -> PopBarActionConfig {
        var free = action
        let template = bilibiliTranslateAction()
        free.kind = template.kind
        free.prompt = ""
        free.engine = template.engine
        free.targetLanguage = template.targetLanguage
        free.secondLanguage = nil
        return free
    }

    /// "zh" for a Mac whose first language is Simplified Chinese, "zh-TW" for
    /// Traditional, "ja" for Japanese… "en" when the service lacks it.
    static func bilibiliDefaultTarget(locales: [String]) -> String {
        guard let first = locales.first else { return "en" }
        if TranslateDecision.sameLanguageCode(first, "zh") {
            return TranslateDecision.language(ofTargetID: first) == "zh-Hant" ? "zh-TW" : "zh"
        }
        return BilibiliTranslator.languages.first { !$0.id.hasPrefix("zh") && TranslateDecision.sameLanguageCode($0.id, first) }?.id ?? "en"
    }

    /// Pause the popup from the popup itself. Not in the seed: it is there for
    /// whoever wants a one-tap pause on their ring, from the templates.
    static func pauseAction() -> PopBarActionConfig {
        PopBarActionConfig(title: String(format: L("menu.pause.format"), Brand.name),
                           iconSymbol: "pause.circle", kind: .pause)
    }

    /// A debugging aid, from the templates: what the element holding the
    /// selection is and where it sits — what an ignore rule would match on.
    static func inspectAction() -> PopBarActionConfig {
        PopBarActionConfig(title: L("template.inspect"), iconSymbol: "scope", kind: .inspect)
    }

    /// Open the settings window from the ring or capsule. From the templates.
    static func settingsAction() -> PopBarActionConfig {
        PopBarActionConfig(title: L("template.settings"), iconSymbol: "gearshape", kind: .settings)
    }

    // MARK: - Builders

    static func openURL(_ title: String, _ icon: String, _ url: String,
                        in target: OpenURLTarget = .browser) -> PopBarActionConfig {
        var a = PopBarActionConfig(title: title, iconSymbol: icon, kind: .openURL)
        a.url = url
        if target != .browser { a.openIn = target.rawValue }
        return a
    }

    static func transform(_ title: String, _ icon: String, _ op: TextTransform) -> PopBarActionConfig {
        var a = PopBarActionConfig(title: title, iconSymbol: icon, kind: .transform)
        a.op = op.rawValue
        // A transform's result stands in for the selection, so the template puts
        // it there. The kind itself defaults to the panel (see `output`): a
        // hand-written transform never writes into a document by omission.
        if op.producesReplacement { a.output = ActionOutput.replace.rawValue }
        return a
    }

    static func ai(_ title: String, _ icon: String, _ prompt: String) -> PopBarActionConfig {
        PopBarActionConfig(title: title, iconSymbol: icon, kind: .ai, prompt: prompt)
    }
}

/// Ready-made actions the user adds from Settings → Actions → Add from Template.
/// Each is an ordinary action config, opened in the editor so it can be adjusted
/// before it is saved — there is no separate template format.
enum ActionTemplates {

    struct Section: Identifiable {
        let id: String
        let title: String
        let actions: [PopBarActionConfig]
    }

    /// How a template reads in the Add from Template menu. The two translators
    /// carry what tells them apart: both are free (no key), one stays on this
    /// Mac, the other sends the text online. Only the menu says so; the action
    /// keeps its short title, which is what the ring shows.
    static func menuTitle(for template: PopBarActionConfig) -> String {
        guard template.kind == .systemTranslate else { return template.title }
        // No engine named: macOS's own, on this Mac. Any engine named is a service.
        let tags = template.engine == nil ? "template.tags.onDevice" : "template.tags.online"
        return String(format: L(tags), template.title)
    }

    static func sections(languages: [String] = UserLanguages.preferred) -> [Section] {
        [
            Section(id: "ai", title: L("template.section.ai"), actions: [
                DefaultActions.ai(L("template.summarize"), "text.quote", Prompts.summarize),
                DefaultActions.ai(L("template.grammar"), "text.badge.checkmark", Prompts.grammar),
                toneGroup(),
                DefaultActions.ai(L("template.analyze"), "graduationcap", Prompts.analyze(languages: languages)),
                DefaultActions.ai(L("template.explainCode"), "chevron.left.forwardslash.chevron.right", Prompts.explainCode),
                DefaultActions.ai(L("template.explainError"), "ladybug", Prompts.explainError(languages: languages)),
            ]),
            Section(id: "text", title: L("template.section.text"), actions: systemTranslateTemplates(languages) + [
                DefaultActions.transform(L("transform.uppercase"), "textformat.size.larger", .uppercase),
                DefaultActions.transform(L("transform.lowercase"), "textformat.size.smaller", .lowercase),
                DefaultActions.transform(L("transform.titleCase"), "textformat", .titleCase),
                DefaultActions.transform(L("transform.sentenceCase"), "textformat.abc", .sentenceCase),
                DefaultActions.transform(L("transform.camelCase"), "textformat.alt", .camelCase),
                DefaultActions.transform(L("transform.snakeCase"), "textformat.alt", .snakeCase),
                DefaultActions.transform(L("transform.kebabCase"), "textformat.alt", .kebabCase),
                DefaultActions.transform(L("transform.joinLines"), "text.append", .joinLines),
                DefaultActions.transform(L("transform.trim"), "scissors", .trim),
                DefaultActions.transform(L("transform.sortLines"), "arrow.up.arrow.down", .sortLines),
                DefaultActions.transform(L("transform.uniqueLines"), "list.bullet", .uniqueLines),
                DefaultActions.transform(L("transform.reverseLines"), "arrow.up.arrow.down", .reverseLines),
                DefaultActions.transform(L("transform.toSimplified"), "character.zh", .toSimplified),
                DefaultActions.transform(L("transform.toTraditional"), "character.zh", .toTraditional),
                DefaultActions.transform(L("transform.pinyin"), "abc", .pinyin),
                DefaultActions.transform(L("transform.spaceCJK"), "text.word.spacing", .spaceCJK),
                DefaultActions.transform(L("transform.jsonPretty"), "curlybraces", .jsonPretty),
                DefaultActions.transform(L("transform.jsonMinify"), "curlybraces.square", .jsonMinify),
                DefaultActions.transform(L("transform.urlEncode"), "percent", .urlEncode),
                DefaultActions.transform(L("transform.urlDecode"), "percent", .urlDecode),
                DefaultActions.transform(L("transform.cleanURL"), "link", .cleanURL),
                DefaultActions.transform(L("transform.count"), "number", .count),
            ]),
            Section(id: "web", title: L("template.section.web"), actions: [
                DefaultActions.openURL("Google", "magnifyingglass", "https://www.google.com/search?q={text}"),
                DefaultActions.openURL(L("template.baidu"), "magnifyingglass", "https://www.baidu.com/s?wd={text}"),
                DefaultActions.openURL("Bing", "magnifyingglass", "https://www.bing.com/search?q={text}"),
                DefaultActions.openURL("DuckDuckGo", "magnifyingglass", "https://duckduckgo.com/?q={text}"),
                DefaultActions.openURL("Kagi", "magnifyingglass", "https://kagi.com/search?q={text}"),
                DefaultActions.openURL(L("template.wikipedia"), "book", "https://en.wikipedia.org/w/index.php?search={text}"),
                DefaultActions.openURL("GitHub", "chevron.left.forwardslash.chevron.right", "https://github.com/search?q={text}"),
                DefaultActions.openURL(L("template.dictionary"), "character.book.closed", "dict://{text}"),
                DefaultActions.openURL(L("template.maps"), "map", "maps://?q={text}"),
                DefaultActions.openURL(L("template.chatgpt"), "bubble.left.and.bubble.right", "https://chatgpt.com/?q={text}"),
                DefaultActions.openURL(L("template.claude"), "bubble.left.and.bubble.right", "https://claude.ai/new?q={text}"),
                DefaultActions.openURL(L("template.obsidian"), "note.text.badge.plus", "obsidian://new?content={text}"),
            ]),
            Section(id: "automation", title: L("template.section.automation"), actions: [
                DefaultActions.speakAction(),
                shortcutTemplate(),
                scriptTemplate(),
                keystrokeTemplate(),
                DefaultActions.pauseAction(),
                DefaultActions.inspectAction(),
                DefaultActions.settingsAction(),
            ]),
        ]
    }

    /// The system translator only where it can run: macOS 13/14 have no API
    /// that hands a translation back to the app. Bilibili's runs everywhere.
    private static func systemTranslateTemplates(_ languages: [String]) -> [PopBarActionConfig] {
        if #available(macOS 15.0, *) {
            return [DefaultActions.systemTranslateAction(), DefaultActions.bilibiliTranslateAction(languages: languages)]
        }
        return [DefaultActions.bilibiliTranslateAction(languages: languages)]
    }

    private static func toneGroup() -> PopBarActionConfig {
        var group = PopBarActionConfig(title: L("template.tone"), iconSymbol: "textformat.alt", kind: .group)
        group.children = [
            DefaultActions.ai(L("template.tone.formal"), "checkmark.seal", Prompts.formal),
            DefaultActions.ai(L("template.tone.casual"), "text.bubble", Prompts.casual),
            DefaultActions.ai(L("template.tone.concise"), "scissors", Prompts.concise),
        ]
        return group
    }

    private static func shortcutTemplate() -> PopBarActionConfig {
        var a = PopBarActionConfig(title: L("template.shortcut"), iconSymbol: "command", kind: .shortcut)
        a.shortcut = ""
        return a
    }

    private static func scriptTemplate() -> PopBarActionConfig {
        var a = PopBarActionConfig(title: L("template.script"), iconSymbol: "terminal", kind: .script)
        // A harmless example that shows the contract: the selection arrives on
        // standard input, whatever is printed comes back.
        a.script = "tr '[:lower:]' '[:upper:]'"
        return a
    }

    /// Press ⌫ in the app the text was selected in. The user changes the keys
    /// in the editor; "delete" is the one combination that is useful as it is.
    private static func keystrokeTemplate() -> PopBarActionConfig {
        var a = PopBarActionConfig(title: L("template.keystroke"), iconSymbol: "keyboard", kind: .keystroke)
        a.keys = "delete"
        return a
    }

    enum Prompts {
        static let summarize = """
        Summarize the user's text as a few short bullet points that keep every key fact. \
        Respond in the same language as the text. Output ONLY the summary.
        """
        static let grammar = """
        Correct the spelling, grammar and punctuation of the user's text. Change nothing \
        else — keep its wording, tone, language and formatting. Output ONLY the corrected text.
        """
        static var analyze: String { analyze(languages: UserLanguages.preferred) }
        static func analyze(languages: [String]) -> String {
            let first = TranslateDecision.systemPreferredLanguages(from: languages).first ?? "en"
            let broad = DefaultActions.englishName(first, isBroad: true)
            let explain = first == "en" ? "Explain in English."
                : "Explain in \(DefaultActions.englishName(first)) if the text is not \(broad), otherwise in English."
            return """
        The user is learning the language of the selected text. Break the sentence down: \
        its structure, the role of each part, and any idioms or grammar points worth \
        knowing. \(explain) \
        Be concise.
        """
        }
        static let explainCode = """
        Explain what the user's code does, step by step, then point out any bugs or \
        risky spots. Be concise. Respond in the language the user most likely reads, \
        judging by any comments; default to English.
        """
        static let explainErrorTask = """
        The user's text is an error message from a program, a command or the system. Say \
        in one sentence what went wrong, then the most likely causes, each with what to do \
        about it, the likeliest first. Keep names, paths and commands as they are written. \
        Be concise. Respond in
        """
        static func explainError(languages: [String]) -> String {
            explainErrorTask + " " + DefaultActions.englishName(TranslateDecision.systemPreferredLanguages(from: languages).first ?? "en") + "."
        }
        static let formal = """
        Rewrite the user's text in a formal, professional tone. Keep its language and \
        meaning. Output ONLY the rewritten text.
        """
        static let casual = """
        Rewrite the user's text in a friendly, casual tone. Keep its language and meaning. \
        Output ONLY the rewritten text.
        """
        static let concise = """
        Rewrite the user's text to be as short as possible without losing meaning. Keep \
        its language. Output ONLY the rewritten text.
        """
    }
}

/// Fills an `openURL` action's address with the selection.
///
/// `{text}` is replaced by the selection encoded as ONE query value: everything
/// outside `urlQueryAllowed` is escaped, and so are `& = + # ? /`, which would
/// otherwise change the query's structure. A space becomes `%20`. This is fixed
/// on purpose — changing it later would change what every saved template does.
///
/// One template is not filled at all: `{text}` alone. There the selection is
/// the address — see `webAddress(in:)`.
enum URLTemplate {

    static let placeholder = "{text}"

    static let valueAllowed: CharacterSet = {
        var set = CharacterSet.urlQueryAllowed
        set.remove(charactersIn: "&=+#?/")
        return set
    }()

    /// nil when the result is not a URL at all (an empty or malformed template),
    /// or when its scheme is one the template did not write.
    ///
    /// `:` is not escaped, so a template that begins with the placeholder
    /// (`{text}?x=1`) takes its scheme from the selection: `tel:10086` would
    /// place a call. The scheme has to be the one the template wrote.
    static func fill(_ template: String, with text: String) -> URL? {
        let value = text.addingPercentEncoding(withAllowedCharacters: valueAllowed) ?? ""
        let trimmed = template.trimmingCharacters(in: .whitespacesAndNewlines)
        let filled = escapingLiteral(trimmed).replacingOccurrences(of: placeholder, with: value)
        guard let url = URL(string: filled), let scheme = url.scheme?.lowercased() else { return nil }
        guard scheme == writtenScheme(of: trimmed) else { return nil }
        return url
    }

    /// What the template's own text may contain as is after the host: the ASCII
    /// characters a URL path or query is made of. Not `[` `]` (only legal in a
    /// host) and not `%` (kept only where it begins an escape, see below) —
    /// either one left raw makes `URL(string:)` encode the whole string again.
    static let literalAllowed = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:/?#@!$&'()*+,;=")

    /// The template with everything else in its own text percent-encoded —
    /// Chinese, spaces — after the host. The placeholder is left in place.
    ///
    /// Without this, a template such as `app://ask?q=查询{text}评分` is handed to
    /// `URL(string:)` with raw Chinese next to the already-encoded selection.
    /// macOS 14 then encodes the whole string again, `%` included, and the
    /// selection arrives as literal `%E9%B8%AD…`; macOS 13 refuses the string.
    /// The host is not touched: a Chinese domain name is encoded another way
    /// (punycode), which `URL(string:)` does itself.
    static func escapingLiteral(_ template: String) -> String {
        var head = ""
        var rest = Substring(template)
        // A host exists only when `//` comes right after the scheme. A `://`
        // further in (`mailto:a@b.c?body=https://x.com/`) is ordinary text.
        if let scheme = writtenScheme(of: template) {
            let afterScheme = template.index(template.startIndex, offsetBy: scheme.count + 1)
            if template[afterScheme...].hasPrefix("//") {
                let hostStart = template.index(afterScheme, offsetBy: 2)
                let afterHost = template[hostStart...].firstIndex(where: { "/?#".contains($0) }) ?? template.endIndex
                head = String(template[..<afterHost])
                rest = template[afterHost...]
            }
        }
        return head + rest.components(separatedBy: placeholder).map(escapingPart).joined(separator: placeholder)
    }

    /// One stretch of template text between placeholders. A `%` followed by two
    /// hex digits is an escape the user typed and stays; any other `%` is a
    /// percent sign and becomes `%25`.
    private static func escapingPart(_ part: String) -> String {
        var out = ""
        var run = ""
        func flush() {
            out += run.addingPercentEncoding(withAllowedCharacters: literalAllowed) ?? run
            run = ""
        }
        let chars = Array(part)
        var i = 0
        while i < chars.count {
            if chars[i] == "%" {
                flush()
                if i + 2 < chars.count + 0, chars[i + 1].isHexDigit, chars[i + 2].isHexDigit,
                   chars[i + 1].isASCII, chars[i + 2].isASCII {
                    out += String(chars[i...i + 2])
                    i += 3
                } else {
                    out += "%25"
                    i += 1
                }
            } else {
                run.append(chars[i])
                i += 1
            }
        }
        flush()
        return out
    }

    /// The scheme the template itself spells out before its first placeholder
    /// (`dict` in `dict://{text}`), lowercased; nil when it has none there.
    static func writtenScheme(of template: String) -> String? {
        let head = template.components(separatedBy: placeholder)[0]
        guard let colon = head.firstIndex(of: ":") else { return nil }
        let scheme = head[..<colon]
        guard let first = scheme.unicodeScalars.first, first.isASCII, first.properties.isAlphabetic,
              scheme.unicodeScalars.allSatisfy({ $0.isASCII && ($0.properties.isAlphabetic || "0123456789+-.".unicodeScalars.contains($0)) })
        else { return nil }
        return scheme.lowercased()
    }

    /// Whether a page at this URL can be shown in the popup's own mini-browser.
    /// Anything else (`dict:`, `obsidian:`, `mailto:`) belongs to another app.
    static func isWeb(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "")
    }

    // MARK: - A template that is only `{text}`: the selection is the address

    /// Whether the template is the placeholder and nothing else. Such an action
    /// opens the selection itself (`webAddress(in:)`) instead of filling it in.
    static func isSelectionOnly(_ template: String) -> Bool {
        template.trimmingCharacters(in: .whitespacesAndNewlines) == placeholder
    }

    /// The web page the selection names, or nil when the selection is not one
    /// address and nothing else.
    ///
    /// Only `http` and `https` ever come out of this. The selection is text
    /// somebody else wrote: handing `file:`, `ssh:` or `tel:` from it to the
    /// system would launch an app, open a connection or place a call. (A scheme
    /// written in the template is the user's own choice and is not limited.)
    ///
    /// Three ways to qualify, each on the WHOLE selection:
    ///  1. it starts with `http://` or `https://` — opened as written;
    ///  2. the system's link detector reads it as a web address
    ///     (`example.com` → `http://example.com`);
    ///  3. it is `localhost` or an IPv4 address, with an optional port and path —
    ///     the detector knows neither.
    static func webAddress(in selection: String) -> URL? {
        // An address is never this long, and a whole minified file selected in
        // an editor has no whitespace to stop it below.
        guard selection.utf16.count <= maxAddressLength else { return nil }
        let text = unwrapped(selection)
        guard !text.isEmpty, text.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }

        let lowered = text.lowercased()
        if lowered.hasPrefix("http://") || lowered.hasPrefix("https://") {
            if let url = URL(string: text), isOpenable(url) { return url }
            // Before macOS 14 `URL(string:)` refuses characters that need
            // escaping (a Chinese path); the detector below escapes them.
        }

        let whole = NSRange(text.startIndex..., in: text)
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue),
           let match = detector.matches(in: text, options: [], range: whole).first,
           match.range == whole, let url = match.url, isOpenable(url) {
            return url
        }

        if isLocalHost(text), let url = URL(string: "http://" + text), isOpenable(url) { return url }
        return nil
    }

    static let maxAddressLength = 4096

    /// A web page with a host and no user name. `https://bank.com@evil.com`
    /// opens evil.com: an address written by somebody else does not get to
    /// dress its host up that way.
    static func isOpenable(_ url: URL) -> Bool {
        isWeb(url) && !(url.host ?? "").isEmpty && url.user == nil
    }

    /// The selection without what a sentence wraps an address in: surrounding
    /// whitespace, opening brackets and quotes before it, punctuation after it.
    /// A closing bracket is dropped only when it has no opening partner inside
    /// the text, so `…/wiki/Swift_(language)` keeps its own.
    static func unwrapped(_ selection: String) -> String {
        var text = Substring(selection.trimmingCharacters(in: .whitespacesAndNewlines))
        while let first = text.first, leadingWrappers.contains(first) { text.removeFirst() }
        // How many closing brackets of each kind have no opening partner.
        var unpaired: [Character: Int] = [:]
        for (closer, opener) in closingBrackets {
            unpaired[closer] = text.filter { $0 == closer }.count - text.filter { $0 == opener }.count
        }
        while let last = text.last {
            if trailingPunctuation.contains(last) {
                text.removeLast()
            } else if let extra = unpaired[last], extra > 0 {
                text.removeLast()
                unpaired[last] = extra - 1
            } else {
                break
            }
        }
        return String(text)
    }

    private static let leadingWrappers: Set<Character> = ["(", "[", "{", "<", "（", "【", "《", "「", "『", "“", "‘", "\"", "'"]
    private static let trailingPunctuation: Set<Character> = [".", ",", ";", ":", "!", "?", "。", "，", "；", "：", "！", "？", "、", "”", "’", "\"", "'"]
    private static let closingBrackets: [Character: Character] = [
        ")": "(", "]": "[", "}": "{", ">": "<", "）": "（", "】": "【", "》": "《", "」": "「", "』": "『",
    ]

    /// `localhost` or a dotted IPv4 address, optionally followed by `:port` and
    /// by a path, query or fragment.
    private static func isLocalHost(_ text: String) -> Bool {
        guard let match = localHostPattern?.firstMatch(in: text, options: [], range: NSRange(text.startIndex..., in: text))
        else { return false }
        // Each part of an IPv4 address is at most 255 and a port at most 65535.
        // `localhost` has no parts, and the port is optional.
        func number(_ group: Int, atMost limit: Int) -> Bool {
            guard let range = Range(match.range(at: group), in: text) else { return true }
            return (Int(text[range]) ?? .max) <= limit
        }
        return (1...4).allSatisfy { number($0, atMost: 255) } && number(5, atMost: 65535)
    }

    private static let localHostPattern = try? NSRegularExpression(
        pattern: #"^(?:localhost|([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3}))(?::([0-9]{1,5}))?(?:[/?#].*)?$"#,
        options: [.caseInsensitive])
}
