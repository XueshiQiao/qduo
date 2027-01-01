import XCTest
import PluginTestSupport
import PluginModel
import PluginProtocol
import Conditions
@testable import PluginSupervisor

/// Boundaries found while implementing step 3, block 4 (the scheduler).
final class SupervisorEdgeCaseTests: XCTestCase {

    var clock: ManualClock!
    var launcher: FakeLauncher!
    var memory: FakeMemory!
    var services: FakeServices!
    var delegate: FakeDelegate!
    var supervisor: PluginSupervisor!
    var outcomes: [CallID: CallOutcome] = [:]
    let pid = PluginID(unchecked: "com.example.p")

    override func setUp() {
        clock = ManualClock(); launcher = FakeLauncher(); memory = FakeMemory()
        services = FakeServices(); delegate = FakeDelegate(); outcomes = [:]
        makeSupervisor(scheduler: clock)
    }

    func makeSupervisor(scheduler: Scheduler) {
        supervisor = PluginSupervisor(launcher: launcher, clock: clock, scheduler: scheduler, memory: memory,
                                      services: services, delegate: delegate,
                                      configuration: SupervisorConfiguration(qduoVersion: "26.12.40", locale: "en", ownURLSchemes: ["qduo"]))
    }

    func register(_ manifest: PluginManifest = testManifest(), grants: Permissions = .none) {
        supervisor.register(RegisteredPlugin(manifest: manifest, grants: grants,
                                             launch: LaunchSpec(executable: "/h", arguments: [], environment: [:], workingDirectory: "/"),
                                             source: "x", preferences: [:], isJSHost: true))
    }

    @discardableResult
    func invoke(_ action: String = "go") -> CallID {
        final class Box { var id: CallID?; var early: CallOutcome? }
        let box = Box()
        let call = supervisor.runAction(pid, action: action, context: PluginContext(text: "t", trigger: .selection, locale: "en"),
                                        data: nil) { [unowned self] outcome in
            if let id = box.id { self.outcomes[id] = outcome } else { box.early = outcome }
        }
        box.id = call
        if let early = box.early { outcomes[call] = early }
        return call
    }

    func started(grants: Permissions = .none) -> (FakeProcess, RPCID, CallID) {
        register(grants: grants)
        let call = invoke()
        launcher.last.answerInitialize()
        let (id, _) = launcher.last.lastRun()!
        return (launcher.last, id, call)
    }

    func errorReply(_ p: FakeProcess, for id: RPCID) -> RPCError? {
        for m in p.messages { if case .error(id, let e) = m { return e } }
        return nil
    }

    func resultReply(_ p: FakeProcess, for id: RPCID) -> JSONValue? {
        for m in p.messages { if case .response(id, let r) = m { return r } }
        return nil
    }

    func testUnknownPluginIsNotDisabled() {
        XCTAssertFalse(supervisor.isDisabled(PluginID(unchecked: "no.such")))
        XCTAssertEqual(supervisor.runningCalls(PluginID(unchecked: "no.such")), [])
        supervisor.unregister(PluginID(unchecked: "no.such"))
        supervisor.updatePreferences(PluginID(unchecked: "no.such"), [:])
    }

    func testUnknownTranslator() {
        register()
        var outcome: CallOutcome?
        supervisor.translate(pid, translator: "nope", text: "x", from: nil, to: "en") { outcome = $0 }
        XCTAssertEqual(outcome, .failed(.notExported("nope")))
        var other: CallOutcome?
        supervisor.translate(PluginID(unchecked: "no.such"), translator: "t", text: "x", from: nil, to: "en") { other = $0 }
        XCTAssertEqual(other, .failed(.pluginNotRegistered))
    }

    func testTranslatorNotExportedByTheCode() {
        register(testManifest(actions: [], translators: [["id": "deepl", "title": "D", "languages": ["en"]]]))
        var outcome: CallOutcome?
        supervisor.translate(pid, translator: "deepl", text: "x", from: nil, to: "en") { outcome = $0 }
        launcher.last.answerInitialize(actions: [], translators: [])
        XCTAssertEqual(outcome, .failed(.notExported("deepl")))
    }

    /// Cancelled while the process is still starting: never sent, and the process
    /// can go idle afterwards.
    func testCancelBeforeTheCallIsSent() {
        register()
        let c = invoke()
        supervisor.cancel(c)
        XCTAssertEqual(outcomes[c], .failed(.cancelled))
        launcher.last.answerInitialize()
        XCTAssertTrue(launcher.last.requests(Method.actionRun).isEmpty)
        XCTAssertTrue(launcher.last.notifications(Method.callCancel).isEmpty)
        clock.advance(by: PluginLimits.idleExit)
        XCTAssertEqual(launcher.last.requests(Method.shutdown).count, 1)
    }

    func testStopAllWithSeveralCalls() {
        let (p, _, first) = started()
        let second = invoke()
        var done = false
        supervisor.stopAll { done = true }
        XCTAssertEqual(outcomes[first], .failed(.pluginRemoved))
        XCTAssertEqual(outcomes[second], .failed(.pluginRemoved))
        p.exit()
        XCTAssertTrue(done)
    }

    func testFinalPanelAlreadyShown() {
        let (p, id, c) = started()
        p.say(.notification(method: "ui.set", params: ["call": .string(c.rawValue), "markdown": "done"]))
        p.say(.response(id: id, result: ["type": "keep"]))
        XCTAssertEqual(outcomes[c], .finished(.keep, panel: PanelSnapshot(markdown: "done", truncated: false)))
    }

    func testCancelAnswersEveryWaitingRequest() {
        let (p, _, c) = started(grants: Permissions(ai: true))
        p.say(.request(id: .number(10), method: "ui.input", params: ["call": .string(c.rawValue)]))
        p.say(.request(id: .number(11), method: "ai.complete", params: ["call": .string(c.rawValue), "text": "x"]))
        supervisor.cancel(c)
        XCTAssertEqual(errorReply(p, for: .number(10))?.code, PluginErrorCode.userCancelled.rawValue)
        XCTAssertEqual(errorReply(p, for: .number(11))?.code, PluginErrorCode.userCancelled.rawValue)
    }

    func testInputAnswer() {
        let (p, _, c) = started()
        p.say(.request(id: .number(10), method: "ui.input", params: ["call": .string(c.rawValue)]))
        services.inputReplies[0](.success(InputAnswer(text: "more detail")))
        XCTAssertEqual(resultReply(p, for: .number(10)), "more detail")
        services.inputReplies[0](.success(InputAnswer(text: "again")))
        XCTAssertEqual(p.responses().count, 1, "a second answer is dropped")
    }

    func testChooseRefusedByThePanel() {
        let (p, _, c) = started()
        p.say(.request(id: .number(10), method: "ui.choose", params: ["call": .string(c.rawValue), "items": [["title": "a", "value": 1]]]))
        services.chooseReplies[0](.failure(RPCError(.interfaceClosed, "closed")))
        XCTAssertEqual(errorReply(p, for: .number(10))?.code, PluginErrorCode.interfaceClosed.rawValue)
    }

    func testAIStreamRepeatsAndRewrites() throws {
        let (p, _, c) = started(grants: Permissions(ai: true))
        p.say(.request(id: .number(9), method: "ai.stream", params: ["call": .string(c.rawValue), "text": "hi"]))
        services.aiCumulative[0]("Hel")
        services.aiCumulative[0]("Hel")                  // nothing new: no delta
        services.aiCumulative[0]("Bye")                  // rewritten
        let deltas = try p.notifications(Method.aiDelta).map { try AIDelta.parse($0).get() }
        XCTAssertEqual(deltas, [AIDelta(request: .number(9), text: "Hel"), AIDelta(request: .number(9), text: "Bye", reset: true)])
        services.aiReplies[0](.failure(RPCError(code: -32603, message: "provider down")))
        XCTAssertEqual(errorReply(p, for: .number(9))?.message, "provider down")
        services.aiCumulative[0]("late")                 // after the answer: dropped
        XCTAssertEqual(p.notifications(Method.aiDelta).count, 2)
    }

    func testAICompleteIgnoresPartialText() {
        let (p, _, c) = started(grants: Permissions(ai: true))
        p.say(.request(id: .number(9), method: "ai.complete", params: ["call": .string(c.rawValue), "text": "hi"]))
        services.aiCumulative[0]("partial")
        XCTAssertTrue(p.notifications(Method.aiDelta).isEmpty)
    }

    func testStorageGetOfAMissingKey() {
        let (p, _, _) = started()
        p.say(.request(id: .number(1), method: "storage.get", params: ["key": "missing"]))
        XCTAssertEqual(resultReply(p, for: .number(1)), .null)
    }

    func testStorageWaitsForItsSizes() {
        final class SlowStorage: PluginStorage {
            var sizesReply: (([String: Int]) -> Void)?
            var values: [String: JSONValue] = [:]
            func get(_ key: String, reply: @escaping (Result<JSONValue?, RPCError>) -> Void) { reply(.success(values[key])) }
            func set(_ key: String, _ value: JSONValue, reply: @escaping (Result<Void, RPCError>) -> Void) { values[key] = value; reply(.success(())) }
            func delete(_ key: String, reply: @escaping (Result<Void, RPCError>) -> Void) { reply(.success(())) }
            func keys(reply: @escaping (Result<[String], RPCError>) -> Void) { reply(.success([])) }
            func storedSizes(reply: @escaping ([String: Int]) -> Void) { sizesReply = reply }
        }
        final class Services: HostServicesProxy {
            let slow = SlowStorage()
            override func storage(_ plugin: PluginID) -> PluginStorage { slow }
        }
        let s = Services(services)
        supervisor = PluginSupervisor(launcher: launcher, clock: clock, scheduler: clock, memory: memory, services: s,
                                      delegate: delegate, configuration: SupervisorConfiguration(qduoVersion: "1", locale: "en", ownURLSchemes: []))
        let (p, _, _) = started()
        p.say(.request(id: .number(1), method: "storage.set", params: ["key": "k", "value": 1]))
        p.say(.request(id: .number(2), method: "storage.get", params: ["key": "k"]))
        XCTAssertTrue(p.responses().isEmpty, "waiting for the sizes on disk")
        s.slow.sizesReply?(["old": 10])
        XCTAssertEqual(resultReply(p, for: .number(1)), .null)
        XCTAssertEqual(resultReply(p, for: .number(2)), 1)
    }

    func testStorageAfterTheExitIsDropped() {
        let (p, _, _) = started()
        p.exit()
        p.say(.request(id: .number(1), method: "storage.keys", params: nil))
        XCTAssertTrue(p.responses().isEmpty)
    }

    func testStderrWithoutAFinalNewline() {
        let (p, _, c) = started()
        p.stderr("Traceback\nValueError: half a line")
        p.exit(.exited(code: 1))
        guard case .failed(.processExited(_, let tail)) = outcomes[c] else { return XCTFail() }
        XCTAssertTrue(tail.hasSuffix("ValueError: half a line"))
    }

    func testCleanExitWithoutBeingAskedIsNotACrash() {
        register()
        for _ in 0..<4 {
            invoke()
            launcher.last.answerInitialize()
            launcher.last.exit(.exited(code: 0))
        }
        XCTAssertFalse(supervisor.isDisabled(pid))
    }

    func testInitializeReplyThatIsNotAResult() {
        register()
        let c = invoke()
        let (id, _) = launcher.last.requests(Method.initialize)[0]
        launcher.last.say(.response(id: id, result: "hello"))
        guard case .failed(.couldNotStart(.initializeFailed)) = outcomes[c] else { return XCTFail() }
    }

    func testLoadWarningsAreLogged() {
        register()
        invoke()
        let (id, _) = launcher.last.requests(Method.initialize)[0]
        launcher.last.say(.response(id: id, result: InitializeResult(apiVersion: 1, actions: ["go"], translators: [],
                                                                     loadWarnings: ["fetch at load time"]).json))
        XCTAssertTrue(delegate.logs.contains { $0.1 == .warn && $0.2 == "fetch at load time" })
    }

    func testErrorWithoutAnIDIsAProblem() {
        let (p, _, _) = started()
        p.say(.error(id: nil, RPCError(code: -32700, message: "I could not parse that")))
        XCTAssertEqual(delegate.problems.count, 1)
    }

    func testMalformedNotificationIsAProblem() {
        let (p, _, _) = started()
        p.say(.notification(method: "ui.append", params: ["text": "no call"]))
        XCTAssertEqual(delegate.problems.count, 1)
    }

    func testPreferencesAreNotSentToAStoppingProcess() {
        let (p, id, _) = started()
        p.say(.response(id: id, result: nil))
        clock.advance(by: PluginLimits.idleExit)
        supervisor.updatePreferences(pid, ["a": 1])
        XCTAssertTrue(p.notifications(Method.preferencesChanged).isEmpty)
    }

    func testPanelRenderReportForAnEndedCallIsIgnored() {
        let (p, id, c) = started()
        p.say(.response(id: id, result: nil))
        supervisor.panelDidRender(c, duration: 0.1)
        supervisor.panelDidRender(CallID("never"), duration: 0.1)
    }

    func testRepeatedRegistrationWithoutAProcess() {
        register()
        register()
        XCTAssertEqual(supervisor.processState(pid), .notRunning)
    }

    func testMemoryCheckAfterTheProcessIsGone() {
        let (p, _, _) = started()
        memory.footprints[p.pid] = nil
        clock.advance(by: PluginLimits.memoryCheckInterval)
        XCTAssertTrue(p.signals.isEmpty, "gone is handled by the exit event")
    }

    /// A timer that fires a moment early must check again, not end the call.
    func testATimerFiringEarlyChecksAgain() {
        final class EarlyOnce: Scheduler {
            let clock: ManualClock
            var early = true
            init(_ clock: ManualClock) { self.clock = clock }
            func schedule(after delay: TimeInterval, _ work: @escaping () -> Void) -> Cancellable {
                let shift = early && delay > 30 ? 1.0 : 0     // only the 60 s work timer
                if shift > 0 { early = false }
                return clock.schedule(after: delay - shift, work)
            }
        }
        makeSupervisor(scheduler: EarlyOnce(clock))
        let (_, _, c) = started()
        clock.advance(by: 59.5)
        XCTAssertNil(outcomes[c])
        clock.advance(by: 0.5)
        XCTAssertEqual(outcomes[c], .failed(.timedOut(.workTimeUsedUp)))
    }

    func testPausedPastTheBudgetExpiresAtOnce() {
        var state = CallState(id: CallID("c"), kind: .action(id: "go"), longRunning: true, startedAt: 0, workBudget: 10,
                              contextPaths: [])
        state.beginWait(at: 15)                         // the message arrived after the budget was gone
        XCTAssertEqual(state.expiry(at: 15), .workTimeUsedUp)
        XCTAssertEqual(state.nextCheck(after: 15), 15)
        state.cancel(at: 16)
        XCTAssertEqual(state.phase, .cancelling(at: 16))
        state.cancel(at: 17)
        XCTAssertEqual(state.phase, .cancelling(at: 16), "the first cancel counts")
        state.beginWait(at: 17)
        XCTAssertEqual(state.phase, .cancelling(at: 16))
    }

    /// A finished long task gives its slot back; so does one that could not start.
    func testLongTaskSlotsAreReturned() {
        register(testManifest(actions: [["id": "go", "title": "Go", "longRunning": true]]))
        launcher.failNext = .disclaimUnavailable
        let failed = invoke()
        XCTAssertEqual(outcomes[failed], .failed(.couldNotStart(.launch(.disclaimUnavailable))))
        var calls: [CallID] = []
        for _ in 0..<PluginLimits.maxLongRunningTasks { calls.append(invoke()) }
        let p = launcher.last
        p.answerInitialize()
        let (id, _) = p.requests(Method.actionRun)[0]
        p.say(.response(id: id, result: nil))
        let another = invoke()
        XCTAssertNil(outcomes[another], "the finished task's slot is free again")
    }

    func testRegisteringOverAnIdleProcessStopsItAtOnce() {
        let (p, id, _) = started()
        p.say(.response(id: id, result: nil))
        register()
        XCTAssertEqual(p.requests(Method.shutdown).count, 1)
    }

    func testRevealAndSpeak() {
        register(grants: Permissions(context: [.paths]))
        var ctx = PluginContext(text: "t", trigger: .selection, locale: "en")
        ctx.paths = ["/u/a"]
        let c = supervisor.runAction(pid, action: "go", context: ctx, data: nil) { _ in }
        launcher.last.answerInitialize()
        let p = launcher.last
        p.say(.request(id: .number(1), method: "effect.revealInFinder", params: ["call": .string(c.rawValue), "path": "/u/a"]))
        p.say(.request(id: .number(2), method: "effect.speak", params: ["call": .string(c.rawValue), "text": "hi"]))
        XCTAssertEqual(services.effects.map(\.0), [.revealInFinder(path: "/u/a"), .speak("hi")])
    }

    func testStdoutClosingWhileStoppingIsExpected() {
        let (p, id, _) = started()
        p.say(.response(id: id, result: nil))
        clock.advance(by: PluginLimits.idleExit)
        p.events?.processClosedStdout()
        XCTAssertTrue(p.signals.isEmpty)
    }

    func testLateInitializeReplyIsIgnored() {
        register()
        let c = invoke()
        clock.advance(by: PluginLimits.initializeTimeout)
        XCTAssertEqual(outcomes[c], .failed(.couldNotStart(.initializeTimedOut)))
        launcher.last.answerInitialize()
        XCTAssertTrue(launcher.last.requests(Method.actionRun).isEmpty)
    }

    func testSecretArrivingAfterTheExitIsDropped() {
        let m = testManifest(preferences: [["id": "apiKey", "type": "secret", "title": "Key"]])
        register(m)
        let c = invoke()
        let p = launcher.last
        p.answerInitialize()
        services.holdSecrets = true
        services.secrets["apiKey"] = "value-1234"
        p.say(.request(id: .number(1), method: "secrets.get", params: ["call": .string(c.rawValue), "id": "apiKey"]))
        p.exit(.signaled(signal: 9))
        let before = p.written.count
        services.heldSecretReplies.forEach { $0() }
        XCTAssertEqual(p.written.count, before)
    }

    func testRejectedOpenURLs() {
        var c: CallState? = CallState(id: CallID("c"), kind: .action(id: "go"), longRunning: false, startedAt: 0,
                                      workBudget: 60, contextPaths: [])
        let gate = PermissionGate(grants: Permissions(openURLSchemes: ["https"]), ownURLSchemes: [], secretIDs: [])
        if case .deny(let e) = gate.check(.effectOpenURL(call: CallID("c"), url: "", inPreview: false), call: &c, anyCallActive: true) {
            XCTAssertEqual(e.code, -32602)
        } else { XCTFail() }
    }
}

/// Forwards to FakeServices; subclasses override one method.
class HostServicesProxy: HostServices {
    let inner: FakeServices
    init(_ inner: FakeServices) { self.inner = inner }
    func showPanel(_ call: CallID, _ snapshot: PanelSnapshot) { inner.showPanel(call, snapshot) }
    func showProgress(_ call: CallID, message: String?, fraction: Double?) { inner.showProgress(call, message: message, fraction: fraction) }
    func addButton(_ call: CallID, title: String, action: String, data: JSONValue?) { inner.addButton(call, title: title, action: action, data: data) }
    func notify(_ call: CallID, title: String, body: String?) { inner.notify(call, title: title, body: body) }
    func choose(_ call: CallID, title: String?, items: [ChooseItem], multiple: Bool,
                reply: @escaping (Result<[JSONValue], RPCError>) -> Void) {
        inner.choose(call, title: title, items: items, multiple: multiple, reply: reply)
    }
    func input(_ call: CallID, title: String?, placeholder: String?, multiline: Bool, menus: [InputMenu],
               reply: @escaping (Result<InputAnswer, RPCError>) -> Void) {
        inner.input(call, title: title, placeholder: placeholder, multiline: multiline, menus: menus, reply: reply)
    }
    func perform(_ effect: Effect, for call: CallID, reply: @escaping (Result<Void, RPCError>) -> Void) { inner.perform(effect, for: call, reply: reply) }
    func runAI(_ request: AIRequest, stream: Bool, for call: CallID, onCumulative: @escaping (String) -> Void,
               reply: @escaping (Result<AIAnswer, RPCError>) -> Void) -> Cancellable {
        inner.runAI(request, stream: stream, for: call, onCumulative: onCumulative, reply: reply)
    }
    func storage(_ plugin: PluginID) -> PluginStorage { inner.storage(plugin) }
    func secret(_ plugin: PluginID, id: String, reply: @escaping (Result<String?, RPCError>) -> Void) { inner.secret(plugin, id: id, reply: reply) }
}

final class ConditionHostClientEdgeCaseTests: XCTestCase {

    var clock: ManualClock!
    var launcher: FakeLauncher!
    var client: ConditionHostClient!
    var logs: [String] = []
    let a = PluginID(unchecked: "com.example.a")
    let b = PluginID(unchecked: "com.example.b")
    let sel = ConditionSelection(text: "x", length: 1, lines: 1, lang: nil, scripts: [], appBundleID: nil, hasLink: false)

    override func setUp() {
        clock = ManualClock(); launcher = FakeLauncher(); logs = []
        client = ConditionHostClient(launcher: launcher, clock: clock, scheduler: clock, memory: FakeMemory(),
                                     launch: LaunchSpec(executable: "/h", arguments: [], environment: [:], workingDirectory: "/"),
                                     log: { [unowned self] in self.logs.append($0) })
    }

    var host: FakeProcess { launcher.last }

    func ready() {
        client.start()
        client.load(a, source: "s") { _ in }
        let (id, _) = host.requests(Method.conditionsLoad)[0]
        host.say(.response(id: id, result: ConditionMessages.loadResult(functions: ["f"])))
    }

    func testLoadBeforeStartIsRefusedButRemembered() {
        var result: Result<[String], RPCError>?
        client.load(a, source: "s") { result = $0 }
        XCTAssertNotNil(result?.failure)
        client.load(b, source: "t") { _ in }
        client.start()
        XCTAssertEqual(host.requests(Method.conditionsLoad).count, 2, "both sources are loaded once it starts")
        client.start()
        XCTAssertEqual(launcher.processes.count, 1, "starting twice starts one process")
    }

    func testLaunchFailureRetriesWithBackoff() {
        launcher.failNext = .disclaimUnavailable
        client.start()
        XCTAssertEqual(client.state, .restartingAfter(1))
        clock.advance(by: 1)
        XCTAssertEqual(launcher.processes.count, 1)
        XCTAssertTrue(logs.contains { $0.contains("could not start") })
    }

    func testStderrIsLogged() {
        ready()
        host.stderr("warning: something")
        XCTAssertTrue(logs.contains { $0.contains("warning: something") })
    }

    func testStdoutClosedEndsTheHost() {
        ready()
        host.events?.processClosedStdout()
        XCTAssertEqual(host.signals, [.kill])
        host.exit(.signaled(signal: 9))
        host.events?.processClosedStdout()
        XCTAssertEqual(host.signals, [.kill])
    }

    func testOverlongLineEndsTheHost() {
        ready()
        host.events?.processWroteStdout(Data(repeating: 0x61, count: PluginLimits.maxMessageBytes + 1))
        XCTAssertEqual(host.signals, [.kill])
    }

    func testOddOutputIsLogged() {
        ready()
        host.sayRaw("not a message\n")
        host.say(.notification(method: "hello", params: nil))
        host.say(.error(id: nil, RPCError(code: 1, message: "m")))
        host.say(.response(id: .number(999), result: nil))
        XCTAssertEqual(logs.filter { $0.contains("condition host") }.count, 4)
    }

    func testLoadAnsweredWithSomethingElse() {
        client.start()
        var result: Result<[String], RPCError>?
        client.load(a, source: "s") { result = $0 }
        let (id, _) = host.requests(Method.conditionsLoad)[0]
        host.say(.response(id: id, result: "x"))
        XCTAssertNotNil(result?.failure)
    }

    func testCrashDuringAnEvaluation() {
        ready()
        var out: [String: Tri]?
        client.evaluate(a, functions: ["f"], selection: sel, timeLimit: 0.01, deadline: clock.now + 1) { out = $0 }
        var queued: [String: Tri]?
        client.evaluate(a, functions: ["g"], selection: sel, timeLimit: 0.01, deadline: clock.now + 1) { queued = $0 }
        var load: Result<[String], RPCError>?
        client.load(b, source: "t") { load = $0 }
        host.exit(.signaled(signal: 11))
        XCTAssertEqual(out, ["f": .unknown(.hostUnavailable)])
        XCTAssertEqual(queued, ["g": .unknown(.hostUnavailable)])
        XCTAssertNotNil(load?.failure)
        clock.advance(by: 0.1)
        XCTAssertTrue(logs.contains { $0.contains("exited") })
    }

    func testReloadFailureAfterARestartIsLogged() {
        ready()
        host.exit(.signaled(signal: 11))
        clock.advance(by: 1)
        let (id, _) = host.requests(Method.conditionsLoad)[0]
        host.say(.error(id: id, RPCError(code: -32603, message: "SyntaxError")))
        XCTAssertTrue(logs.contains { $0.contains("SyntaxError") })
    }

    func testStopKillsAHostThatDoesNotExit() {
        ready()
        var stopped = false
        client.stop { stopped = true }
        XCTAssertTrue(host.stdinClosed)
        clock.advance(by: PluginLimits.shutdownGrace)
        XCTAssertEqual(host.signals, [.kill])
        host.exit(.signaled(signal: 9))
        XCTAssertTrue(stopped)
        clock.advance(by: 60)
        XCTAssertEqual(launcher.processes.count, 1, "a stopped host is not restarted")
    }

    func testStopWhenNotRunning() {
        var stopped = false
        client.stop { stopped = true }
        XCTAssertTrue(stopped)
    }

    func testStopDuringABackoffCancelsTheRestart() {
        ready()
        host.exit(.signaled(signal: 11))
        var stopped = false
        client.stop { stopped = true }
        XCTAssertTrue(stopped)
        clock.advance(by: 60)
        XCTAssertEqual(launcher.processes.count, 1)
        XCTAssertEqual(client.state, .notRunning)
    }

    func testEveryVerdictKind() {
        ready()
        var out: [String: Tri]?
        client.evaluate(a, functions: ["y", "n", "t", "b", "m", "x"], selection: sel, timeLimit: 0.01, deadline: clock.now + 1) { out = $0 }
        let (id, _) = host.requests(Method.conditionsEvaluate).last!
        host.say(.response(id: id, result: ConditionMessages.evaluateResult(
            ["y": .yes, "n": .no, "t": .unknown(.timedOut), "b": .unknown(.notBoolean), "m": .unknown(.functionMissing)])))
        XCTAssertEqual(out, ["y": .yes, "n": .no, "t": .unknown(.timedOut), "b": .unknown(.notBoolean),
                             "m": .unknown(.functionMissing), "x": .unknown(.hostUnavailable)])
    }

    func testEvaluateErrorReplyIsUnknown() {
        ready()
        var out: [String: Tri]?
        client.evaluate(a, functions: ["f"], selection: sel, timeLimit: 0.01, deadline: clock.now + 1) { out = $0 }
        let (id, _) = host.requests(Method.conditionsEvaluate).last!
        host.say(.error(id: id, RPCError(code: -32603, message: "no such plugin")))
        XCTAssertEqual(out, ["f": .unknown(.hostUnavailable)])
    }
}

final class LaunchPlannerEdgeCaseTests: XCTestCase {
    func testNoLANGMeansAnEmptyEnvironment() throws {
        let m = testManifest()
        let installed = InstalledPluginFixture.make(m)
        let r = try LaunchPlanner.plan(.init(installed: installed, manifest: m, files: ["main.js": Data("x".utf8)], preferences: [:],
                                             hostExecutable: "/h", dataDirectory: "/d", baseEnvironment: ["HOME": "/u"], loginPath: "/usr/bin"),
                                       isExecutable: { _ in true }).get()
        XCTAssertEqual(r.launch.environment, [:])
    }
}

import PluginStore
enum InstalledPluginFixture {
    static func make(_ m: PluginManifest) -> InstalledPlugin {
        InstalledPlugin(id: m.id, version: m.version, mode: .installed, location: "/p", source: .folder(path: "/s"),
                        runtime: m.runtime, granted: .none, pinnedFiles: [:], installedAt: 0)
    }
}
