import Foundation
import NaturalLanguage
import PluginModel
import PluginProtocol
import PluginJSRuntime
import Conditions

/// `plugin run <folder> <action> --when`: evaluates the action's `when` for the
/// given text and prints every leaf's answer, then the whole tree's.
///
/// The built-in facts (language, scripts, kinds) are worked out here with the
/// system's language and data detectors, close to what QDuo's selection profile
/// does; `js` leaves run in the same kind of fresh, capability-free context as in
/// QDuoConditionHost, so their answers match the app's exactly.
enum WhenReport {
    /// How long each leaf may take (a regex that backtracks is stopped).
    static var leafBudget: TimeInterval = 1

    static func run(action id: String, manifest: PluginManifest, folder: String, options: RunOptions,
                    environment env: RunEnvironment, record: (TranscriptEvent) -> Void) -> ExitCode {
        guard let action = manifest.actions.first(where: { $0.id == id }) else {
            record(.note("the manifest has no action \"\(id)\""))
            return .usage
        }
        guard let when = action.when, let condition = ConditionParser(allowJS: true).parse(when, path: "when").0 else {
            record(.note("\(id) has no when: it is always shown"))
            return .success
        }
        let facts = CLISelectionFacts(options: options)
        var runner: LocalConditionRunner?
        if let path = manifest.conditionsFile,
           let bytes = try? env.fileSystemRead((folder as NSString).appendingPathComponent(path)) {
            runner = LocalConditionRunner(plugin: manifest.id, source: String(decoding: bytes, as: UTF8.self), limiter: env.limiter)
        }
        let clock = { ProcessInfo.processInfo.systemUptime }
        var slow: [String] = []
        let evaluator = ConditionEvaluator(now: clock, regex: TimedRegexMatcher(now: clock, onFirstTimeout: { slow.append($0) }))
        for leaf in leaves(condition) {
            let answer = evaluator.evaluate(leaf, facts: facts, js: runner, deadline: clock() + leafBudget)
            record(.note("\(leaf) → \(answer)"))
        }
        let whole = evaluator.evaluate(condition, facts: facts, js: runner, deadline: clock() + leafBudget)
        for pattern in slow { record(.note("the pattern \(pattern) ran out of time; QDuo would treat it as unknown")) }
        record(.note("when → \(whole): the action is \(whole.shows ? "shown" : "hidden")"))
        return .success
    }

    static func leaves(_ condition: Condition) -> [Condition] {
        switch condition {
        case .all(let children), .any(let children): return children.flatMap(leaves)
        case .not(let child): return leaves(child)
        default: return [condition]
        }
    }
}

/// conditions.js run in this process through the condition runtime.
final class LocalConditionRunner: JSConditionRunner, HostTransport {
    private var runtime: ConditionHostRuntime!
    private let plugin: PluginID
    private var last: RPCMessage?

    init(plugin: PluginID, source: String, limiter: ExecutionLimiter) {
        self.plugin = plugin
        runtime = ConditionHostRuntime(transport: self, limiter: limiter)
        runtime.receive(.request(id: .number(1), method: Method.conditionsLoad, params: ConditionMessages.loadParams(plugin: plugin, source: source)))
    }

    func send(_ message: RPCMessage) { last = message }

    func evaluate(functions: [String], selection: ConditionSelection, deadline: TimeInterval) -> [String: Tri] {
        runtime.receive(.request(id: .number(2), method: Method.conditionsEvaluate, params: ConditionMessages.evaluateParams(
            plugin: plugin, functions: functions, selection: selection.json, timeLimit: PluginLimits.jsConditionTimeLimit)))
        var out: [String: Tri] = [:]
        var verdicts: [String: ConditionMessages.Verdict] = [:]
        if case .response(_, let result)? = last, let parsed = ConditionMessages.parseEvaluateResult(result) { verdicts = parsed }
        for name in functions {
            switch verdicts[name] {
            case .yes?: out[name] = .yes
            case .no?: out[name] = .no
            case .unknown(let reason)?: out[name] = .unknown(UnknownReason(reason))
            case nil: out[name] = .unknown(.functionMissing)
            }
        }
        return out
    }
}

/// The selection facts for `--when`, from `--text` and `--context`.
final class CLISelectionFacts: SelectionFacts {
    let text: String
    let characterCount: Int
    let lineCount: Int
    let appBundleID: String?
    let hasLink: Bool
    /// The command line has no document to look at.
    let isEditable: Bool? = nil
    private let dominant: String?

    init(options: RunOptions) {
        text = options.text
        characterCount = text.count
        lineCount = text.isEmpty ? 0 : text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count
        let context = options.context?.objectValue
        appBundleID = context?["app"]?.objectValue?["bundleID"]?.stringValue
        hasLink = context?["links"] != nil || CLISelectionFacts.detect(.link, in: options.text, whole: false)
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        dominant = recognizer.dominantLanguage?.rawValue
    }

    func isLanguage(_ language: String, deadline: TimeInterval) -> Bool? {
        guard let dominant else { return nil }
        return dominant == language || dominant.hasPrefix(language + "-")
    }

    func primaryLanguage(deadline: TimeInterval) -> String? { dominant }

    func scripts(deadline: TimeInterval) -> Set<TextScript>? {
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

    func matches(_ kind: TextKind, whole: Bool, deadline: TimeInterval) -> Bool? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .url: return CLISelectionFacts.detect(.link, in: trimmed, whole: whole, scheme: { !$0.hasPrefix("mailto:") })
        case .email: return CLISelectionFacts.detect(.link, in: trimmed, whole: whole, scheme: { $0.hasPrefix("mailto:") })
        case .phone: return CLISelectionFacts.detect(.phoneNumber, in: trimmed, whole: whole)
        case .date: return CLISelectionFacts.detect(.date, in: trimmed, whole: whole)
        case .address: return CLISelectionFacts.detect(.address, in: trimmed, whole: whole)
        case .path:
            let looksLikePath = { (s: Substring) in s.hasPrefix("/") || s.hasPrefix("~/") }
            return whole ? looksLikePath(Substring(trimmed)) : trimmed.split(whereSeparator: \.isWhitespace).contains(where: looksLikePath)
        case .number:
            return whole ? Double(trimmed.replacingOccurrences(of: ",", with: "")) != nil : trimmed.contains(where: \.isNumber)
        case .math, .json, .code:
            return whole ? TextShape.isWhole(kind, trimmed) : TextShape.contains(kind, trimmed)
        }
    }

    /// NSDataDetector: anywhere in the text, or covering all of it.
    static func detect(_ type: NSTextCheckingResult.CheckingType, in text: String, whole: Bool,
                       scheme: (String) -> Bool = { _ in true }) -> Bool {
        let detector = try! NSDataDetector(types: type.rawValue)
        let range = NSRange(text.startIndex..., in: text)
        return detector.matches(in: text, range: range).contains { match in
            (!whole || match.range == range) && scheme(match.url?.absoluteString ?? "")
        }
    }
}

extension UnknownReason {
    init(_ reason: ConditionMessages.Verdict.Reason) {
        switch reason {
        case .timedOut: self = .timedOut
        case .threw: self = .threw
        case .notBoolean: self = .notBoolean
        case .functionMissing: self = .functionMissing
        }
    }
}
