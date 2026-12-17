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
    public var shows: Bool { unimplemented() }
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
        unimplemented()
    }

    public var json: JSONValue { unimplemented() }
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
        unimplemented()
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
    public init(now: @escaping () -> TimeInterval, onFirstTimeout: @escaping (String) -> Void) { unimplemented() }
    public func firstMatch(pattern: String, caseInsensitive: Bool, in text: String, deadline: TimeInterval) -> RegexOutcome {
        unimplemented()
    }
}

/// Tracks how often each plugin's `js` conditions had to be killed, and switches
/// a plugin's `js` leaves off after `PluginLimits.conditionKillLimit` kills within
/// `PluginLimits.conditionKillWindow` (docs section 9).
public struct JSConditionHealth: Sendable {
    public init() {}
    public mutating func recordKill(plugin: PluginID, at time: TimeInterval) { unimplemented() }
    public func isDisabled(_ plugin: PluginID, at time: TimeInterval) -> Bool { unimplemented() }
    /// Called when the plugin is updated or re-enabled by the user.
    public mutating func reset(_ plugin: PluginID) { unimplemented() }
}
