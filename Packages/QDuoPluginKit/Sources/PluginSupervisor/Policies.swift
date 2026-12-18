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
    public mutating func beginWait(at time: TimeInterval) {
        switch phase {
        case .running:
            workUsed += time - lastResumedAt
            phase = .paused(waitingOn: 1)
        case .paused(let n):
            phase = .paused(waitingOn: n + 1)
        case .cancelling:
            break
        }
    }

    public mutating func endWait(at time: TimeInterval) {
        guard case .paused(let n) = phase else { return }
        if n > 1 {
            phase = .paused(waitingOn: n - 1)
        } else {
            phase = .running
            lastResumedAt = time
        }
    }

    /// The first cancel counts; working time stops at it.
    public mutating func cancel(at time: TimeInterval) {
        switch phase {
        case .running: workUsed += time - lastResumedAt
        case .paused: break
        case .cancelling: return
        }
        phase = .cancelling(at: time)
    }

    /// When the working time runs out: one value used by both `expiry` and
    /// `nextCheck`, so a check at the scheduled moment always agrees (computing
    /// it two ways could differ by a rounding error and reschedule forever).
    /// While paused it is "now" if the budget was already spent, else nil.
    private func workDeadline(at time: TimeInterval) -> TimeInterval? {
        switch phase {
        case .running: return lastResumedAt + (workBudget - workUsed)
        case .paused, .cancelling: return workUsed >= workBudget ? time : nil
        }
    }

    /// Why the call must end now, if it must: working time used up, the
    /// wall-clock cap passed (non-long-running calls only), or the cancel grace
    /// passed. Nil while it may go on.
    public func expiry(at time: TimeInterval) -> CallExpiry? {
        if case .cancelling(let at) = phase {
            return time >= at + PluginLimits.cancelGrace ? .cancelGraceOver : nil
        }
        if !longRunning && time >= startedAt + PluginLimits.callWallClockLimit { return .wallClockLimit }
        if let deadline = workDeadline(at: time), time >= deadline { return .workTimeUsedUp }
        return nil
    }

    /// The earliest time `expiry` can change from nil, for scheduling the next
    /// check. Nil while paused with no wall-clock cap.
    public func nextCheck(after time: TimeInterval) -> TimeInterval? {
        if case .cancelling(let at) = phase { return at + PluginLimits.cancelGrace }
        var candidates: [TimeInterval] = []
        if let deadline = workDeadline(at: time) { candidates.append(deadline) }
        if !longRunning { candidates.append(startedAt + PluginLimits.callWallClockLimit) }
        return candidates.min()
    }

    public enum Quota: Sendable { case ai, openURL, notification }
    /// Uses one unit; false (and nothing used) when the call's limit is reached.
    public mutating func consume(_ quota: Quota) -> Bool {
        switch quota {
        case .ai:
            guard aiRequests < PluginLimits.maxAIRequestsPerCall else { return false }
            aiRequests += 1
        case .openURL:
            guard openedURLs < PluginLimits.maxOpenURLPerCall else { return false }
            openedURLs += 1
        case .notification:
            guard notifications < PluginLimits.maxNotificationsPerCall else { return false }
            notifications += 1
        }
        return true
    }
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
        switch request {
        case .log:
            return .allow
        case .storageGet, .storageSet, .storageDelete, .storageKeys:
            return anyCallActive ? .allow : .deny(RPCError(.notNow, "storage is only available while a call is running"))
        default:
            break
        }
        guard var state = call, !PermissionGate.isCancelling(state) else {
            return .deny(RPCError(.callEnded, "the call has ended"))
        }
        defer { call = state }
        switch request {
        case .uiNotify:
            return state.consume(.notification) ? .allow : limit("notifications")
        case .effectCopy:
            return grants.clipboard == .write ? .allow : denied("writing the clipboard was not granted (permissions.clipboard)")
        case .effectOpenURL(_, let text, let inPreview):
            guard let url = URL(string: text) else { return .deny(.invalidParams("url is not a URL")) }
            switch URLOpenPolicy(grantedSchemes: grants.openURLSchemes, ownSchemes: ownURLSchemes).decision(for: url) {
            case .allowed: break
            case .denied(.malformed): return .deny(.invalidParams("url has no scheme"))
            case .denied(let reason): return denied("opening this link is not allowed (\(reason.rawValue))")
            }
            let scheme = url.scheme!.lowercased()
            if inPreview && scheme != "https" && scheme != "http" { return .deny(.invalidParams("only web pages open in preview")) }
            return state.consume(.openURL) ? .allow : limit("opened links")
        case .effectQuickLook(_, let path), .effectRevealInFinder(_, let path):
            return state.contextPaths.contains(path) ? .allow : denied("only paths from this call's context may be shown")
        case .aiComplete, .aiStream:
            guard grants.ai else { return denied("AI was not granted (permissions.ai)") }
            return state.consume(.ai) ? .allow : limit("AI requests")
        case .secretsGet(_, let id):
            return secretIDs.contains(id) ? .allow : denied("\(id) is not a secret preference of this plugin")
        default:
            return .allow
        }
    }

    private static func isCancelling(_ state: CallState) -> Bool {
        if case .cancelling = state.phase { return true }
        return false
    }

    private func denied(_ message: String) -> Decision { .deny(RPCError(.permissionDenied, message)) }
    private func limit(_ what: String) -> Decision { .deny(RPCError(.limitExceeded, "too many \(what) in one call")) }
}

// MARK: - Storage

/// Per-plugin key-value storage limits (docs section 5).
public struct StorageLedger: Sendable {
    /// Current stored bytes per key (serialized JSON size).
    public private(set) var sizes: [String: Int]
    public init(sizes: [String: Int] = [:]) { self.sizes = sizes }

    public var totalBytes: Int { sizes.values.reduce(0, +) }

    /// Whether `set(key, value)` fits; if so, records it.
    public mutating func set(_ key: String, valueBytes: Int) -> Bool {
        guard valueBytes <= PluginLimits.maxStorageValueBytes,
              totalBytes - (sizes[key] ?? 0) + valueBytes <= PluginLimits.maxStorageBytes else { return false }
        sizes[key] = valueBytes
        return true
    }

    public mutating func delete(_ key: String) { sizes[key] = nil }
}

// MARK: - Crashes

/// Disables a plugin after `PluginLimits.crashLimit` unexpected exits within
/// `PluginLimits.crashWindow` (docs section 11).
public struct CrashLedger: Sendable {
    private var crashes: [PluginID: [TimeInterval]] = [:]

    public init() {}

    /// Records an unexpected exit; returns true when the plugin must now be disabled.
    /// A crash counts while it is less than `crashWindow` old.
    public mutating func recordCrash(_ plugin: PluginID, at time: TimeInterval) -> Bool {
        var recent = (crashes[plugin] ?? []).filter { time - $0 < PluginLimits.crashWindow }
        recent.append(time)
        crashes[plugin] = recent
        return recent.count >= PluginLimits.crashLimit
    }

    public mutating func reset(_ plugin: PluginID) { crashes[plugin] = nil }
}

// MARK: - Long-running tasks

/// App-wide cap on long-running calls (docs section 9, "长任务").
public struct LongTaskSlots: Sendable {
    public init() {}
    public private(set) var running: [CallID] = []
    /// False when `PluginLimits.maxLongRunningTasks` are already running.
    public mutating func acquire(_ call: CallID) -> Bool {
        if running.contains(call) { return true }
        guard running.count < PluginLimits.maxLongRunningTasks else { return false }
        running.append(call)
        return true
    }

    public mutating func release(_ call: CallID) { running.removeAll { $0 == call } }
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

    private var content = ""
    private var dirty = false
    /// The last snapshot handed out.
    public private(set) var shown: PanelSnapshot?
    private var sentAt: TimeInterval = 0
    /// Set when the panel reports drawing the last snapshot.
    private var renderedAt: TimeInterval?
    private var renderDuration: TimeInterval = 0

    public mutating func append(_ text: String) {
        content += text
        dirty = true
    }

    public mutating func set(_ markdown: String) {
        content = markdown
        dirty = true
    }

    /// The content to render now, or nil if nothing changed or it is too soon.
    public mutating func takeIfDue(at time: TimeInterval) -> PanelSnapshot? {
        guard let due = dueTime(), time >= due else { return nil }
        dirty = false
        let snapshot = PanelCoalescer.cut(content, toUTF8Bytes: PluginLimits.maxPanelBytesWhileStreaming)
        guard snapshot != shown else { return nil }
        shown = snapshot
        sentAt = time
        renderedAt = nil
        return snapshot
    }

    /// When the pending content becomes due; nil when nothing is pending. The
    /// first content is due at once. After that: once the panel drew the last
    /// snapshot, no sooner than the minimum interval, and no sooner than the
    /// last render took (so drawing takes at most half the main thread);
    /// without a report, after the acknowledgement timeout.
    public func dueTime() -> TimeInterval? {
        guard dirty else { return nil }
        guard shown != nil else { return -.infinity }
        guard let renderedAt else { return sentAt + PanelCoalescer.renderAcknowledgementTimeout }
        return renderedAt + max(PluginLimits.minPanelRefreshInterval, renderDuration)
    }

    /// The main thread reports how long the last render took.
    public mutating func didRender(duration: TimeInterval, at time: TimeInterval) {
        renderedAt = time
        renderDuration = duration
    }

    /// The call ended: the content cut to the FINAL limit — also when nothing new
    /// arrived but the last snapshot was cut at the smaller streaming limit. Nil
    /// when the panel already shows exactly this.
    public mutating func finish() -> PanelSnapshot? {
        dirty = false
        guard shown != nil || !content.isEmpty else { return nil }
        let final = PanelCoalescer.cut(content, toUTF8Bytes: PluginLimits.maxPanelBytesFinal)
        guard final != shown else { return nil }
        shown = final
        return final
    }

    /// The longest prefix of whole characters within `maxBytes` of UTF-8.
    static func cut(_ text: String, toUTF8Bytes maxBytes: Int) -> PanelSnapshot {
        guard text.utf8.count > maxBytes else { return PanelSnapshot(markdown: text, truncated: false) }
        var used = 0
        var end = text.startIndex
        for character in text {
            used += character.utf8.count
            if used > maxBytes { break }
            end = text.index(after: end)
        }
        return PanelSnapshot(markdown: String(text[..<end]), truncated: true)
    }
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
    public func verdict(footprint: UInt64?) -> Verdict {
        guard let footprint else { return .processGone }
        return footprint > limit ? .overLimit(footprint) : .fine
    }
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
    private var step: Step
    private var nextAt: TimeInterval?

    public init(gracefully: Bool) { step = gracefully ? .sendShutdownRequest : .sendTerminate }

    /// The first step, and when to take the next one.
    public mutating func start(at time: TimeInterval) -> (Step, nextAt: TimeInterval?) {
        nextAt = time + (step == .sendShutdownRequest ? PluginLimits.shutdownGrace : PluginLimits.terminateGrace)
        return (step, nextAt)
    }

    /// Time passed without the process exiting. Before the next step is due,
    /// the current one is returned unchanged.
    public mutating func advance(at time: TimeInterval) -> (Step, nextAt: TimeInterval?) {
        if let due = nextAt, time < due { return (step, nextAt) }
        switch step {
        case .sendShutdownRequest:
            step = .sendTerminate
            nextAt = time + PluginLimits.terminateGrace
        case .sendTerminate:
            step = .sendKill
            nextAt = nil
        case .sendKill, .done:
            step = .done
            nextAt = nil
        }
        return (step, nextAt)
    }
}
