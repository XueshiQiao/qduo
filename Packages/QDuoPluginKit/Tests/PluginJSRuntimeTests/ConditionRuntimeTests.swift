import XCTest
import JavaScriptCore
import PluginModel
import PluginProtocol
@testable import PluginJSRuntime

final class ConditionRuntimeTests: XCTestCase {

    let transport = FakeTransport()
    let a = PluginID(unchecked: "com.example.a")
    let b = PluginID(unchecked: "com.example.b")
    var nextID = 1

    func realLimiter() -> ExecutionLimiter {
        // Tests that need a REAL stop call realLimiterOrSkip(); the rest only need
        // the limiter to exist.
        SPIExecutionLimiter(lookup: { dlsym(UnsafeMutableRawPointer(bitPattern: -2), $0) })
    }

    func load(_ rt: ConditionHostRuntime, _ plugin: PluginID, _ source: String) -> JSONValue? {
        let id = RPCID.number(nextID); nextID += 1
        rt.receive(.request(id: id, method: Method.conditionsLoad, params: ConditionMessages.loadParams(plugin: plugin, source: source)))
        return transport.result(for: id) ?? transport.error(for: id).map { .string("error: \($0.message)") }
    }

    static let defaultSel: JSONValue = ["text": "QDUO-1", "length": 6, "lines": 1, "scripts": ["latin"], "hasLink": false]

    func evaluateAll(_ rt: ConditionHostRuntime, _ plugin: PluginID, _ fns: [String],
                     _ sel: JSONValue = defaultSel) -> [String: ConditionMessages.Verdict]? {
        let id = RPCID.number(nextID); nextID += 1
        rt.receive(.request(id: id, method: Method.conditionsEvaluate,
                            params: ConditionMessages.evaluateParams(plugin: plugin, functions: fns, selection: sel, timeLimit: 0.01)))
        return transport.result(for: id).flatMap(ConditionMessages.parseEvaluateResult)
    }

    func evaluate(_ rt: ConditionHostRuntime, _ plugin: PluginID, _ fn: String,
                  _ sel: JSONValue = defaultSel) -> ConditionMessages.Verdict? {
        evaluateAll(rt, plugin, [fn], sel)?[fn]
    }

    func testLoadListsFunctions() {
        let rt = ConditionHostRuntime(transport: transport, limiter: realLimiter())
        XCTAssertEqual(load(rt, a, "module.exports = { isIssue: s => true, other: s => false, notAFunction: 3 }"),
                       ConditionMessages.loadResult(functions: ["isIssue", "other"]))
    }

    func testSeveralFunctionsInOneRequest() {
        let rt = ConditionHostRuntime(transport: transport, limiter: realLimiter())
        _ = load(rt, a, "module.exports = { y: s => true, n: s => false }")
        XCTAssertEqual(evaluateAll(rt, a, ["y", "n", "missing"]), ["y": .yes, "n": .no, "missing": .unknown(.functionMissing)])
    }

    func testPrototypeNamesAreNotFunctions() {
        let rt = ConditionHostRuntime(transport: transport, limiter: realLimiter())
        _ = load(rt, a, "module.exports = { y: s => true }")
        XCTAssertEqual(evaluate(rt, a, "toString"), .unknown(.functionMissing))
        XCTAssertEqual(evaluate(rt, a, "constructor"), .unknown(.functionMissing))
    }

    func testLoadSyntaxError() {
        let rt = ConditionHostRuntime(transport: transport, limiter: realLimiter())
        XCTAssertEqual(load(rt, a, "module.exports = {")?.stringValue?.hasPrefix("error:"), true)
    }

    func testLoadTooLarge() {
        let rt = ConditionHostRuntime(transport: transport, limiter: realLimiter())
        let big = "module.exports = {}; //" + String(repeating: "x", count: PluginLimits.maxConditionsFileBytes)
        XCTAssertEqual(load(rt, a, big)?.stringValue?.hasPrefix("error:"), true)
    }

    func testVerdicts() {
        let rt = ConditionHostRuntime(transport: transport, limiter: realLimiter())
        _ = load(rt, a, """
        module.exports = {
          yes: s => /^[A-Z]+-\\d+$/.test(s.text), no: s => s.length > 100,
          str: s => 'true', boom: s => { throw new Error(s.text) }
        }
        """)
        XCTAssertEqual(evaluate(rt, a, "yes"), .yes)
        XCTAssertEqual(evaluate(rt, a, "no"), .no)
        XCTAssertEqual(evaluate(rt, a, "str"), .unknown(.notBoolean))
        XCTAssertEqual(evaluate(rt, a, "boom"), .unknown(.threw))
        XCTAssertEqual(evaluate(rt, a, "missing"), .unknown(.functionMissing))
        XCTAssertEqual(evaluate(rt, b, "yes"), .unknown(.functionMissing))   // b never loaded
    }

    /// The selected text a function throws with must not leave the process.
    func testExceptionMessagesStayInside() {
        let rt = ConditionHostRuntime(transport: transport, limiter: realLimiter())
        _ = load(rt, a, "module.exports = { boom: s => { throw new Error('LEAK:' + s.text) } }")
        _ = evaluate(rt, a, "boom", ["text": "secret selection", "length": 16, "lines": 1, "scripts": [], "hasLink": false])
        let everything = transport.sent.map { String(decoding: $0.encodedLine(), as: UTF8.self) }.joined()
        XCTAssertFalse(everything.contains("secret selection"))
        XCTAssertFalse(everything.contains("LEAK"))
    }

    func testNoMemoryBetweenEvaluations() {
        let rt = ConditionHostRuntime(transport: transport, limiter: realLimiter())
        _ = load(rt, a, """
        var seen = 0
        module.exports = { first: s => { seen++; globalThis.kept = s.text; return seen === 1 && typeof globalThis.previous === 'undefined' },
                           remember: s => { globalThis.previous = s.text; return true } }
        """)
        XCTAssertEqual(evaluate(rt, a, "remember"), .yes)
        XCTAssertEqual(evaluate(rt, a, "first"), .yes)
        XCTAssertEqual(evaluate(rt, a, "first"), .yes, "a fresh context every time: the counter starts over")
    }

    func testPluginsCannotSeeEachOther() {
        let rt = ConditionHostRuntime(transport: transport, limiter: realLimiter())
        _ = load(rt, a, "globalThis.fromA = 1; module.exports = { f: s => true }")
        _ = load(rt, b, "module.exports = { seesA: s => typeof globalThis.fromA !== 'undefined' }")
        XCTAssertEqual(evaluate(rt, b, "seesA"), .no)
    }

    func testNoCapabilities() {
        let rt = ConditionHostRuntime(transport: transport, limiter: realLimiter())
        _ = load(rt, a, """
        module.exports = { bare: s => [typeof fetch, typeof setTimeout, typeof console, typeof qduo,
                                        typeof WebAssembly, typeof XMLHttpRequest].every(t => t === 'undefined') }
        """)
        XCTAssertEqual(evaluate(rt, a, "bare"), .yes)
    }

    func testSelectionIsReadOnly() {
        let rt = ConditionHostRuntime(transport: transport, limiter: realLimiter())
        _ = load(rt, a, "module.exports = { tamper: s => { try { s.text = 'x' } catch (e) {} ; return s.text === 'QDUO-1' && Object.isFrozen(s) } }")
        XCTAssertEqual(evaluate(rt, a, "tamper"), .yes)
    }

    func testInfiniteLoopTimesOutAndTheNextEvaluationWorks() throws {
        let rt = ConditionHostRuntime(transport: transport, limiter: try realLimiterOrSkip())
        _ = load(rt, a, "module.exports = { spin: s => { while (true) {} }, ok: s => true }")
        let start = Date()
        XCTAssertEqual(evaluate(rt, a, "spin"), .unknown(.timedOut))
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
        XCTAssertEqual(evaluate(rt, a, "ok"), .yes)
    }

    func testTimeoutIsToldApartFromAThrow() {
        let limiter = FakeLimiter()
        let rt = ConditionHostRuntime(transport: transport, limiter: limiter)
        _ = load(rt, a, "module.exports = { boom: s => { throw new Error('x') } }")
        limiter.terminated = true                       // as if the limit had stopped it
        XCTAssertEqual(evaluate(rt, a, "boom"), .unknown(.timedOut))
        XCTAssertEqual(evaluate(rt, a, "boom"), .unknown(.threw))
    }

    func testLimiterIsAppliedWithTheRequestedLimit() {
        let limiter = FakeLimiter()
        let rt = ConditionHostRuntime(transport: transport, limiter: limiter)
        _ = load(rt, a, "module.exports = { f: s => true }")
        _ = evaluate(rt, a, "f")
        XCTAssertEqual(limiter.applied.last, 0.01)
    }

    func testUnloadAndShutdown() {
        let rt = ConditionHostRuntime(transport: transport, limiter: realLimiter())
        _ = load(rt, a, "module.exports = { f: s => true }")
        rt.receive(.notification(method: ConditionMessages.unload, params: ["plugin": "com.example.a"]))
        XCTAssertEqual(evaluate(rt, a, "f"), .unknown(.functionMissing))
        rt.receive(.request(id: .number(99), method: Method.shutdown, params: nil))
        XCTAssertTrue(rt.isFinished)
    }

    func testBadRequests() {
        let rt = ConditionHostRuntime(transport: transport, limiter: realLimiter())
        rt.receive(.request(id: .number(1), method: Method.conditionsEvaluate, params: ["plugin": "x"]))
        XCTAssertEqual(transport.error(for: .number(1))?.code, -32602)
        rt.receive(.request(id: .number(2), method: "action.run", params: [:]))
        XCTAssertEqual(transport.error(for: .number(2))?.code, -32601)
    }

    func testMessageShapesRoundTrip() throws {
        for v: ConditionMessages.Verdict in [.yes, .no, .unknown(.timedOut), .unknown(.threw),
                                             .unknown(.notBoolean), .unknown(.functionMissing)] {
            XCTAssertEqual(ConditionMessages.parseVerdict(ConditionMessages.verdictJSON(v)), v)
        }
        XCTAssertNil(ConditionMessages.parseVerdict(["result": "maybe"]))
        XCTAssertNil(ConditionMessages.parseVerdict(["result": "unknown", "reason": "aliens"]))
        let all: [String: ConditionMessages.Verdict] = ["a": .yes, "b": .unknown(.threw)]
        XCTAssertEqual(ConditionMessages.parseEvaluateResult(ConditionMessages.evaluateResult(all)), all)
        XCTAssertEqual(ConditionMessages.parseEvaluateResult(["results": ["a": ["result": "yes"], "b": ["result": "??"]]]), ["a": .yes])
        XCTAssertNil(ConditionMessages.parseEvaluateResult("x"))
        XCTAssertEqual(ConditionMessages.parseLoadResult(ConditionMessages.loadResult(functions: ["f"])), ["f"])
        XCTAssertNil(ConditionMessages.parseLoadResult([:]))
        let (p, src) = try ConditionMessages.parseLoadParams(ConditionMessages.loadParams(plugin: a, source: "s")).get()
        XCTAssertEqual(p, a); XCTAssertEqual(src, "s")
        let e = try ConditionMessages.parseEvaluateParams(ConditionMessages.evaluateParams(plugin: a, functions: ["f"], selection: ["text": "t"], timeLimit: 0.01)).get()
        XCTAssertEqual(e.functions, ["f"]); XCTAssertEqual(e.timeLimit, 0.01)
        XCTAssertEqual(ConditionMessages.parseEvaluateParams(["plugin": "Bad ID"]).failure?.code, -32602)
    }
}

final class JSExportInspectorTests: XCTestCase {

    let limiter = FakeLimiter()

    func testListsExports() {
        let r = JSExportInspector.inspect(source: """
        module.exports = { actions: { a: () => 1, b: () => 2, c: 3 }, services: { translators: { t: () => 3 } } }
        """, path: "main.js", limiter: limiter)
        XCTAssertEqual(Set(r.actions), ["a", "b"])
        XCTAssertEqual(r.translators, ["t"])
        XCTAssertEqual(r.issues, [])
    }

    func testModuleSyntax() {
        let r = JSExportInspector.inspect(source: "export default {}", path: "main.js", limiter: limiter)
        XCTAssertEqual(r.issues.map(\.code), [.moduleSyntax])
        XCTAssertEqual(r.issues.first?.path, "main.js")
    }

    func testTopLevelFetchAndTimersAreWarned() {
        let r = JSExportInspector.inspect(source: """
        fetch('https://a.com'); setTimeout(() => {}, 1)
        module.exports = { actions: { a: () => 1 } }
        """, path: "main.js", limiter: limiter)
        XCTAssertEqual(r.issues.map(\.code), [.topLevelCapabilityUse])
        XCTAssertEqual(r.issues.first?.severity, .warning)
        XCTAssertEqual(r.actions, ["a"])
    }

    func testSyntaxAndRuntimeErrors() {
        XCTAssertEqual(JSExportInspector.inspect(source: "module.exports = {", path: "main.js", limiter: limiter).issues.first?.severity, .error)
        XCTAssertEqual(JSExportInspector.inspect(source: "null.x", path: "main.js", limiter: limiter).issues.first?.severity, .error)
    }

    func testInspectionCannotReachAnything() {
        // Even a hostile main.js runs with no capabilities during inspection.
        let r = JSExportInspector.inspect(source: """
        const ok = typeof qduo === 'undefined'
        module.exports = { actions: ok ? { safe: () => 1 } : { unsafe: () => 1 } }
        """, path: "main.js", limiter: limiter)
        XCTAssertEqual(r.actions, ["safe"])
    }

    func testConditionFunctions() {
        let (names, issues) = JSExportInspector.conditionFunctions(source: "module.exports = { a: s => true, b: 1 }", path: "conditions.js", limiter: limiter)
        XCTAssertEqual(names, ["a"])
        XCTAssertEqual(issues, [])
        XCTAssertEqual(JSExportInspector.conditionFunctions(source: "export const a = 1", path: "conditions.js", limiter: limiter).issues.map(\.code), [.moduleSyntax])
        let async = JSExportInspector.conditionFunctions(source: "module.exports = { a: async s => true }", path: "conditions.js", limiter: limiter)
        XCTAssertEqual(async.issues.map(\.code), [.asyncCondition])
        XCTAssertEqual(async.issues.first?.severity, .warning)
    }

    func testTopLevelInfiniteLoopIsStopped() throws {
        let start = Date()
        let r = JSExportInspector.inspect(source: "while (true) {}", path: "main.js", limiter: try realLimiterOrSkip(), timeLimit: 0.05)
        XCTAssertEqual(r.issues.first?.severity, .error)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
    }
}


extension Result {
    var failure: Failure? {
        if case .failure(let f) = self { return f }
        return nil
    }
}
