import ApplicationServices
import CoreGraphics
import Foundation
import JavaScriptCore
import PluginModel
import PluginProtocol
import PluginJSRuntime

// Adapters the two sandboxed host executables need (docs/plugin-system.html,
// section 16): thin wrappers over system calls, no decisions. Excluded from the
// 100% line-coverage rule; covered by the integration tests and
// scripts/check-plugin-sandbox.sh. Deliberately free of keychain and process-
// spawning code, which the hosts must not carry (see AppAdapters).

/// A serial queue as clock, scheduler and JS thread.
public final class DispatchQueueScheduler: JSThreadScheduler {
    private let queue: DispatchQueue

    public init(queue: DispatchQueue) { self.queue = queue }

    /// Seconds since boot, monotonic (the clock `asyncAfter` uses too).
    public var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    public func async(_ work: @escaping () -> Void) { queue.async(execute: work) }

    @discardableResult
    public func async(after seconds: TimeInterval, _ work: @escaping () -> Void) -> Cancellable {
        let item = DispatchWorkItem(block: work)
        queue.asyncAfter(deadline: .now() + max(0, seconds), execute: item)
        return WorkItemCancellable(item)
    }

    private final class WorkItemCancellable: Cancellable {
        let item: DispatchWorkItem
        init(_ item: DispatchWorkItem) { self.item = item }
        func cancel() { item.cancel() }
    }
}

/// Ephemeral URLSession; `allow` is asked for the first URL and in
/// `willPerformHTTPRedirection` for each hop. Callbacks arrive on the session's
/// own serial queue; `PluginHostRuntime` hops to the JS thread itself.
public final class URLSessionNetworkClient: NSObject, NetworkClient, URLSessionDataDelegate {
    private final class Task: Cancellable {
        let allow: (URL) -> Bool
        let onResponse: (HTTPURLResponse) -> Void
        let onData: (Data) -> Void
        let onComplete: (NetworkFailure?) -> Void
        var task: URLSessionDataTask?
        var blocked: URL?
        init(allow: @escaping (URL) -> Bool, onResponse: @escaping (HTTPURLResponse) -> Void,
             onData: @escaping (Data) -> Void, onComplete: @escaping (NetworkFailure?) -> Void) {
            self.allow = allow; self.onResponse = onResponse; self.onData = onData; self.onComplete = onComplete
        }
        func cancel() { task?.cancel() }
    }

    private let delegateQueue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        return q
    }()
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration, delegate: self, delegateQueue: delegateQueue)
    }()
    private var tasks: [Int: Task] = [:]
    private let lock = NSLock()

    public init(scheduler: JSThreadScheduler) { super.init() }

    public func start(_ request: URLRequest, allow: @escaping (URL) -> Bool,
                      onResponse: @escaping (HTTPURLResponse) -> Void, onData: @escaping (Data) -> Void,
                      onComplete: @escaping (NetworkFailure?) -> Void) -> Cancellable {
        let entry = Task(allow: allow, onResponse: onResponse, onData: onData, onComplete: onComplete)
        guard let url = request.url, allow(url) else {
            delegateQueue.addOperation { onComplete(.redirectBlocked(request.url ?? URL(string: "about:blank")!)) }
            return entry
        }
        let task = session.dataTask(with: request)
        entry.task = task
        lock.lock(); tasks[task.taskIdentifier] = entry; lock.unlock()
        task.resume()
        return entry
    }

    private func entry(_ task: URLSessionTask) -> Task? {
        lock.lock(); defer { lock.unlock() }
        return tasks[task.taskIdentifier]
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let entry = entry(task), let url = request.url else { return completionHandler(nil) }
        if entry.allow(url) { return completionHandler(request) }
        entry.blocked = url
        completionHandler(nil)
        task.cancel()
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                           completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let entry = entry(dataTask), entry.blocked == nil, let http = response as? HTTPURLResponse else {
            return completionHandler(.cancel)
        }
        entry.onResponse(http)
        completionHandler(.allow)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let entry = entry(dataTask), entry.blocked == nil else { return }
        entry.onData(data)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock(); let entry = tasks.removeValue(forKey: task.taskIdentifier); lock.unlock()
        guard let entry else { return }
        if let blocked = entry.blocked { return entry.onComplete(.redirectBlocked(blocked)) }
        guard let error else { return entry.onComplete(nil) }
        if (error as? URLError)?.code == .cancelled { return entry.onComplete(.cancelled) }
        entry.onComplete(.transport(error.localizedDescription))
    }
}

/// stdin → LineFramer → runtime (on the JS thread); runtime → stdout through a
/// writer thread. Exits the process at EOF on stdin.
///
/// The read loop blocks the thread that calls `run` (the process's main
/// thread). The hosts have no user interface, so nothing waits on that thread.
public final class StdioHost {
    private let scheduler: JSThreadScheduler
    private let output = Output()

    private final class Output: HostTransport {
        let writer = DispatchQueue(label: "qduo.host.stdout")
        func send(_ message: RPCMessage) {
            let line = message.encodedLine()
            writer.async { FileHandle.standardOutput.write(line) }
        }
    }

    public init(scheduler: JSThreadScheduler) { self.scheduler = scheduler }

    public var transport: HostTransport { output }

    /// Reads stdin until EOF, handing each message to `receive`; never returns.
    public func run(receive: @escaping (RPCMessage) -> Void, isFinished: @escaping () -> Bool) -> Never {
        var framer = LineFramer()
        let output = self.output
        while true {
            let chunk = FileHandle.standardInput.availableData
            if chunk.isEmpty {
                // QDuo quit or crashed: leave at once.
                output.writer.sync {}
                exit(0)
            }
            for piece in framer.append(chunk) {
                guard case .line(let line) = piece else {
                    FileHandle.standardError.write(Data("a line from QDuo was too long\n".utf8))
                    exit(65)
                }
                guard case .message(let message) = RPCMessage.decode(line) else {
                    FileHandle.standardError.write(Data("ignored a line from QDuo that is not a message\n".utf8))
                    continue
                }
                scheduler.async {
                    receive(message)
                    if isFinished() {
                        output.writer.sync {}
                        exit(0)
                    }
                }
            }
        }
    }
}

/// The hosts' start-up check (section 12): refuse to run plugin code if this
/// process can use Accessibility or Screen Recording. Neither call prompts.
public enum InheritedPermissionCheck {
    public static func isIsolated() -> Bool { inherited().isEmpty }

    /// The permissions this process has that it must not: "Accessibility",
    /// "Screen Recording". Empty when isolated.
    public static func inherited() -> [String] {
        var found: [String] = []
        if AXIsProcessTrusted() { found.append("Accessibility") }
        if CGPreflightScreenCaptureAccess() { found.append("Screen Recording") }
        return found
    }
}
