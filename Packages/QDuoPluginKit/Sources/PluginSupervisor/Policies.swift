import Foundation
import PluginModel
import PluginProtocol

/// Small, pure decision-makers the supervisor is built from. Each is tested on its
/// own; the supervisor only wires them together.

// MARK: - Calls

/// One call's bookkeeping (docs/plugin-system.html, section 9, "超时").
public struct CallState: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case action(id: String)
        case translate(translator: String)
    }
    public enum Phase: Equatable, Sendable {
        case running
        /// Waiting for the user (ui.choose / ui.input) or for QDuo to answer an AI
        /// request: the plugin's own working-time clock is paused.
        case paused(waitingOn: Int)
        /// Cancelled at `at`; the plugin has `PluginLimits.cancelGrace` to answer.
        case cancelling(at: TimeInterval)
    }

    public let id: CallID
    public let kind: Kind
    public let longRunning: Bool
    public let startedAt: TimeInterval
    /// The plugin's own working time allowed.
    public let workBudget: TimeInterval
    public private(set) var phase: Phase
    /// Working time used so far, not counting paused stretches.
    public private(set) var workUsed: TimeInterval
    public private(set) var lastResumedAt: TimeInterval

    /// Per-call quotas used so far.
    public private(set) var aiRequests = 0
    public private(set) var openedURLs = 0
    public private(set) var notifications = 0
    /// Whether ui.append / ui.set was used (an undefined return then means `keep`).
    public private(set) var wroteToPanel = false
    /// Paths the call's context offered (for quickLook / revealInFinder).
    public let contextPaths: Set<String>

    public init(id: CallID, kind: Kind, longRunning: Bool, startedAt: TimeInterval,
                workBudget: TimeInterval, contextPaths: Set<String>) {
        self.id = id; self.kind = kind; self.longRunning = longRunning; self.startedAt = startedAt
        self.workBudget = workBudget; self.contextPaths = contextPaths
        self.phase = .running; self.workUsed = 0; self.lastResumedAt = startedAt
    }

    /// Start waiting on something outside the plugin. Nested waits (two AI
    /// streams) are counted; the clock resumes when the last one ends.
    public mutating func beginWait(at time: TimeInterval) { unimplemented() }
    public mutating func endWait(at time: TimeInterval) { unimplemented() }
    public mutating func cancel(at time: TimeInterval) { unimplemented() }

    /// Why the call must end now, if it must: working time used up, the
    /// wall-clock cap passed (non-long-running calls only), or the cancel grace
    /// passed. Nil while it may go on.
    public func expiry(at time: TimeInterval) -> CallExpiry? { unimplemented() }

    /// The earliest time `expiry` can change from nil, for scheduling the next
    /// check. Nil while paused with no wall-clock cap.
    public func nextCheck(after time: TimeInterval) -> TimeInterval? { unimplemented() }

    public enum Quota: Sendable { case ai, openURL, notification }
    /// Uses one unit; false (and nothing used) when the call's limit is reached.
    public mutating func consume(_ quota: Quota) -> Bool { unimplemented() }
    public mutating func noteWroteToPanel() { wroteToPanel = true }
}

public enum CallExpiry: Equatable, Sendable {
    case workTimeUsedUp
    case wallClockLimit
    case cancelGraceOver
}

// MARK: - Permission checks

/// Decides whether a plugin's message may proceed (docs section 8, "插件发给主进程的").
public struct PermissionGate: Sendable {
    public var grants: Permissions
    public var ownURLSchemes: [String]
    /// Preference ids of `secret` type declared in the manifest.
    public var secretIDs: Set<String>

    public init(grants: Permissions, ownURLSchemes: [String], secretIDs: Set<String>) {
        self.grants = grants; self.ownURLSchemes = ownURLSchemes; self.secretIDs = secretIDs
    }

    public enum Decision: Equatable, Sendable {
        case allow
        case deny(RPCError)
    }

    /// `call` is the state of the call the message names, or nil when no such
    /// call is active. A call that is `.cancelling` counts as ended: during its
    /// grace period it may only answer, never spend (AI), write the clipboard or
    /// open anything. Storage needs no call but needs SOME call active
    /// (`anyCallActive`); log is always allowed. Quotas are consumed here, so
    /// call this exactly once per message.
    public func check(_ request: PluginRequest, call: inout CallState?, anyCallActive: Bool) -> Decision {
        unimplemented()
    }
}

// MARK: - Storage

/// Per-plugin key-value storage limits (docs section 5).
public struct StorageLedger: Sendable {
    /// Current stored bytes per key (serialized JSON size).
    public private(set) var sizes: [String: Int]
    public init(sizes: [String: Int] = [:]) { self.sizes = sizes }

    public var totalBytes: Int { unimplemented() }

    /// Whether `set(key, value)` fits; if so, records it.
    public mutating func set(_ key: String, valueBytes: Int) -> Bool { unimplemented() }
    public mutating func delete(_ key: String) { unimplemented() }
}

// MARK: - Crashes

/// Disables a plugin after `PluginLimits.crashLimit` unexpected exits within
/// `PluginLimits.crashWindow` (docs section 11).
public struct CrashLedger: Sendable {
    public init() {}
    /// Records an unexpected exit; returns true when the plugin must now be disabled.
    public mutating func recordCrash(_ plugin: PluginID, at time: TimeInterval) -> Bool { unimplemented() }
    public mutating func reset(_ plugin: PluginID) { unimplemented() }
}

// MARK: - Long-running tasks

/// App-wide cap on long-running calls (docs section 9, "长任务").
public struct LongTaskSlots: Sendable {
    public init() {}
    public private(set) var running: [CallID] = []
    /// False when `PluginLimits.maxLongRunningTasks` are already running.
    public mutating func acquire(_ call: CallID) -> Bool { unimplemented() }
    public mutating func release(_ call: CallID) { unimplemented() }
}

// MARK: - Panel updates

/// Turns a plugin's ui.append / ui.set stream into panel refreshes the main thread
/// can afford (docs sections 9 and 11).
///
/// Only the newest content is kept. A new snapshot goes out only after the panel
/// reported (`didRender`) that it drew the previous one — or after
/// `renderAcknowledgementTimeout` without a report — and no sooner than
/// `max(minPanelRefreshInterval, 2 × the last render's duration)` after it. While
/// streaming, content is cut at `maxPanelBytesWhileStreaming`; the final content at
/// `maxPanelBytesFinal`. A cut never splits a character; the snapshot only says
/// `truncated` — the words the user sees are the app's.
public struct PanelCoalescer: Sendable {
    public static let renderAcknowledgementTimeout: TimeInterval = 2
    public init() {}

    public mutating func append(_ text: String) { unimplemented() }
    public mutating func set(_ markdown: String) { unimplemented() }

    /// The content to render now, or nil if nothing changed or it is too soon.
    public mutating func takeIfDue(at time: TimeInterval) -> PanelSnapshot? { unimplemented() }
    /// When the pending content becomes due; nil when nothing is pending.
    public func dueTime() -> TimeInterval? { unimplemented() }
    /// The main thread reports how long the last render took.
    public mutating func didRender(duration: TimeInterval, at time: TimeInterval) { unimplemented() }
    /// The call ended: the content cut to the FINAL limit — also when nothing new
    /// arrived but the last snapshot was cut at the smaller streaming limit. Nil
    /// when the panel already shows exactly this.
    public mutating func finish() -> PanelSnapshot? { unimplemented() }
}

public struct PanelSnapshot: Equatable, Sendable {
    public var markdown: String
    public var truncated: Bool
    public init(markdown: String, truncated: Bool) { self.markdown = markdown; self.truncated = truncated }
}

// MARK: - Memory

/// Decides when a JS host is using too much memory (docs section 11).
public struct MemoryWatch: Sendable {
    public var limit: UInt64
    public init(limit: UInt64) { self.limit = limit }
    public enum Verdict: Equatable, Sendable { case fine, overLimit(UInt64), processGone }
    public func verdict(footprint: UInt64?) -> Verdict { unimplemented() }
}

// MARK: - Stopping a process

/// shutdown request → wait → SIGTERM to the group → wait → SIGKILL (docs section 8).
public struct StopSequence: Equatable, Sendable {
    public enum Step: Equatable, Sendable {
        case sendShutdownRequest
        case sendTerminate
        case sendKill
        case done
    }
    public init(gracefully: Bool) { unimplemented() }
    /// The first step, and when to take the next one.
    public mutating func start(at time: TimeInterval) -> (Step, nextAt: TimeInterval?) { unimplemented() }
    /// Time passed without the process exiting.
    public mutating func advance(at time: TimeInterval) -> (Step, nextAt: TimeInterval?) { unimplemented() }
}
