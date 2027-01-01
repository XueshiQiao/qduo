import Foundation
import Conditions

/// Has the user's own model write an action's `suggest` from what the action
/// does, and checks the answer before anybody sees it.
///
///     ask the model for a sentence, a rule and example texts
///     the rule must parse, and must answer its own examples correctly
///         it does     → which of the everyday texts it takes too does the
///                       sentence not fit? None: done. Some: tell the model, and
///                       ask again
///         it does not → tell the model what was wrong and ask again, twice at most
///         still wrong → one example the other way is the example's fault: keep
///                       the rule without it
///                       more than one → the sentence alone, without a rule
///
/// Sent: the action's name, kind and prompt. Never a selection, and never
/// what could hold a secret: a script's text, an address's query values.
struct SuggestWriter {

    /// System and user message in, the reply out.
    typealias Ask = (_ system: String, _ user: String) async throws -> String

    enum Outcome: Equatable {
        case written(ActionSuggest)
        /// The action suits any text (or none in particular).
        case general
    }

    enum Failure: Error, Equatable {
        /// No reply was what was asked for.
        case unusableReply
    }

    /// A pattern that counts ("several empty lines") took three in every trial;
    /// one reply takes about a second.
    static let rounds = 5

    let ask: Ask
    /// The language the sentence is written in, in that language ("简体中文").
    let sentenceLanguage: String

    /// `sentence`: the user's own words; kept as they are, the model only
    /// turns them into a rule.
    func write(for action: PopBarActionConfig, sentence: String? = nil) async throws -> Outcome {
        let own = sentence?.trimmingCharacters(in: .whitespacesAndNewlines)
        let question = Self.question(action, sentence: own)
        let system = Self.instructions(sentenceLanguage: sentenceLanguage)
        var draft: ActionSuggest?
        var nearly: ActionSuggest?
        var complaint = ""
        // Why the last rule was refused: it takes texts that only their meaning
        // tells apart, or it does not do what it says.
        var isMatterOfMeaning = false
        for _ in 0..<Self.rounds {
            try Task.checkCancellation()
            let reply = try await ask(system, complaint.isEmpty ? question : question + "\n\n" + complaint)
            switch Self.read(reply) {
            case .general where own == nil:
                return .general
            case .general:
                // The user described something, and the model says any text does.
                return .written(ActionSuggest(text: own ?? "", source: .user, madeFrom: action.suggestFingerprint))
            case .suggest(var suggest):
                if let own { suggest.text = own }
                suggest.source = (own == nil ? ActionSuggest.Source.ai : .user).rawValue
                suggest.madeFrom = action.suggestFingerprint
                let check = await Self.check(suggest)
                if check.problems.isEmpty {
                    // A rule can pass its own examples and take half of what people
                    // select: the examples come from the same mind.
                    guard !check.takenToo.isEmpty else { return .written(suggest) }
                    let wrong = try await misfits(suggest.text, among: check.takenToo)
                    if wrong.isEmpty { return .written(suggest) }
                    draft = suggest
                    // One among many is as likely the second opinion's mistake.
                    if wrong.count == 1, check.takenToo.count >= 4 { nearly = suggest }
                    complaint = Self.doubt(wrong, reply: reply)
                    isMatterOfMeaning = true
                    continue
                }
                draft = suggest
                if check.wrongExamples.count == 1, check.problems.count == 1 {
                    // Good but for one example, which the last round may not mend.
                    var kept = suggest
                    kept.fitting.removeAll(where: check.wrongExamples.contains)
                    kept.unfitting.removeAll(where: check.wrongExamples.contains)
                    nearly = kept
                }
                complaint = Self.complaint(check.problems, reply: reply)
                isMatterOfMeaning = false
            case .unreadable(let why):
                complaint = Self.complaint([why], reply: reply)
            }
        }
        if let nearly { return .written(nearly) }
        // A sentence alone is a question for Jev. That is right for what only
        // meaning tells, and wrong for a rule the model did not get right: "text
        // with empty lines in it" was left to Jev that way (user 2027-01-01).
        // Then nothing is written, and what the action had stays.
        guard isMatterOfMeaning, var left = draft, !left.text.isEmpty else { throw Failure.unusableReply }
        left.rule = nil
        left.fitting = []
        left.unfitting = []
        return .written(left)
    }

    // MARK: - What is asked

    static func question(_ action: PopBarActionConfig, sentence: String?) -> String {
        var lines = ["Action name: \(action.title)", "Kind: \(kindWords(action))"]
        switch action.kind {
        case .ai: lines.append("Its instructions to the language model:\n\"\"\"\n\(action.prompt.prefix(4000))\n\"\"\"")
        case .openURL: if let address = addressWithoutValues(action.url ?? "") { lines.append("Opens: \(address)") }
        case .systemTranslate: lines.append("Translates into: \(action.targetLanguage ?? "?")")
        case .transform: lines.append("Operation: \(action.op ?? "?")")
        case .shortcut: lines.append("Shortcut name: \(action.shortcut ?? "")")
        default: break
        }
        if let sentence, !sentence.isEmpty {
            lines.append("The user says when to recommend it: \"\(sentence)\"\nTurn exactly this into the rule. Do not widen or narrow it.")
        }
        return lines.joined(separator: "\n")
    }

    private static func kindWords(_ action: PopBarActionConfig) -> String {
        switch action.kind {
        case .ai: return "sends the selected text to a language model with its own instructions"
        case .openURL: return "opens an address with the selected text filled in"
        case .systemTranslate: return "translates the selected text"
        case .transform: return "changes the text locally"
        case .shortcut: return "runs a macOS Shortcut on the selected text"
        case .script: return "runs the user's own script on the selected text"
        case .keystroke: return "presses a key combination in the app the text was selected in"
        case .plugin: return "a plugin's action"
        default: return action.kind.rawValue
        }
    }

    /// An address without what its parameters are set to: a key may be there.
    static func addressWithoutValues(_ template: String) -> String? {
        let marked = template.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = marked.components(separatedBy: "?")
        let head = parts[0].components(separatedBy: "#")[0]
        // `https://user:secret@host/`
        guard !head.isEmpty, !head.contains("@") else { return nil }
        guard parts.count > 1 else { return head }
        let names = parts[1].components(separatedBy: "#")[0].components(separatedBy: "&").map { pair -> String in
            let name = pair.components(separatedBy: "=")[0]
            return pair.hasSuffix("=" + URLTemplate.placeholder) ? pair : name + "=…"
        }
        return head + "?" + names.joined(separator: "&")
    }

    static func instructions(sentenceLanguage: String) -> String {
        """
        A macOS utility shows a ring of actions when the user selects text in any app. You decide WHEN ONE ACTION IS \
        WORTH RECOMMENDING, judging only by the selected text. You describe that as a sentence and, when possible, as a \
        rule that runs on the user's Mac. The user gets recommendations only when a rule says yes, so recommending for \
        text the action was not made for is worse than missing one.

        Reply with ONE JSON object and nothing else:
        {"general": false, "text": "...", "rule": {...} or null, "yes": ["...", "...", "..."], "no": ["...", "...", "..."]}

        general: true when the action suits almost any text (search, copy, explain, ask a model); when it is the person's \
        choice rather than the text's (polish, change the tone); when it is a matter of degree or opinion (a text worth \
        discussing, a clear argument), on which two people would disagree; or when you cannot tell from the name and \
        instructions what text it is for. Then leave the other fields out.

        text: one short, formal statement in \(sentenceLanguage) of what the selected text is or contains when this action \
        is useful, without a full stop: "The selection is a web address", "The selection contains JSON"; in Chinese \
        "选中文字为网址", "选中文字包含 JSON". No explanation in brackets, no reason why. Name languages explicitly ("English or Japanese", never "a foreign language"). \
        Describe the text, not the action.

        rule: a condition on the selected text. An object with several tests means all of them. Tests:
          "lang": "en" or ["en","ja"]       main language; "zh" covers Simplified and Traditional, "zh-Hans" / "zh-Hant" one of them
          "script": ["han","kana","hiragana","katakana","hangul","latin","cyrillic"] or {"of":["han"],"only":true}
          "is": the WHOLE text is one of "url","email","phone","date","address","path","number","math","json","code"
          "has": the text CONTAINS one of the same kinds
          "regex": "pattern" or {"pattern":"...","flags":"im"}   ICU syntax; matches anywhere, so anchor with ^ and $ when the whole text is meant; "m" lets ^ match at every line
          "length": {"min":n,"max":n}      characters        "lines": {"min":n,"max":n}
          "editable": true                 the text is in a place the user can type into: use it when the action rewrites the user's own text
          "all": [conditions]   "any": [conditions]   "not": condition
        Short rules are best. Use length and lines to keep a word apart from a paragraph. Exclude what only looks right: \
        an English-word rule should not accept an address or code.
        Use null when the text is a definite kind of thing that only its meaning tells: a film title, an appointment, an \
        error message. A decision model is then asked whether the selected text is what "text" says, so "text" must say \
        plainly what the text IS. Do not approximate that with keywords, and do not write a rule that any ordinary short \
        text passes.

        Example, for an action that explains English words:
        {"general": false, "text": "The selection is one or two English words", "rule": {"lang": "en", "regex": "^[A-Za-z][a-z'-]+( [a-z'-]+)?$", \
        "length": {"max": 30}}, "yes": ["serendipity", "take off", "Meticulous"], "no": ["今天下午开会", "https://example.com", \
        "The meeting was moved to Friday."]}

        yes: 3 to 5 realistic selections the rule must accept. no: 3 to 5 realistic selections it must reject, close to the \
        boundary. They are run against your rule. Make them up; no real people, addresses or keys.
        """
    }

    private static func complaint(_ problems: [String], reply: String) -> String {
        """
        Your previous reply was:
        \(reply.prefix(3000))

        It was checked and is not usable yet:
        \(problems.prefix(8).map { "- " + $0 }.joined(separator: "\n"))
        Reply again with the whole corrected JSON object. If an example was wrong rather than the rule, correct the example.
        """
    }

    private static func doubt(_ wrong: [String], reply: String) -> String {
        // Not all of them: a rule that merely lists what it was shown is caught
        // by the ones it was not.
        let shown = wrong.prefix(max(1, (wrong.count + 1) / 2))
        return """
        Your previous reply was:
        \(reply.prefix(3000))

        Its rule passes your examples, but it also says yes to texts your sentence does not fit, among them:
        \(shown.map(listed).joined(separator: "\n"))
        Correct the rule so that it refuses all texts like these, and add them to "no". Do not list words to exclude. If only \
        understanding tells them apart (a film title from other short text, a sentence with a mistake from one without), set "rule" to null.
        """
    }

    private static func listed(_ text: String) -> String { "- " + text.replacingOccurrences(of: "\n", with: "⏎") }

    // MARK: - A second opinion

    /// The texts the sentence does not fit. Asked without the rule, in a
    /// question of its own: a model shown its own rule defends it.
    private func misfits(_ sentence: String, among texts: [String]) async throws -> [String] {
        let system = """
        You check whether selected texts fit a description. Judge by the meaning of each text, strictly: when in doubt it does not fit. \
        Reply with one JSON object and nothing else: {"no": [numbers of the texts that do not fit]}
        """
        let user = "Description of the selected text: \(sentence)\n\nTexts:\n"
            + texts.enumerated().map { "\($0 + 1). " + $1.replacingOccurrences(of: "\n", with: "⏎") }.joined(separator: "\n")
        let reply = try await ask(system, user)
        guard let from = reply.firstIndex(of: "{"), let to = reply.lastIndex(of: "}"), from < to,
              let value = try? JSONDecoder().decode(JSONValue.self, from: Data(reply[from...to].utf8)),
              let numbers = value.objectValue?["no"]?.arrayValue else { return [] }
        let wrong = Set(numbers.compactMap { item -> Int? in if case .number(let number) = item { return Int(number) }; return nil })
        return texts.enumerated().filter { wrong.contains($0.offset + 1) }.map(\.element)
    }

    // MARK: - What comes back

    enum Reply: Equatable {
        case general
        case suggest(ActionSuggest)
        case unreadable(String)
    }

    static func read(_ reply: String) -> Reply {
        // Models put the object in a code block, or a word before it.
        guard let from = reply.firstIndex(of: "{"), let to = reply.lastIndex(of: "}"), from < to,
              let value = try? JSONDecoder().decode(JSONValue.self, from: Data(reply[from...to].utf8)),
              let object = value.objectValue else { return .unreadable("the reply was not one JSON object") }
        if object["general"]?.boolValue == true { return .general }
        func strings(_ key: String) -> [String] {
            (object[key]?.arrayValue ?? []).compactMap(\.stringValue).filter { !$0.isEmpty }
        }
        let suggest = ActionSuggest(text: (object["text"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                                    rule: object["rule"].flatMap { $0.isNull ? nil : tidied($0) },
                                    fitting: Array(strings("yes").prefix(5)), unfitting: Array(strings("no").prefix(5)))
        if suggest.text.isEmpty { return .unreadable("\"text\" is missing") }
        return .suggest(suggest)
    }

    /// Small slips that leave no doubt what was meant: `flags` next to `regex`
    /// instead of inside it, and flags other than "i", which a pattern can carry
    /// itself (`(?m)`).
    static func tidied(_ rule: JSONValue) -> JSONValue {
        switch rule {
        case .array(let items):
            return .array(items.map(tidied))
        case .object(var object):
            for key in ["all", "any", "not"] { object[key] = object[key].map(tidied) }
            guard let regex = object["regex"] else { return .object(object) }
            guard let pattern = regex.stringValue ?? regex.objectValue?["pattern"]?.stringValue else { return .object(object) }
            let flags = (regex.objectValue?["flags"] ?? object["flags"])?.stringValue ?? ""
            object["flags"] = nil
            let inline = String(flags.filter { "ms".contains($0) })
            let whole = inline.isEmpty ? pattern : "(?\(inline))" + pattern
            object["regex"] = flags.contains("i") ? .object(["pattern": .string(whole), "flags": "i"]) : .string(whole)
            return .object(object)
        default:
            return rule
        }
    }

    // MARK: - The check

    /// Tests a model must not use here: an app is the user's habit, not the
    /// text; a link and a plugin function are not in the text at all.
    private static let notForModels: Set<String> = ["app", "link", "js"]

    /// Everyday text of different sorts. A rule that takes all of it says
    /// nothing about what the action is for.
    static let everyday = ["今天下午三点开会，别迟到", "好的，我看一下", "设置", "Could you send me the slides before Friday?", "Settings"]

    /// What else people select in a day, to show a model what its rule takes.
    static let ordinary = everyday + [
        "张晓明", "个人中心", "量子纠缠", "我们今年一共招了 35 个人，比去年多 8 个。", "第一件事：订机票\n第二件事：回客户",
        "serendipity", "Elizabeth Thompson", "The battery drains faster after the update.", "お疲れ様です", "会議は明日の三時です",
        "(12+3)*4", "https://example.com/a", "SELECT id FROM users", "2026-12-31", "¥2,399.00",
        "联系客服", "人工智能", "周报模板", "北京市朝阳区", "这个方案我觉得可以，先按这个做吧。", "machine learning", "Privacy Policy",
    ]

    struct Check: Equatable {
        /// For the model to put right; empty when nothing is wrong, or when there
        /// is no rule.
        var problems: [String] = []
        /// The examples the rule answers the other way.
        var wrongExamples: [String] = []
        /// Everyday texts the rule says yes to. Not wrong by itself: an action
        /// that translates from English should take English.
        var takenToo: [String] = []
    }

    static func check(_ suggest: ActionSuggest) async -> Check {
        guard let rule = suggest.rule else { return Check() }
        let used = tests(in: rule).intersection(notForModels)
        guard used.isEmpty else { return Check(problems: used.sorted().map { "the test \"\($0)\" may not be used" }) }
        let wrong = SuggestJudge.problems(rule)
        guard wrong.isEmpty, let condition = SuggestJudge.parsed(rule) else { return Check(problems: wrong) }
        if suggest.fitting.isEmpty || suggest.unfitting.isEmpty { return Check(problems: ["both \"yes\" and \"no\" need examples"]) }
        return await Task.detached {
            let clock = { ProcessInfo.processInfo.systemUptime }
            let evaluator = ConditionEvaluator(now: clock, regex: TimedRegexMatcher(now: clock, onFirstTimeout: { _ in }))
            func answer(_ text: String, editable: Bool = true) -> Tri {
                let facts = AppSelectionFacts(text: text, appBundleID: nil, linkHint: false, isEditable: editable)
                return evaluator.evaluate(condition, facts: facts, js: nil, deadline: clock() + 0.5)
            }
            // Text that cannot be rewritten: "anything I am writing" is narrow
            // enough by where it is.
            if everyday.allSatisfy({ answer($0, editable: false) == .yes }) {
                return Check(problems: ["""
                the rule also says yes to everyday text that has nothing to do with the action, such as "\(everyday[0])" and \
                "\(everyday[4])". Make it say what sets this text apart; if only meaning does, use null; if the action suits any text, \
                answer {"general": true}
                """])
            }
            let refused = suggest.fitting.filter { answer($0) != .yes }, taken = suggest.unfitting.filter { answer($0) != .no }
            return Check(problems: refused.map { "the rule says no to this \"yes\" example: \($0.prefix(200))" }
                            + taken.map { "the rule says yes to this \"no\" example: \($0.prefix(200))" },
                         wrongExamples: refused + taken,
                         takenToo: ordinary.filter { answer($0) == .yes })
        }.value
    }

    private static func tests(in rule: JSONValue) -> Set<String> {
        switch rule {
        case .array(let items): return items.reduce(into: []) { $0.formUnion(tests(in: $1)) }
        case .object(let object):
            return object.reduce(into: []) { names, entry in
                names.insert(entry.key)
                if ["all", "any", "not"].contains(entry.key) { names.formUnion(tests(in: entry.value)) }
            }
        default: return []
        }
    }
}
