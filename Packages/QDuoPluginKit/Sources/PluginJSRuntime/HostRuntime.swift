import Foundation
import JavaScriptCore
import PluginModel
import PluginProtocol

/// The JavaScriptCore side of QDuoPluginHost (docs/plugin-system.html, section 6).
///
/// Threading: one JS thread. `receive` and every callback below run on it; the
/// transport, the network client and the scheduler deliver onto it. JavaScriptCore
/// tolerates other threads (it locks), but one thread keeps the event loop order
/// predictable.

/// Sends messages to QDuo (stdout, one line each, written by a writer thread).
public protocol HostTransport: AnyObject {
    func send(_ message: RPCMessage)
}

/// Runs work on the JS thread.
public protocol JSThreadScheduler: AnyObject {
    func async(_ work: @escaping () -> Void)
    @discardableResult
    func async(after seconds: TimeInterval, _ work: @escaping () -> Void) -> Cancellable
}

/// HTTP for `fetch`. Every URL — the first and each redirect target — goes through
/// `allow` before any byte is sent; a redirect that fails it ends the request with
/// `NetworkFailure.redirectBlocked`. Implementations use an ephemeral URLSession
/// per plugin (no shared cookies or cache, docs section 12).
public protocol NetworkClient: AnyObject {
    func start(_ request: URLRequest,
               allow: @escaping (URL) -> Bool,
               onResponse: @escaping (HTTPURLResponse) -> Void,
               onData: @escaping (Data) -> Void,
               onComplete: @escaping (NetworkFailure?) -> Void) -> Cancellable
}

public enum NetworkFailure: Error, Equatable, Sendable {
    case redirectBlocked(URL)
    case transport(String)
    case cancelled
}

/// Stops a JS function that runs too long. The real one uses JavaScriptCore's
/// `JSContextGroupSetExecutionTimeLimit`, found with `dlsym` (it is not in the
/// public headers); see `SPIExecutionLimiter`.
public protocol ExecutionLimiter: AnyObject {
    /// False when the mechanism is unavailable.
    func apply(limit seconds: TimeInterval, to context: JSContext) -> Bool
    /// True (once) when the last evaluation in `context` was stopped by the limit,
    /// so a timeout can be told apart from the code throwing.
    func consumeTermination(in context: JSContext) -> Bool
}

/// `JSContextGroupSetExecutionTimeLimit` looked up by name. `lookup` is `dlsym`
/// in production; tests pass a lookup that fails to cover the fallback.
public final class SPIExecutionLimiter: ExecutionLimiter {
    public init(lookup: @escaping (String) -> UnsafeMutableRawPointer?) { unimplemented() }
    public var isAvailable: Bool { unimplemented() }
    public func apply(limit seconds: TimeInterval, to context: JSContext) -> Bool { unimplemented() }
    public func consumeTermination(in context: JSContext) -> Bool { unimplemented() }
}

/// The plugin host's runtime: loads main.js, answers QDuo's requests by calling the
/// plugin's exports, and gives the plugin `qduo.*` and the Web APIs.
///
/// Rules not obvious from the types:
///  - Exports are looked up as OWN properties only (`toString`, `constructor`…
///    from the prototype chain are never treated as actions).
///  - After `call.cancel`, if the plugin has not settled the call within
///    `cancelReplyDelay`, the host answers `userCancelled` itself and drops the
///    call's later result, so a plugin that ignores `input.signal` does not get
///    its whole process (and every other call) ended by QDuo.
///  - `fetch` refuses the forbidden request headers (`forbiddenHeaders`) with a
///    TypeError, so a plugin cannot reach another host on the same CDN with a
///    forged `Host`.
///  - When the last call ends, pending fetches are cancelled and timers cleared,
///    after one log line saying how many there were.
///  - Code that runs while loading main.js (no call active) cannot fetch or set
///    timers; such use is reported in `InitializeResult.loadWarnings`.
public final class PluginHostRuntime {
    public static let cancelReplyDelay: TimeInterval = 1.5
    public static let forbiddenHeaders: Set<String> = ["host", "cookie", "cookie2", "connection", "content-length",
                                                        "transfer-encoding", "upgrade", "te", "trailer", "keep-alive",
                                                        "proxy-authorization", "proxy-connection", "origin", "referer"]
    public init(transport: HostTransport, network: NetworkClient, scheduler: JSThreadScheduler,
                now: @escaping () -> TimeInterval) {
        unimplemented()
    }

    /// A message from QDuo (stdin). Handles `initialize`, `action.run`,
    /// `translator.translate`, `call.cancel`, `preferences.changed`, `shutdown`,
    /// responses to the host's own requests, and `ai.delta`.
    public func receive(_ message: RPCMessage) { unimplemented() }

    /// True after `shutdown` was answered; the process exits.
    public var isFinished: Bool { unimplemented() }

    /// Calls in progress (fetch and timers work only while this is above zero).
    public var activeCallCount: Int { unimplemented() }
}

/// Loads a main.js with no capabilities and reports its exports. Used ONLY where
/// a sandboxed host cannot run: `plugin validate` / `plugin run` inside an agent's
/// sandbox (outside it, the CLI asks a real QDuoPluginHost via `initialize`).
/// Never call it in the QDuo app: it runs plugin code in the calling process.
/// `limiter` stops a top-level infinite loop (`timeLimit` for the whole load).
public enum JSExportInspector {
    public struct Report: Equatable, Sendable {
        public var actions: [String]
        public var translators: [String]
        /// `moduleSyntax` (import/export), `topLevelCapabilityUse` (fetch or a
        /// timer at load time, which fails at run time), or a syntax/runtime error
        /// reported as `invalidJSON`-style text in arguments.
        public var issues: [ValidationIssue]
    }

    /// `path` is used in issue paths ("main.js").
    public static func inspect(source: String, path: String, limiter: ExecutionLimiter,
                               timeLimit: TimeInterval = 2) -> Report { unimplemented() }

    /// The function names exported by a conditions.js; an `async` function is
    /// reported as `asyncCondition` (it can only ever be "unknown").
    public static func conditionFunctions(source: String, path: String, limiter: ExecutionLimiter,
                                          timeLimit: TimeInterval = 2) -> (names: [String], issues: [ValidationIssue]) {
        unimplemented()
    }
}
