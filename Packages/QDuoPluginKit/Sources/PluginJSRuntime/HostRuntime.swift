import CryptoKit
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
    /// `void JSContextGroupSetExecutionTimeLimit(JSContextGroupRef, double,
    /// JSShouldTerminateCallback, void *)`; the callback returns true to stop.
    private typealias ShouldTerminate = @convention(c) (JSContextRef?, UnsafeMutableRawPointer?) -> Bool
    private typealias SetLimit = @convention(c) (JSContextGroupRef?, Double, ShouldTerminate?, UnsafeMutableRawPointer?) -> Void

    private let setLimit: SetLimit?

    /// Global contexts whose evaluation the limit stopped, until reported.
    private static let lock = NSLock()
    private static var stopped = Set<OpaquePointer>()

    public init(lookup: @escaping (String) -> UnsafeMutableRawPointer?) {
        setLimit = lookup("JSContextGroupSetExecutionTimeLimit").map { unsafeBitCast($0, to: SetLimit.self) }
    }

    public var isAvailable: Bool { setLimit != nil }

    public func apply(limit seconds: TimeInterval, to context: JSContext) -> Bool {
        guard let setLimit else { return false }
        let callback: ShouldTerminate = { ctx, _ in
            SPIExecutionLimiter.lock.lock()
            SPIExecutionLimiter.stopped.insert(JSContextGetGlobalContext(ctx)!)
            SPIExecutionLimiter.lock.unlock()
            return true
        }
        setLimit(JSContextGetGroup(context.jsGlobalContextRef), seconds, callback, nil)
        return true
    }

    public func consumeTermination(in context: JSContext) -> Bool {
        SPIExecutionLimiter.lock.lock()
        defer { SPIExecutionLimiter.lock.unlock() }
        return SPIExecutionLimiter.stopped.remove(context.jsGlobalContextRef) != nil
    }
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
///  - Fetches are not tied to a call (a promise chain cannot be followed back to
///    the call that started it): cancelling a call cancels every fetch when no
///    other call is still running, and the last call ending cancels them all.
public final class PluginHostRuntime {
    public static let cancelReplyDelay: TimeInterval = 1.5
    public static let forbiddenHeaders: Set<String> = ["host", "cookie", "cookie2", "connection", "content-length",
                                                        "transfer-encoding", "upgrade", "te", "trailer", "keep-alive",
                                                        "proxy-authorization", "proxy-connection", "origin", "referer"]

    private let transport: HostTransport
    private let network: NetworkClient
    private let scheduler: JSThreadScheduler
    private let now: () -> TimeInterval

    private var context: JSContext?
    private var hooks: JSValue?
    private var grants = Permissions.none
    private var loading = false
    private var loadWarnings: [String] = []
    private var finished = false
    private var outgoing = PendingRequests()
    private var lastException: JSValue?

    private final class Call {
        let request: RPCID
        var cancelTimer: Cancellable?
        var cancelled = false
        init(request: RPCID) { self.request = request }
    }
    private var calls: [CallID: Call] = [:]
    private var fetches: [Int: Cancellable] = [:]
    private var timers: [Int: Cancellable] = [:]

    public init(transport: HostTransport, network: NetworkClient, scheduler: JSThreadScheduler,
                now: @escaping () -> TimeInterval) {
        self.transport = transport
        self.network = network
        self.scheduler = scheduler
        self.now = now
    }

    /// True after `shutdown` was answered; the process exits.
    public var isFinished: Bool { finished }

    /// Calls in progress (fetch and timers work only while this is above zero).
    public var activeCallCount: Int { calls.count }

    /// A message from QDuo (stdin). Handles `initialize`, `action.run`,
    /// `translator.translate`, `call.cancel`, `preferences.changed`, `shutdown`,
    /// responses to the host's own requests, and `ai.delta`.
    public func receive(_ message: RPCMessage) {
        switch message {
        case .request(let id, Method.initialize, let params): initialize(id, params)
        case .request(let id, Method.actionRun, let params): run(id, params, kind: "action")
        case .request(let id, Method.translate, let params): run(id, params, kind: "translator")
        case .request(let id, Method.shutdown, _):
            finished = true
            transport.send(.response(id: id, result: [:]))
        case .request(let id, let method, _):
            transport.send(.error(id: id, .methodNotFound(method)))
        case .notification(Method.callCancel, let params):
            if let call = params?.objectValue?["call"]?.stringValue { cancel(CallID(call)) }
        case .notification(Method.preferencesChanged, let params):
            if let prefs = params?.objectValue?["preferences"], case .object = prefs { hook("setPreferences", string(prefs)) }
        case .notification(Method.aiDelta, let params):
            if case .success(let delta) = AIDelta.parse(params), case .number(let n) = delta.request {
                hook("aiDelta", n, delta.text, delta.reset)
            }
        case .notification:
            break
        case .response(let id, let result):
            deliver(id, ok: true, payload: string(result))
        case .error(let id?, let error):
            deliver(id, ok: false, payload: string(["code": .number(Double(error.code)), "message": .string(error.message)]))
        case .error(nil, _):
            break
        }
    }

    // MARK: Loading

    private func initialize(_ id: RPCID, _ params: JSONValue?) {
        guard context == nil else { return transport.send(.error(id: id, .invalidRequest("already initialized"))) }
        let p: InitializeParams
        switch InitializeParams.parse(params) {
        case .failure(let e): return transport.send(.error(id: id, e))
        case .success(let parsed): p = parsed
        }
        guard let source = p.source else { return transport.send(.error(id: id, .invalidParams("source is required"))) }
        grants = p.grants
        let context = JSContext(virtualMachine: JSVirtualMachine())!
        context.exceptionHandler = { [weak self] _, exception in self?.lastException = exception }
        self.context = context
        let hooks = context.evaluateScript(JSPrelude.host).call(withArguments: [nativeFunctions(context)])!
        self.hooks = hooks
        hook("setPreferences", string(.object(p.preferences)))

        loading = true
        defer { loading = false }
        let module = hooks.invokeMethod("module", withArguments: [])!
        if let failure = JSLoader.load(source, path: "main.js", module: module, in: context, exception: { self.takeException() }) {
            self.context = nil
            self.hooks = nil
            return transport.send(.error(id: id, RPCError(code: -32603, message: failure)))
        }
        // Built by the prelude's own JSON.stringify, captured before main.js ran.
        let exports = (hooks.invokeMethod("exportsList", withArguments: [])!.toDictionary() as? [String: [String]])!
        let result = InitializeResult(apiVersion: PluginManifest.supportedAPIVersions.upperBound,
                                      actions: exports["actions"]!, translators: exports["translators"]!,
                                      loadWarnings: loadWarnings)
        transport.send(.response(id: id, result: result.json))
    }

    private func takeException() -> JSValue? {
        defer { lastException = nil }
        return lastException
    }

    // MARK: Calls

    private func run(_ id: RPCID, _ params: JSONValue?, kind: String) {
        guard hooks != nil else { return transport.send(.error(id: id, RPCError(.notNow, "the plugin is not initialized"))) }
        let call: CallID, name: String, input: JSONValue, data: JSONValue?
        if kind == "action" {
            switch ActionRunParams.parse(params) {
            case .failure(let e): return transport.send(.error(id: id, e))
            case .success(let p): (call, name, input, data) = (p.call, p.action, p.context, p.data)
            }
        } else {
            switch TranslateParams.parse(params) {
            case .failure(let e): return transport.send(.error(id: id, e))
            case .success(let p):
                (call, name, data) = (p.call, p.translator, nil)
                input = ["text": .string(p.text), "from": p.from.map(JSONValue.string) ?? .null, "to": .string(p.to)]
            }
        }
        guard calls[call] == nil else { return transport.send(.error(id: id, .invalidRequest("call \(call) is already running"))) }
        calls[call] = Call(request: id)
        let found = hook("run", call.rawValue, kind, name, string(input), data.map(string) ?? "")!.toBool()
        if !found, calls.removeValue(forKey: call) != nil {
            transport.send(.error(id: id, .methodNotFound("\(kind) \(name)")))
        }
    }

    /// The plugin's answer for `call` (from JavaScript).
    private func settle(_ callID: String, ok: Bool, payload: String) {
        let id = CallID(callID)
        guard let call = calls[id] else { return }
        // Unreadable only if the plugin replaced JSON.stringify.
        guard let value = try? JSONValue.parse(Data(payload.utf8)) else {
            transport.send(.error(id: call.request, RPCError(code: -32603, message: "the plugin's answer could not be read")))
            return finish(id)
        }
        if ok {
            switch CallResult.parse(value) {
            case .success(let result): transport.send(.response(id: call.request, result: result.json))
            case .failure(let problem):
                transport.send(.error(id: call.request, RPCError(code: -32603, message: "the plugin returned an invalid result: \(problem)")))
            }
        } else {
            let code = value.objectValue?["code"]?.intValue ?? -32000
            transport.send(.error(id: call.request, RPCError(code: code, message: value.objectValue?["message"]?.stringValue ?? "error")))
        }
        finish(id)
    }

    private func finish(_ id: CallID) {
        guard let call = calls.removeValue(forKey: id) else { return }
        call.cancelTimer?.cancel()
        hook("forget", id.rawValue)
        if calls.isEmpty { stopPendingWork() }
    }

    private func cancel(_ id: CallID) {
        guard let call = calls[id], !call.cancelled else { return }
        call.cancelled = true
        hook("cancel", id.rawValue)
        guard calls[id] != nil else { return }        // the plugin settled at once
        if !calls.values.contains(where: { !$0.cancelled }) { cancelFetches(reason: "the call was cancelled") }
        call.cancelTimer = scheduler.async(after: PluginHostRuntime.cancelReplyDelay) { [weak self] in
            guard let self, self.calls[id] != nil else { return }
            self.transport.send(.error(id: call.request, RPCError(.userCancelled, "cancelled")))
            self.finish(id)
        }
    }

    /// The last call ended: plugins work only while they are being used.
    private func stopPendingWork() {
        let f = fetches.count, t = timers.count
        guard f + t > 0 else { return }
        log("warn", "\(f) fetch\(f == 1 ? "" : "es") and \(t) timer\(t == 1 ? "" : "s") were still running when the last call ended; they were stopped")
        for request in fetches.values { request.cancel() }
        for timer in timers.values { timer.cancel() }
        fetches = [:]
        timers = [:]
        hook("dropAll")
    }

    private func cancelFetches(reason: String) {
        let ids = fetches.keys.sorted()
        for id in ids {
            fetches.removeValue(forKey: id)?.cancel()
            hook("fetchEvent", id, "complete", reason)
        }
    }

    private func deliver(_ id: RPCID, ok: Bool, payload: String) {
        guard outgoing.resolve(id) != .unknown, case .number(let n) = id else { return }
        hook("deliver", n, ok, payload)
    }

    // MARK: The JavaScript bridge

    @discardableResult
    private func hook(_ name: String, _ arguments: Any...) -> JSValue? {
        guard let hooks else { return nil }
        let result = hooks.invokeMethod(name, withArguments: arguments)
        if let exception = takeException() { log("error", "uncaught: \(exception)") }
        return result
    }

    private func string(_ value: JSONValue) -> String { String(decoding: value.serialized(), as: UTF8.self) }

    private func log(_ level: String, _ message: String) {
        transport.send(.notification(method: "log", params: ["level": .string(level), "message": .string(message)]))
    }

    private func refuseOutsideACall(_ what: String) -> Bool {
        guard calls.isEmpty else { return false }
        if loading, !loadWarnings.contains(where: { $0.hasPrefix(what) }) {
            loadWarnings.append("\(what) was used while main.js was loading; it only works during a call, so move it into a function")
        }
        return true
    }

    private func nativeFunctions(_ context: JSContext) -> JSValue {
        let native = JSValue(newObjectIn: context)!
        func define(_ name: String, _ block: Any) { native.setObject(block, forKeyedSubscript: name as NSString) }
        define("send", { [unowned self] (method: String, params: String, wantsReply: Bool) -> Int in
            // Unreadable only if the plugin replaced JSON.stringify; QDuo then
            // refuses the empty parameters.
            let value = (try? JSONValue.parse(Data(params.utf8))) ?? [:]
            guard wantsReply else {
                self.transport.send(.notification(method: method, params: value))
                return 0
            }
            let id = self.outgoing.register(method: method)
            self.transport.send(.request(id: id, method: method, params: value))
            guard case .number(let n) = id else { return 0 }
            return n
        } as @convention(block) (String, String, Bool) -> Int)
        define("settle", { [unowned self] (call: String, ok: Bool, payload: String) in
            self.settle(call, ok: ok, payload: payload)
        } as @convention(block) (String, Bool, String) -> Void)
        define("log", { [unowned self] (level: String, message: String) in
            self.log(level, message)
        } as @convention(block) (String, String) -> Void)
        define("urlParse", { (href: String, base: String) -> String in
            WebSupport.parseURL(href, base: base)
        } as @convention(block) (String, String) -> String)
        define("uuid", { UUID().uuidString.lowercased() } as @convention(block) () -> String)
        define("random", { (count: Int) -> String in
            var generator = SystemRandomNumberGenerator()
            return Data((0..<max(0, count)).map { _ in UInt8.random(in: .min ... .max, using: &generator) }).base64EncodedString()
        } as @convention(block) (Int) -> String)
        define("digest", { (algorithm: String, data: String) -> String in
            // The prelude's own encoder made these strings.
            WebSupport.digest(algorithm, Data(base64Encoded: data)!)
        } as @convention(block) (String, String) -> String)
        define("hmac", { (hash: String, key: String, data: String) -> String in
            WebSupport.hmac(hash, key: Data(base64Encoded: key)!, data: Data(base64Encoded: data)!)
        } as @convention(block) (String, String, String) -> String)
        define("timerStart", { [unowned self] (id: Int, seconds: Double, repeats: Bool, kind: String) -> Bool in
            self.startTimer(id, seconds, repeats, kind)
        } as @convention(block) (Int, Double, Bool, String) -> Bool)
        define("timerCancel", { [unowned self] (id: Int) in
            self.timers.removeValue(forKey: id)?.cancel()
        } as @convention(block) (Int) -> Void)
        define("fetchStart", { [unowned self] (id: Int, url: String, method: String, headers: String, body: JSValue) -> String in
            self.startFetch(id, url, method, headers, body.isString ? body.toString() : nil)
        } as @convention(block) (Int, String, String, String, JSValue) -> String)
        define("fetchCancel", { [unowned self] (id: Int) in
            self.fetches.removeValue(forKey: id)?.cancel()
        } as @convention(block) (Int) -> Void)
        return native
    }

    // MARK: Timers and fetch

    private func startTimer(_ id: Int, _ seconds: Double, _ repeats: Bool, _ kind: String) -> Bool {
        if refuseOutsideACall(kind) { return false }
        schedule(id, seconds, repeats)
        return true
    }

    private func schedule(_ id: Int, _ seconds: Double, _ repeats: Bool) {
        timers[id] = scheduler.async(after: seconds) { [weak self] in
            guard let self, self.timers[id] != nil else { return }
            if repeats { self.schedule(id, seconds, true) } else { self.timers[id] = nil }
            self.hook("timerFire", id, repeats)
        }
    }

    private func startFetch(_ id: Int, _ text: String, _ method: String, _ headersJSON: String, _ body: String?) -> String {
        if refuseOutsideACall("fetch") { return "fetch only works while a call is running" }
        guard let url = URL(string: text) else { return "fetch: invalid URL \(text)" }
        let allowlist = grants.network
        if case .denied(let reason) = allowlist.decision(for: url) {
            return "fetch to \(url.host ?? text) is not allowed (\(reason.rawValue)); list the host in permissions.network"
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        guard case .array(let pairs)? = try? JSONValue.parse(Data(headersJSON.utf8)) else {
            return "fetch: the headers could not be read"
        }
        for pair in pairs {
            guard let name = pair.arrayValue?.first?.stringValue, let value = pair.arrayValue?.last?.stringValue else { continue }
            let lower = name.lowercased()
            if PluginHostRuntime.forbiddenHeaders.contains(lower) || lower.hasPrefix("proxy-") || lower.hasPrefix("sec-") {
                return "fetch: the \"\(lower)\" header cannot be set"
            }
            request.setValue(value, forHTTPHeaderField: name)
        }
        if let body { request.httpBody = Data(base64Encoded: body) }
        fetches[id] = network.start(request, allow: { allowlist.decision(for: $0) == .allowed }, onResponse: { [weak self] response in
            self?.scheduler.async { self?.fetchResponse(id, response, requested: url) }
        }, onData: { [weak self] data in
            let encoded = data.base64EncodedString()
            self?.scheduler.async { self?.hook("fetchEvent", id, "data", encoded) }
        }, onComplete: { [weak self] failure in
            self?.scheduler.async { self?.fetchComplete(id, failure) }
        })
        return ""
    }

    private func fetchResponse(_ id: Int, _ response: HTTPURLResponse, requested: URL) {
        guard fetches[id] != nil else { return }
        let headers = response.allHeaderFields.map { JSONValue.array([.string("\($0.key)"), .string("\($0.value)")]) }
        var final = requested
        if let url = response.url { final = url }
        let meta: JSONValue = ["status": .number(Double(response.statusCode)),
                               "statusText": .string(HTTPURLResponse.localizedString(forStatusCode: response.statusCode)),
                               "headers": .array(headers), "url": .string(final.absoluteString),
                               "redirected": .bool(final != requested)]
        hook("fetchEvent", id, "response", string(meta))
    }

    private func fetchComplete(_ id: Int, _ failure: NetworkFailure?) {
        guard fetches.removeValue(forKey: id) != nil else { return }
        let message: String
        switch failure {
        case nil: message = ""
        case .redirectBlocked(let url)?: message = "fetch: the redirect to \(url.host ?? url.absoluteString) is not allowed by permissions.network"
        case .transport(let text)?: message = "fetch failed: \(text)"
        case .cancelled?: message = "fetch was cancelled"
        }
        hook("fetchEvent", id, "complete", message)
    }
}

/// Loading a CommonJS file into a context.
enum JSLoader {
    /// Nil on success, else the message to report. The source is wrapped in a
    /// function on the same first line, so line numbers in errors stay right.
    static func load(_ source: String, path: String, module: JSValue, in context: JSContext,
                     exception: () -> JSValue?) -> String? {
        let wrapper = context.evaluateScript("(function (module, exports) { " + source + "\n})", withSourceURL: URL(string: path))
        if let e = exception() { return message(e, source: source) }
        _ = wrapper!.call(withArguments: [module, module.forProperty("exports")!])
        if let e = exception() { return message(e, source: source) }
        return nil
    }

    static func message(_ exception: JSValue, source: String) -> String {
        let text: String = exception.toString()
        return isModuleSyntax(text, source: source)
            ? text + ". main.js must be one CommonJS file: use module.exports, not import/export (bundle with esbuild --format=cjs)"
            : text
    }

    static func isModuleSyntax(_ message: String, source: String) -> Bool {
        message.hasPrefix("SyntaxError") && source.range(of: #"(^|\n)\s*(import|export)\b"#, options: .regularExpression) != nil
    }

    /// The own function-valued properties of `value` (an object), in order.
    static func functionNames(_ value: JSValue?, in context: JSContext) -> [String] {
        let names = context.evaluateScript("""
        (function (t) {
          if (t === null || (typeof t !== 'object' && typeof t !== 'function')) return [];
          return Object.keys(t).filter(function (k) { return typeof t[k] === 'function'; });
        })
        """)!.call(withArguments: [value ?? JSValue(undefinedIn: context)!])!
        return names.toArray().compactMap { $0 as? String }
    }
}

/// Web API helpers that need Foundation or CryptoKit.
enum WebSupport {
    /// The parts of a URL as JSON for the JavaScript `URL` class; "" when `href`
    /// (resolved against `base`) is not an absolute URL.
    static func parseURL(_ href: String, base: String) -> String {
        var baseURL: URL?
        if !base.isEmpty {
            guard let b = URL(string: base), b.scheme != nil else { return "" }
            baseURL = b
        }
        guard let url = URL(string: href, relativeTo: baseURL)?.absoluteURL, let scheme = url.scheme?.lowercased(),
              let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return "" }
        let slashes = url.absoluteString.dropFirst(scheme.count + 1).hasPrefix("//")
        var path = c.percentEncodedPath
        if slashes && path.isEmpty { path = "/" }
        let defaultPort = ["http": 80, "https": 443, "ws": 80, "wss": 443][scheme]
        let port = c.port.flatMap { $0 == defaultPort ? nil : String($0) } ?? ""
        let parts: JSONValue = [
            "protocol": .string(scheme + ":"), "username": .string(c.percentEncodedUser ?? ""),
            "password": .string(c.percentEncodedPassword ?? ""), "hostname": .string((c.percentEncodedHost ?? "").lowercased()),
            "port": .string(port), "pathname": .string(path), "query": .string(c.percentEncodedQuery ?? ""),
            "hash": .string(c.percentEncodedFragment.map { "#" + $0 } ?? ""), "slashes": .bool(slashes),
        ]
        return String(decoding: parts.serialized(), as: UTF8.self)
    }

    /// Base64 of the digest; "" for an algorithm this host does not offer.
    static func digest(_ algorithm: String, _ data: Data) -> String {
        switch algorithm {
        case "SHA-1": return Data(Insecure.SHA1.hash(data: data)).base64EncodedString()
        case "SHA-256": return Data(SHA256.hash(data: data)).base64EncodedString()
        case "SHA-384": return Data(SHA384.hash(data: data)).base64EncodedString()
        case "SHA-512": return Data(SHA512.hash(data: data)).base64EncodedString()
        default: return ""
        }
    }

    static func hmac(_ hash: String, key: Data, data: Data) -> String {
        let k = SymmetricKey(data: key)
        switch hash {
        case "SHA-1": return Data(HMAC<Insecure.SHA1>.authenticationCode(for: data, using: k)).base64EncodedString()
        case "SHA-256": return Data(HMAC<SHA256>.authenticationCode(for: data, using: k)).base64EncodedString()
        case "SHA-384": return Data(HMAC<SHA384>.authenticationCode(for: data, using: k)).base64EncodedString()
        case "SHA-512": return Data(HMAC<SHA512>.authenticationCode(for: data, using: k)).base64EncodedString()
        default: return ""
        }
    }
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
        /// timer at load time, which fails at run time), or `scriptError` for any
        /// other error while loading (its message in the arguments).
        public var issues: [ValidationIssue]
    }

    /// `path` is used in issue paths ("main.js").
    public static func inspect(source: String, path: String, limiter: ExecutionLimiter,
                               timeLimit: TimeInterval = 2) -> Report {
        let loaded = load(source, path: path, limiter: limiter, timeLimit: timeLimit)
        guard let module = loaded.module else { return Report(actions: [], translators: [], issues: loaded.issues) }
        let exports = module.forProperty("exports")
        let services = exports?.isObject == true ? exports?.forProperty("services") : nil
        return Report(actions: JSLoader.functionNames(exports?.isObject == true ? exports?.forProperty("actions") : nil, in: loaded.context),
                      translators: JSLoader.functionNames(services?.isObject == true ? services?.forProperty("translators") : nil, in: loaded.context),
                      issues: loaded.issues)
    }

    /// The function names exported by a conditions.js; an `async` function is
    /// reported as `asyncCondition` (it can only ever be "unknown").
    public static func conditionFunctions(source: String, path: String, limiter: ExecutionLimiter,
                                          timeLimit: TimeInterval = 2) -> (names: [String], issues: [ValidationIssue]) {
        let loaded = load(source, path: path, limiter: limiter, timeLimit: timeLimit)
        guard let module = loaded.module else { return ([], loaded.issues) }
        let exports = module.forProperty("exports")
        let names = JSLoader.functionNames(exports, in: loaded.context)
        var issues = loaded.issues
        for name in names where exports?.forProperty(name)?.forProperty("constructor")?.forProperty("name")?.toString() == "AsyncFunction" {
            issues.append(ValidationIssue(.warning, path, .asyncCondition, [name]))
        }
        return (names, issues)
    }

    /// Runs the file in an empty context where fetch and the timers only record
    /// that they were used.
    private static func load(_ source: String, path: String, limiter: ExecutionLimiter,
                             timeLimit: TimeInterval) -> (module: JSValue?, context: JSContext, issues: [ValidationIssue]) {
        let context = JSContext()!
        var exception: JSValue?
        context.exceptionHandler = { _, e in exception = e }
        context.evaluateScript(JSPrelude.bare)
        var used = false
        let record: @convention(block) () -> Void = { used = true }
        context.setObject(record, forKeyedSubscript: "__used" as NSString)
        context.evaluateScript("""
        (function (used) {
          globalThis.fetch = function () { used(); return Promise.reject(new TypeError('no fetch while loading')); };
          globalThis.setTimeout = globalThis.setInterval = function () { used(); return 0; };
        })(__used); delete globalThis.__used;
        """)
        _ = limiter.apply(limit: timeLimit, to: context)
        let module = context.evaluateScript("({ exports: {} })")!
        let take: () -> JSValue? = { defer { exception = nil }; return exception }
        if let failure = JSLoader.load(source, path: path, module: module, in: context, exception: take) {
            let stopped = limiter.consumeTermination(in: context)
            let code: IssueCode = !stopped && JSLoader.isModuleSyntax(failure, source: source) ? .moduleSyntax : .scriptError
            let text = stopped ? "\(path) ran for more than \(timeLimit) s while loading" : failure
            return (nil, context, [ValidationIssue(.error, path, code, code == .scriptError ? [text] : [])])
        }
        let issues = used ? [ValidationIssue(.warning, path, .topLevelCapabilityUse)] : []
        return (module, context, issues)
    }
}
