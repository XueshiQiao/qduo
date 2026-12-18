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
    /// How long loading a conditions.js may run.
    static let loadTimeLimit: TimeInterval = 1

    private let transport: HostTransport
    private let limiter: ExecutionLimiter
    private var plugins: [PluginID: (machine: JSVirtualMachine, source: String)] = [:]
    private var finished = false

    public init(transport: HostTransport, limiter: ExecutionLimiter) {
        self.transport = transport
        self.limiter = limiter
    }

    public var isFinished: Bool { finished }

    public func receive(_ message: RPCMessage) {
        switch message {
        case .request(let id, Method.conditionsLoad, let params):
            switch ConditionMessages.parseLoadParams(params) {
            case .failure(let e): transport.send(.error(id: id, e))
            case .success(let (plugin, source)): load(id, plugin, source)
            }
        case .request(let id, Method.conditionsEvaluate, let params):
            switch ConditionMessages.parseEvaluateParams(params) {
            case .failure(let e): transport.send(.error(id: id, e))
            case .success(let p):
                let verdicts = evaluate(p.plugin, p.functions, selection: p.selection, timeLimit: p.timeLimit)
                transport.send(.response(id: id, result: ConditionMessages.evaluateResult(verdicts)))
            }
        case .request(let id, Method.shutdown, _):
            finished = true
            transport.send(.response(id: id, result: [:]))
        case .request(let id, let method, _):
            transport.send(.error(id: id, .methodNotFound(method)))
        case .notification(ConditionMessages.unload, let params):
            if let text = params?.objectValue?["plugin"]?.stringValue { plugins[PluginID(unchecked: text)] = nil }
        case .notification, .response, .error:
            break
        }
    }

    private func load(_ id: RPCID, _ plugin: PluginID, _ source: String) {
        guard source.utf8.count <= PluginLimits.maxConditionsFileBytes else {
            return transport.send(.error(id: id, .invalidParams("conditions.js is larger than \(PluginLimits.maxConditionsFileBytes) bytes")))
        }
        let machine = JSVirtualMachine()!
        let (context, take) = ConditionHostRuntime.freshContext(machine)
        _ = limiter.apply(limit: ConditionHostRuntime.loadTimeLimit, to: context)
        let module = context.evaluateScript("({ exports: {} })")!
        if let failure = JSLoader.load(source, path: "conditions.js", module: module, in: context, exception: take) {
            _ = limiter.consumeTermination(in: context)
            return transport.send(.error(id: id, RPCError(code: -32603, message: failure)))
        }
        plugins[plugin] = (machine, source)
        let names = JSLoader.functionNames(module.forProperty("exports"), in: context)
        transport.send(.response(id: id, result: ConditionMessages.loadResult(functions: names)))
    }

    private static func freshContext(_ machine: JSVirtualMachine) -> (JSContext, () -> JSValue?) {
        let context = JSContext(virtualMachine: machine)!
        final class Box { var exception: JSValue? }
        let box = Box()
        context.exceptionHandler = { _, e in box.exception = e }
        context.evaluateScript(JSPrelude.bare)
        return (context, { defer { box.exception = nil }; return box.exception })
    }

    /// All the functions share one fresh context; one stopped by the time limit
    /// leaves that context unusable, so the next function gets a new one.
    private func evaluate(_ plugin: PluginID, _ functions: [String], selection: JSONValue,
                          timeLimit: TimeInterval) -> [String: ConditionMessages.Verdict] {
        var verdicts: [String: ConditionMessages.Verdict] = [:]
        guard let entry = plugins[plugin] else {
            for name in functions { verdicts[name] = .unknown(.functionMissing) }
            return verdicts
        }
        let json = String(decoding: selection.serialized(), as: UTF8.self)
        var current: (context: JSContext, take: () -> JSValue?, exports: JSValue?, sel: JSValue?)?
        for name in functions {
            if current == nil {
                let (context, take) = ConditionHostRuntime.freshContext(entry.machine)
                _ = limiter.apply(limit: timeLimit, to: context)
                let module = context.evaluateScript("({ exports: {} })")!
                let failed = JSLoader.load(entry.source, path: "conditions.js", module: module, in: context, exception: take) != nil
                let freeze = context.evaluateScript("""
                (function (j) { var s = JSON.parse(j); (function f(o) { Object.freeze(o);
                  Object.keys(o).forEach(function (k) { if (o[k] && typeof o[k] === 'object') f(o[k]); }); })(s); return s; })
                """)!
                current = (context, take, failed ? nil : module.forProperty("exports"), freeze.call(withArguments: [json]))
            }
            let (context, take, exports, sel) = current!
            guard let exports else {
                verdicts[name] = limiter.consumeTermination(in: context) ? .unknown(.timedOut) : .unknown(.threw)
                current = nil
                continue
            }
            guard JSLoader.functionNames(exports, in: context).contains(name) else {
                verdicts[name] = .unknown(.functionMissing)
                continue
            }
            _ = limiter.apply(limit: timeLimit, to: context)
            let result = exports.forProperty(name)!.call(withArguments: [sel!])!
            if take() != nil {
                // The message is the plugin's and may carry the selection: it is dropped.
                let stopped = limiter.consumeTermination(in: context)
                verdicts[name] = stopped ? .unknown(.timedOut) : .unknown(.threw)
                if stopped { current = nil }
            } else if result.isBoolean {
                verdicts[name] = result.toBool() ? .yes : .no
            } else {
                verdicts[name] = .unknown(.notBoolean)
            }
        }
        return verdicts
    }
}
