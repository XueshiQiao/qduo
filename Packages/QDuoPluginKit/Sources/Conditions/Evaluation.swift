import Foundation
import PluginModel

/// The result of a condition: yes, no, or "cannot tell".
///
/// "Cannot tell" is never treated as no: `{"not": X}` with X timed out would
/// otherwise silently flip to yes. It travels up unchanged, and an action whose
/// condition ends as `unknown` IS shown — an extra action is harmless, an action
/// that vanishes looks broken (research doc, section 5.3).
public enum Tri: Equatable, Sendable {
    case yes
    case no
    case unknown(UnknownReason)

    /// Whether the action is shown.
    public var shows: Bool { self != .no }
}

public enum UnknownReason: String, Equatable, Sendable {
    /// The time budget ran out before this leaf was decided.
    case timedOut
    /// The leaf could not be decided (a fact the app could not compute).
    case unavailable
    /// A `js` function threw.
    case threw
    /// A `js` function returned something other than a boolean.
    case notBoolean
    /// A `js` function does not exist in conditions.js.
    case functionMissing
    /// The plugin's `js` leaves are switched off after repeated kills.
    case disabled
    /// The condition host is not running (starting, crashed).
    case hostUnavailable
}

/// What the app knows about the current selection. Implemented by the app's
/// "selection profile": lazy, each fact computed at most once per selection.
/// Calls come from a background thread, one at a time.
public protocol SelectionFacts: AnyObject {
    var text: String { get }
    var characterCount: Int { get }
    var lineCount: Int { get }
    var appBundleID: String? { get }
    var hasLink: Bool { get }
    /// Whether the selection can be rewritten where it is. Nil when unknown (a
    /// popup not opened from a selection, an app that does not say).
    var isEditable: Bool? { get }
    /// Whether the text is in `language` (rules: research doc, section 3). Nil when
    /// it cannot be told by `deadline`.
    func isLanguage(_ language: String, deadline: TimeInterval) -> Bool?
    /// The text's main language as a BCP-47 tag, for `sel.lang`; nil if unknown.
    func primaryLanguage(deadline: TimeInterval) -> String?
    func scripts(deadline: TimeInterval) -> Set<TextScript>?
    /// `whole`: the entire selection is one; otherwise: contains one.
    func matches(_ kind: TextKind, whole: Bool, deadline: TimeInterval) -> Bool?
}

/// Runs one plugin's `js` condition functions (in QDuoConditionHost). All the
/// functions a tree needs go in ONE request and share one fresh JSContext, so the
/// selection is sent once per evaluation (docs section 9). A function missing
/// from the result counts as `unknown(.hostUnavailable)`.
public protocol JSConditionRunner: AnyObject {
    func evaluate(functions: [String], selection: ConditionSelection, deadline: TimeInterval) -> [String: Tri]
}

/// The read-only `sel` object handed to a `js` condition function.
public struct ConditionSelection: Equatable, Sendable {
    /// At most `PluginLimits.maxConditionTextBytes` of the text.
    public var text: String
    /// Counted on the WHOLE text.
    public var length: Int
    public var lines: Int
    public var lang: String?
    public var scripts: [TextScript]
    public var appBundleID: String?
    public var hasLink: Bool

    public init(text: String, length: Int, lines: Int, lang: String?, scripts: [TextScript],
                appBundleID: String?, hasLink: Bool) {
        self.text = text; self.length = length; self.lines = lines; self.lang = lang
        self.scripts = scripts; self.appBundleID = appBundleID; self.hasLink = hasLink
    }

    /// Built from the facts; the text is cut to the limit without splitting a
    /// character.
    public static func from(_ facts: SelectionFacts, language: String?, scripts: Set<TextScript>) -> ConditionSelection {
        ConditionSelection(text: cut(facts.text, toUTF8Bytes: PluginLimits.maxConditionTextBytes),
                           length: facts.characterCount, lines: facts.lineCount, lang: language,
                           scripts: scripts.sorted { $0.rawValue < $1.rawValue },
                           appBundleID: facts.appBundleID, hasLink: facts.hasLink)
    }

    /// The longest prefix of whole characters that fits in `maxBytes` of UTF-8.
    static func cut(_ text: String, toUTF8Bytes maxBytes: Int) -> String {
        guard text.utf8.count > maxBytes else { return text }
        var used = 0
        var end = text.startIndex
        for character in text {
            used += character.utf8.count
            if used > maxBytes { break }
            end = text.index(after: end)
        }
        return String(text[..<end])
    }

    public var json: JSONValue {
        var o: [String: JSONValue] = [
            "text": .string(text), "length": .number(Double(length)), "lines": .number(Double(lines)),
            "scripts": .array(scripts.map(\.rawValue).sorted().map(JSONValue.string)), "hasLink": .bool(hasLink),
        ]
        if let lang { o["lang"] = .string(lang) }
        if let appBundleID { o["app"] = .string(appBundleID) }
        return .object(o)
    }
}

/// Evaluates a condition tree against one selection.
public struct ConditionEvaluator {
    /// Monotonic seconds.
    public var now: () -> TimeInterval
    public var regex: RegexMatching

    public init(now: @escaping () -> TimeInterval, regex: RegexMatching) {
        self.now = now
        self.regex = regex
    }

    /// Combination rules:
    ///  - `all`: `no` if any child is `no` (evaluation stops there); else
    ///    `unknown` if any child is; else `yes`. Empty: `yes`.
    ///  - `any`: `yes` if any child is `yes` (stops there); else `unknown` if any
    ///    child is; else `no`. Empty: `no`.
    ///  - `not`: swaps yes and no; `unknown` stays `unknown`.
    /// Within `all` / `any`, children without `js` leaves are evaluated first, so
    /// the selection often never leaves the app. The first `js` leaf actually
    /// reached triggers ONE runner request for every `js` name in the tree; later
    /// `js` leaves use its answers. A leaf reached after `deadline` is
    /// `unknown(.timedOut)` without running. A `js` leaf with no runner is
    /// `unknown(.hostUnavailable)`.
    public func evaluate(_ condition: Condition, facts: SelectionFacts,
                         js: JSConditionRunner?, deadline: TimeInterval) -> Tri {
        let run = EvaluationRun(evaluator: self, facts: facts, runner: js, deadline: deadline,
                                allJSNames: condition.jsFunctionNames.sorted())
        return run.evaluate(condition)
    }
}

/// Regex with a time limit. `NSRegularExpression` has no timeout parameter; the
/// implementation uses `.reportProgress` and stops in the block once the deadline
/// passes. Compiled patterns are cached.
public protocol RegexMatching: AnyObject {
    func firstMatch(pattern: String, caseInsensitive: Bool, in text: String, deadline: TimeInterval) -> RegexOutcome
}

public enum RegexOutcome: Equatable, Sendable {
    case matched, notMatched, timedOut, invalidPattern
}

public final class TimedRegexMatcher: RegexMatching {
    /// `onFirstTimeout` is called the first time each pattern times out, and only
    /// then (docs section 15: one log line per pattern, never the text).
    private let now: () -> TimeInterval
    private let onFirstTimeout: (String) -> Void
    private let lock = NSLock()
    /// Compiled patterns; nil records a pattern that does not compile.
    private var cache: [CacheKey: NSRegularExpression?] = [:]
    private var reportedTimeouts = Set<String>()

    private struct CacheKey: Hashable {
        var pattern: String
        var caseInsensitive: Bool
    }

    public init(now: @escaping () -> TimeInterval, onFirstTimeout: @escaping (String) -> Void) {
        self.now = now
        self.onFirstTimeout = onFirstTimeout
    }

    public func firstMatch(pattern: String, caseInsensitive: Bool, in text: String, deadline: TimeInterval) -> RegexOutcome {
        lock.lock()
        defer { lock.unlock() }
        guard let expression = compiled(pattern, caseInsensitive) else { return .invalidPattern }
        guard now() < deadline else { return .timedOut }
        var matched = false
        var stoppedByDeadline = false
        let whole = NSRange(text.startIndex..., in: text)
        expression.enumerateMatches(in: text, options: [.reportProgress], range: whole) { result, _, stop in
            if result != nil {
                matched = true
                stop.pointee = true
            } else if now() >= deadline {
                stoppedByDeadline = true
                stop.pointee = true
            }
        }
        if matched { return .matched }
        if stoppedByDeadline {
            if reportedTimeouts.insert(pattern).inserted { onFirstTimeout(pattern) }
            return .timedOut
        }
        return .notMatched
    }

    private func compiled(_ pattern: String, _ caseInsensitive: Bool) -> NSRegularExpression? {
        let key = CacheKey(pattern: pattern, caseInsensitive: caseInsensitive)
        if let cached = cache[key] { return cached }
        let expression = try? NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : [])
        cache[key] = .some(expression)
        return expression
    }
}

/// Tracks how often each plugin's `js` conditions had to be killed, and switches
/// a plugin's `js` leaves off after `PluginLimits.conditionKillLimit` kills within
/// `PluginLimits.conditionKillWindow` (docs section 9).
public struct JSConditionHealth: Sendable {
    private var kills: [PluginID: [TimeInterval]] = [:]
    private var disabled = Set<PluginID>()

    public init() {}

    /// A kill counts while it is less than `conditionKillWindow` old.
    public mutating func recordKill(plugin: PluginID, at time: TimeInterval) {
        var recent = (kills[plugin] ?? []).filter { time - $0 < PluginLimits.conditionKillWindow }
        recent.append(time)
        kills[plugin] = recent
        if recent.count >= PluginLimits.conditionKillLimit { disabled.insert(plugin) }
    }

    /// Once switched off, a plugin's `js` leaves stay off until `reset`.
    public func isDisabled(_ plugin: PluginID, at time: TimeInterval) -> Bool { disabled.contains(plugin) }

    /// Called when the plugin is updated or re-enabled by the user.
    public mutating func reset(_ plugin: PluginID) {
        kills[plugin] = nil
        disabled.remove(plugin)
    }
}

// MARK: - One evaluation

/// The state of one `evaluate` call: the `js` answers, fetched at most once.
final class EvaluationRun {
    let evaluator: ConditionEvaluator
    let facts: SelectionFacts
    let runner: JSConditionRunner?
    let deadline: TimeInterval
    let allJSNames: [String]
    private var jsAnswers: [String: Tri]?

    init(evaluator: ConditionEvaluator, facts: SelectionFacts, runner: JSConditionRunner?,
         deadline: TimeInterval, allJSNames: [String]) {
        self.evaluator = evaluator
        self.facts = facts
        self.runner = runner
        self.deadline = deadline
        self.allJSNames = allJSNames
    }

    func evaluate(_ condition: Condition) -> Tri {
        switch condition {
        case .all(let children):
            var unknown: Tri?
            for child in ordered(children) {
                let r = evaluate(child)
                if r == .no { return .no }
                if case .unknown = r, unknown == nil { unknown = r }
            }
            return unknown ?? .yes
        case .any(let children):
            var unknown: Tri?
            for child in ordered(children) {
                let r = evaluate(child)
                if r == .yes { return .yes }
                if case .unknown = r, unknown == nil { unknown = r }
            }
            return unknown ?? .no
        case .not(let child):
            switch evaluate(child) {
            case .yes: return .no
            case .no: return .yes
            case let unknown: return unknown
            }
        case .lang(let languages):
            return timed { firstYes(languages) { facts.isLanguage($0, deadline: deadline) } }
        case .script(let wanted, let only):
            return timed {
                guard let present = facts.scripts(deadline: deadline) else { return .unknown(.unavailable) }
                return EvaluationRun.scripts(present, match: wanted, only: only) ? .yes : .no
            }
        case .isKind(let kinds):
            return timed { firstYes(kinds) { facts.matches($0, whole: true, deadline: deadline) } }
        case .hasKind(let kinds):
            return timed { firstYes(kinds) { facts.matches($0, whole: false, deadline: deadline) } }
        case .regex(let pattern, let caseInsensitive):
            return timed {
                switch evaluator.regex.firstMatch(pattern: pattern, caseInsensitive: caseInsensitive,
                                                  in: facts.text, deadline: deadline) {
                case .matched: return .yes
                case .notMatched: return .no
                case .timedOut: return .unknown(.timedOut)
                case .invalidPattern: return .unknown(.unavailable)
                }
            }
        case .length(let min, let max):
            return timed { EvaluationRun.within(facts.characterCount, min, max) ? .yes : .no }
        case .lines(let min, let max):
            return timed { EvaluationRun.within(facts.lineCount, min, max) ? .yes : .no }
        case .app(let ids):
            return timed {
                guard let current = facts.appBundleID?.lowercased() else { return .no }
                return ids.contains { $0.lowercased() == current } ? .yes : .no
            }
        case .link(let wanted):
            return timed { facts.hasLink == wanted ? .yes : .no }
        case .editable(let wanted):
            return timed { facts.isEditable.map { $0 == wanted ? .yes : .no } ?? .unknown(.unavailable) }
        case .js(let name):
            return timed { jsAnswer(name) }
        }
    }

    /// A leaf reached after the deadline is not run at all.
    private func timed(_ body: () -> Tri) -> Tri {
        evaluator.now() < deadline ? body() : .unknown(.timedOut)
    }

    /// Children without `js` leaves first, each group in written order.
    private func ordered(_ children: [Condition]) -> [Condition] {
        children.filter { $0.jsFunctionNames.isEmpty } + children.filter { !$0.jsFunctionNames.isEmpty }
    }

    /// Asks one item at a time and stops at the first yes, so
    /// `lang: ["ja", "en"]` never computes more than it needs.
    private func firstYes<T>(_ items: [T], _ ask: (T) -> Bool?) -> Tri {
        var unknown = false
        for item in items {
            switch ask(item) {
            case true?: return .yes
            case nil: unknown = true
            case false?: continue
            }
        }
        return unknown ? .unknown(.unavailable) : .no
    }

    static func within(_ n: Int, _ min: Int?, _ max: Int?) -> Bool {
        if let min, n < min { return false }
        if let max, n > max { return false }
        return true
    }

    /// `kana` stands for hiragana and katakana together.
    static func scripts(_ present: Set<TextScript>, match wanted: [TextScript], only: Bool) -> Bool {
        var accepted = Set(wanted)
        if accepted.contains(.kana) { accepted.formUnion([.hiragana, .katakana]) }
        if only {
            return !present.isEmpty && present.isSubset(of: accepted)
        }
        var seen = present
        if !present.isDisjoint(with: [.hiragana, .katakana]) { seen.insert(.kana) }
        return !seen.isDisjoint(with: accepted)
    }

    private func jsAnswer(_ name: String) -> Tri {
        if jsAnswers == nil {
            guard let runner else { return .unknown(.hostUnavailable) }
            let selection = ConditionSelection.from(facts, language: facts.primaryLanguage(deadline: deadline),
                                                    scripts: facts.scripts(deadline: deadline) ?? [])
            jsAnswers = runner.evaluate(functions: allJSNames, selection: selection, deadline: deadline)
        }
        return jsAnswers![name] ?? .unknown(.hostUnavailable)
    }
}
