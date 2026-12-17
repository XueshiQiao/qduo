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
    public init(queue: DispatchQueue) { unimplemented() }
    public var now: TimeInterval { unimplemented() }
    public func async(_ work: @escaping () -> Void) { unimplemented() }
    @discardableResult
    public func async(after seconds: TimeInterval, _ work: @escaping () -> Void) -> Cancellable { unimplemented() }
}

/// Ephemeral URLSession; `allow` is asked for the first URL and in
/// `willPerformHTTPRedirection` for each hop. Delivers on the JS thread.
public final class URLSessionNetworkClient: NetworkClient {
    public init(scheduler: JSThreadScheduler) { unimplemented() }
    public func start(_ request: URLRequest, allow: @escaping (URL) -> Bool,
                      onResponse: @escaping (HTTPURLResponse) -> Void, onData: @escaping (Data) -> Void,
                      onComplete: @escaping (NetworkFailure?) -> Void) -> Cancellable { unimplemented() }
}

/// stdin → LineFramer → runtime (on the JS thread); runtime → stdout through a
/// writer thread. Exits the process at EOF on stdin.
public final class StdioHost {
    public init(scheduler: JSThreadScheduler) { unimplemented() }
    public var transport: HostTransport { unimplemented() }
    /// Reads stdin until EOF, handing each message to `receive`; never returns.
    public func run(receive: @escaping (RPCMessage) -> Void, isFinished: @escaping () -> Bool) -> Never { unimplemented() }
}

/// The hosts' start-up check (section 12): refuse to run plugin code if this
/// process can use Accessibility or Screen Recording. Neither call prompts.
public enum InheritedPermissionCheck {
    public static func isIsolated() -> Bool { unimplemented() }
}
