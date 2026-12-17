import Foundation
import XCTest
import JavaScriptCore
import PluginModel
import PluginProtocol
@testable import PluginJSRuntime

final class FakeTransport: HostTransport {
    var sent: [RPCMessage] = []
    func send(_ message: RPCMessage) { sent.append(message) }

    func notifications(_ method: String) -> [JSONValue?] {
        sent.compactMap { if case .notification(method, let p) = $0 { return p } else { return nil } }
    }
    func requests(_ method: String) -> [(RPCID, JSONValue?)] {
        sent.compactMap { if case .request(let id, method, let p) = $0 { return (id, p) } else { return nil } }
    }
    func result(for id: RPCID) -> JSONValue? {
        for m in sent { if case .response(id, let r) = m { return r } }
        return nil
    }
    func error(for id: RPCID) -> RPCError? {
        for m in sent { if case .error(id, let e) = m { return e } }
        return nil
    }
    /// True once a reply (result or error) to `id` was sent.
    func answered(_ id: RPCID) -> Bool { result(for: id) != nil || error(for: id) != nil }
}

/// Runs queued work when the test says so; time moves by hand.
final class ManualJSScheduler: JSThreadScheduler {
    var now: TimeInterval = 0
    final class Job: Cancellable {
        let at: TimeInterval; let work: () -> Void; var cancelled = false; let order: Int
        init(at: TimeInterval, order: Int, work: @escaping () -> Void) { self.at = at; self.order = order; self.work = work }
        func cancel() { cancelled = true }
    }
    var jobs: [Job] = []
    var counter = 0

    func async(_ work: @escaping () -> Void) { _ = async(after: 0, work) }
    @discardableResult
    func async(after seconds: TimeInterval, _ work: @escaping () -> Void) -> Cancellable {
        counter += 1
        let j = Job(at: now + seconds, order: counter, work: work)
        jobs.append(j)
        return j
    }
    /// Runs everything due by `now + seconds`.
    func advance(by seconds: TimeInterval = 0) {
        let target = now + seconds
        while let next = jobs.filter({ !$0.cancelled && $0.at <= target }).min(by: { ($0.at, $0.order) < ($1.at, $1.order) }) {
            jobs.removeAll { $0 === next }
            now = max(now, next.at)
            next.work()
        }
        now = target
    }
    var livePending: Int { jobs.filter { !$0.cancelled }.count }
}

final class FakeNetwork: NetworkClient {
    final class Request: Cancellable {
        let request: URLRequest
        let allow: (URL) -> Bool
        let onResponse: (HTTPURLResponse) -> Void
        let onData: (Data) -> Void
        let onComplete: (NetworkFailure?) -> Void
        var cancelled = false
        init(_ r: URLRequest, _ a: @escaping (URL) -> Bool, _ resp: @escaping (HTTPURLResponse) -> Void,
             _ d: @escaping (Data) -> Void, _ c: @escaping (NetworkFailure?) -> Void) {
            request = r; allow = a; onResponse = resp; onData = d; onComplete = c
        }
        func cancel() { cancelled = true }

        /// Answers with a status, headers and a body, in one chunk.
        func respond(status: Int = 200, headers: [String: String] = ["Content-Type": "application/json"], body: String) {
            onResponse(HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!)
            onData(Data(body.utf8))
            onComplete(nil)
        }
        /// Simulates a redirect: the client asks `allow`, then fails or continues.
        func redirect(to url: URL) -> Bool {
            if allow(url) { return true }
            onComplete(.redirectBlocked(url))
            return false
        }
    }
    var requests: [Request] = []
    func start(_ request: URLRequest, allow: @escaping (URL) -> Bool, onResponse: @escaping (HTTPURLResponse) -> Void,
               onData: @escaping (Data) -> Void, onComplete: @escaping (NetworkFailure?) -> Void) -> Cancellable {
        let r = Request(request, allow, onResponse, onData, onComplete)
        requests.append(r)
        return r
    }
}

/// Builds a runtime, initializes it with `source` and the given grants.
final class HostHarness {
    let transport = FakeTransport()
    let network = FakeNetwork()
    let scheduler = ManualJSScheduler()
    lazy var runtime = PluginHostRuntime(transport: transport, network: network, scheduler: scheduler,
                                         now: { [unowned self] in self.scheduler.now })
    var nextID = 1000
    var callCounter = 0

    func initialize(_ source: String, grants: Permissions = .none, preferences: [String: JSONValue] = [:]) -> RPCID {
        let id = RPCID.number(nextID); nextID += 1
        let p = InitializeParams(apiVersion: 1, qduoVersion: "26.12.40", locale: "zh-Hans",
                                 pluginID: PluginID(unchecked: "com.example.p"), pluginVersion: "1.0.0",
                                 grants: grants, preferences: preferences, source: source)
        runtime.receive(.request(id: id, method: Method.initialize, params: p.json))
        scheduler.advance()
        return id
    }

    /// Runs an action; returns the request id and the call id.
    @discardableResult
    func run(_ action: String = "go", text: String = "hello", data: JSONValue? = nil,
             context: (inout PluginContext) -> Void = { _ in }) -> (RPCID, CallID) {
        callCounter += 1
        let call = CallID("c\(callCounter)")
        let id = RPCID.number(nextID); nextID += 1
        var ctx = PluginContext(text: text, trigger: .selection, locale: "zh-Hans")
        context(&ctx)
        runtime.receive(.request(id: id, method: Method.actionRun,
                                 params: ActionRunParams(call: call, action: action, context: ctx, data: data).json))
        scheduler.advance()
        return (id, call)
    }

    /// Answers the host's last request for `method` with `result`.
    func reply(_ method: String, _ result: JSONValue) {
        guard let (id, _) = transport.requests(method).last else { return XCTFail("no \(method) request") }
        runtime.receive(.response(id: id, result: result))
        scheduler.advance()
    }
    func replyError(_ method: String, _ error: RPCError) {
        guard let (id, _) = transport.requests(method).last else { return XCTFail("no \(method) request") }
        runtime.receive(.error(id: id, error))
        scheduler.advance()
    }
}

final class FakeLimiter: ExecutionLimiter {
    var available = true
    var applied: [TimeInterval] = []
    var terminated = false
    func apply(limit seconds: TimeInterval, to context: JSContext) -> Bool { applied.append(seconds); return available }
    func consumeTermination(in context: JSContext) -> Bool { defer { terminated = false }; return terminated }
}

/// The real limiter; tests that need it skip (fail fast, never hang) when the
/// symbol is missing on this system.
func realLimiterOrSkip() throws -> SPIExecutionLimiter {
    let l = SPIExecutionLimiter(lookup: { dlsym(UnsafeMutableRawPointer(bitPattern: -2), $0) })
    guard l.isAvailable else { throw XCTSkip("JSContextGroupSetExecutionTimeLimit is not available here") }
    return l
}
