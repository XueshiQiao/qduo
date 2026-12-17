import XCTest
import PluginTestSupport
import PluginModel
import PluginProtocol
import Conditions
@testable import PluginSupervisor

final class ConditionHostClientTests: XCTestCase {

    var clock: ManualClock!
    var launcher: FakeLauncher!
    var memory: FakeMemory!
    var client: ConditionHostClient!
    var logs: [String] = []
    let a = PluginID(unchecked: "com.example.a")
    let sel = ConditionSelection(text: "QDUO-1", length: 6, lines: 1, lang: "en", scripts: [.latin], appBundleID: nil, hasLink: false)

    override func setUp() {
        clock = ManualClock(); launcher = FakeLauncher(); memory = FakeMemory(); logs = []
        client = ConditionHostClient(launcher: launcher, clock: clock, scheduler: clock, memory: memory,
                                     launch: LaunchSpec(executable: "/App/QDuoConditionHost", arguments: [], environment: [:], workingDirectory: "/"),
                                     log: { [unowned self] in self.logs.append($0) })
    }

    var host: FakeProcess { launcher.last }

    /// Starts the host and answers a load for plugin `a`.
    func ready(functions: [String] = ["f", "g"]) {
        client.start()
        var loaded: Result<[String], RPCError>?
        client.load(a, source: "module.exports = {}") { loaded = $0 }
        let (id, _) = host.requests(Method.conditionsLoad)[0]
        host.say(.response(id: id, result: ConditionMessages.loadResult(functions: functions)))
        XCTAssertEqual(try loaded?.get(), functions)
        XCTAssertEqual(client.state, .ready)
    }

    func evaluate(_ fns: [String], limit: TimeInterval = 0.01, deadline: TimeInterval? = nil) -> (() -> [String: Tri]?) {
        var out: [String: Tri]?
        client.evaluate(a, functions: fns, selection: sel, timeLimit: limit, deadline: deadline ?? clock.now + 1) { out = $0 }
        return { out }
    }

    func answerLastEvaluate(_ verdicts: [String: ConditionMessages.Verdict]) {
        let (id, _) = host.requests(Method.conditionsEvaluate).last!
        host.say(.response(id: id, result: ConditionMessages.evaluateResult(verdicts)))
    }

    func testStartsDisclaimed() {
        client.start()
        XCTAssertEqual(launcher.specs.first?.disclaimResponsibility, true)
        XCTAssertEqual(client.state, .starting)
    }

    func testEvaluatesInOneRequest() throws {
        ready()
        let result = evaluate(["f", "g"])
        let (_, params) = host.requests(Method.conditionsEvaluate)[0]
        let p = try ConditionMessages.parseEvaluateParams(params).get()
        XCTAssertEqual(Set(p.functions), ["f", "g"])
        XCTAssertEqual(p.selection, sel.json)
        answerLastEvaluate(["f": .yes, "g": .unknown(.threw)])
        XCTAssertEqual(result(), ["f": .yes, "g": .unknown(.threw)])
    }

    func testNotReadyAnswersAtOnce() {
        let result = evaluate(["f"])
        XCTAssertEqual(result(), ["f": .unknown(.hostUnavailable)])
        XCTAssertTrue(launcher.processes.isEmpty || launcher.last.requests(Method.conditionsEvaluate).isEmpty)
    }

    func testMissingVerdictsAreUnknown() {
        ready()
        let result = evaluate(["f", "g"])
        answerLastEvaluate(["f": .no])
        XCTAssertEqual(result(), ["f": .no, "g": .unknown(.hostUnavailable)])
    }

    func testOneAtATime() {
        ready()
        let first = evaluate(["f"])
        let second = evaluate(["g"])
        XCTAssertEqual(host.requests(Method.conditionsEvaluate).count, 1, "the second waits")
        answerLastEvaluate(["f": .yes])
        XCTAssertEqual(first(), ["f": .yes])
        XCTAssertEqual(host.requests(Method.conditionsEvaluate).count, 2)
        answerLastEvaluate(["g": .no])
        XCTAssertEqual(second(), ["g": .no])
    }

    func testQueuedRequestPastItsDeadlineIsNeverSent() {
        ready()
        let first = evaluate(["f"], deadline: clock.now + 1)
        let second = evaluate(["g"], deadline: clock.now + 0.02)
        clock.advance(by: 0.03)                          // the popup gave up on the second
        answerLastEvaluate(["f": .yes])
        XCTAssertEqual(first(), ["f": .yes])
        XCTAssertEqual(second(), ["g": .unknown(.timedOut)])
        XCTAssertEqual(host.requests(Method.conditionsEvaluate).count, 1, "the selection was not sent again for nothing")
    }

    func testProcessLimitKillsRestartsAndBlames() {
        ready()
        let result = evaluate(["f", "g"], limit: 0.01)
        clock.advance(by: 0.01 * 2 + ConditionHostClient.processMargin)
        XCTAssertEqual(result(), ["f": .unknown(.timedOut), "g": .unknown(.timedOut)])
        XCTAssertFalse(host.signals.isEmpty, "the stuck process is ended")
        host.exit(.signaled(signal: 9))
        XCTAssertFalse(client.health.isDisabled(a, at: clock.now))
    }

    func testThreeKillsSwitchThePluginOff() {
        ready()
        for _ in 0..<PluginLimits.conditionKillLimit {
            _ = evaluate(["f"])
            clock.advance(by: 1)
            host.exit(.signaled(signal: 9))
            clock.advance(by: 60)                       // restart (with backoff) and reload
            if let (id, _) = host.requests(Method.conditionsLoad).last {
                host.say(.response(id: id, result: ConditionMessages.loadResult(functions: ["f"])))
            }
        }
        XCTAssertTrue(client.health.isDisabled(a, at: clock.now))
        let before = launcher.processes.count
        let result = evaluate(["f"])
        XCTAssertEqual(result(), ["f": .unknown(.disabled)])
        XCTAssertEqual(launcher.processes.count, before)
        client.resetHealth(a)
        XCTAssertFalse(client.health.isDisabled(a, at: clock.now))
    }

    func testCrashRestartsWithBackoffAndReloads() {
        ready()
        host.exit(.signaled(signal: 11))
        guard case .restartingAfter(let delay) = client.state else { return XCTFail("\(client.state)") }
        XCTAssertEqual(delay, 1)
        let result = evaluate(["f"])
        XCTAssertEqual(result(), ["f": .unknown(.hostUnavailable)], "never waits for a restart")
        clock.advance(by: 1)
        XCTAssertEqual(launcher.processes.count, 2)
        XCTAssertEqual(host.requests(Method.conditionsLoad).count, 1, "sources are loaded again")
        host.exit(.signaled(signal: 11))
        guard case .restartingAfter(let second) = client.state else { return XCTFail() }
        XCTAssertEqual(second, 2)
    }

    func testMemoryLimit() {
        ready()
        memory.footprints[host.pid] = PluginLimits.conditionHostMemoryLimit + 1
        clock.advance(by: PluginLimits.memoryCheckInterval)
        XCTAssertFalse(host.signals.isEmpty)
    }

    func testLoadErrorIsReported() {
        client.start()
        var loaded: Result<[String], RPCError>?
        client.load(a, source: "module.exports = {") { loaded = $0 }
        let (id, _) = host.requests(Method.conditionsLoad)[0]
        host.say(.error(id: id, RPCError(code: -32603, message: "SyntaxError")))
        XCTAssertEqual(loaded?.failure?.message, "SyntaxError")
    }

    func testUnloadAndStop() {
        ready()
        client.unload(a)
        XCTAssertEqual(host.notifications(ConditionMessages.unload).count, 1)
        var stopped = false
        client.stop { stopped = true }
        host.exit()
        XCTAssertTrue(stopped)
        XCTAssertEqual(client.state, .notRunning)
    }
}

extension Result {
    var failure: Failure? {
        if case .failure(let f) = self { return f }
        return nil
    }
}
