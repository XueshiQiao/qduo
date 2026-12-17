import Foundation
import JavaScriptCore
import PluginModel
import PluginProtocol

/// The JavaScriptCore side of QDuoConditionHost (docs/plugin-system.html,
/// section 9, "用代码判断"). Shared by every plugin; each plugin has its own
/// `JSVirtualMachine`, and every evaluation uses a brand-new `JSContext` that is
/// thrown away afterwards, so a function can neither remember earlier selections
/// nor see another plugin.
///
/// Messages: see `ConditionMessages` (PluginProtocol). An exception's message
/// never leaves this process. After a function is stopped by the time limit, the
/// next evaluation works normally (a new context every time).
public final class ConditionHostRuntime {
    public init(transport: HostTransport, limiter: ExecutionLimiter) { unimplemented() }

    public func receive(_ message: RPCMessage) { unimplemented() }

    public var isFinished: Bool { unimplemented() }
}
