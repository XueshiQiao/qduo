import XCTest
import PluginTestSupport
import PluginModel
import PluginProtocol
@testable import PluginSupervisor

final class SupervisorTests: XCTestCase {

    var clock: ManualClock!
    var launcher: FakeLauncher!
    var memory: FakeMemory!
    var services: FakeServices!
    var delegate: FakeDelegate!
    var supervisor: PluginSupervisor!
    var outcomes: [CallID: CallOutcome] = [:]

    let pid = PluginID(unchecked: "com.example.p")

    override func setUp() {
        clock = ManualClock()
        launcher = FakeLauncher()
        memory = FakeMemory()
        services = FakeServices()
        delegate = FakeDelegate()
        outcomes = [:]
        supervisor = PluginSupervisor(launcher: launcher, clock: clock, scheduler: clock, memory: memory,
                                      services: services, delegate: delegate,
                                      configuration: SupervisorConfiguration(qduoVersion: "26.12.40", locale: "zh-Hans",
                                                                             ownURLSchemes: ["qduo", "qduo-debug"]))
    }

    // MARK: Helpers

    func register(_ manifest: PluginManifest? = nil, grants: Permissions = .none, js: Bool = true,
                  source: String? = "module.exports = {}", prefs: [String: JSONValue] = [:]) {
        let m = manifest ?? testManifest()
        supervisor.register(RegisteredPlugin(
            manifest: m, grants: grants,
            launch: LaunchSpec(executable: "/App/QDuoPluginHost", arguments: [], environment: ["HOME": "/Users/u"],
                               workingDirectory: "/plugins/p"),
            source: js ? source : nil, preferences: prefs, isJSHost: js))
    }

    /// Runs an action and files its outcome under its call id. The completion may
    /// run before `runAction` returns (immediate failures such as `.busy`), so it
    /// is held in a box until the id is known.
    @discardableResult
    func invoke(_ action: String = "go", text: String = "hello", paths: [String]? = nil,
             data: JSONValue? = nil, plugin: PluginID? = nil) -> CallID {
        var ctx = PluginContext(text: text, trigger: .selection, locale: "zh-Hans")
        ctx.paths = paths
        ctx.app = .init(bundleID: "com.apple.Safari", name: "Safari", windowTitle: nil)
        final class Box { var id: CallID?; var early: CallOutcome?; var count = 0 }
        let box = Box()
        let call = supervisor.runAction(plugin ?? pid, action: action, context: ctx, data: data) { [unowned self] outcome in
            box.count += 1
            XCTAssertEqual(box.count, 1, "completion ran twice")
            if let id = box.id { self.outcomes[id] = outcome } else { box.early = outcome }
        }
        box.id = call
        if let early = box.early { outcomes[call] = early }
        return call
    }

    /// Registers, runs one call and gets the process to ready.
    @discardableResult
    func startedCall(grants: Permissions = .none, actions: [String] = ["go"], manifest: PluginManifest? = nil,
                     paths: [String]? = nil) -> (FakeProcess, RPCID, CallID) {
        register(manifest, grants: grants)
        let call = invoke(paths: paths)
        let p = launcher.last
        p.answerInitialize(actions: actions)
        guard let (id, sent) = p.lastRun() else { XCTFail("no action.run sent"); return (p, .number(0), call) }
        XCTAssertEqual(sent, call)
        return (p, id, call)
    }

    func errorReply(_ p: FakeProcess, for id: RPCID) -> RPCError? {
        for m in p.messages { if case .error(id, let e) = m { return e } }
        return nil
    }
    func resultReply(_ p: FakeProcess, for id: RPCID) -> JSONValue? {
        for m in p.messages { if case .response(id, let r) = m { return r } }
        return nil
    }

    // MARK: Starting

    func testFirstCallStartsTheProcessAndSendsInitialize() throws {
        register(grants: Permissions(ai: true), prefs: ["formality": "more"])
        XCTAssertEqual(supervisor.processState(pid), .notRunning)
        invoke()
        XCTAssertEqual(supervisor.processState(pid), .starting)
        XCTAssertEqual(launcher.specs.count, 1)
        XCTAssertTrue(launcher.specs[0].disclaimResponsibility)
        let (_, params) = try XCTUnwrap(launcher.last.requests(Method.initialize).first)
        let ip = try InitializeParams.parse(params).get()
        XCTAssertEqual(ip.pluginID, pid)
        XCTAssertEqual(ip.grants, Permissions(ai: true))
        XCTAssertEqual(ip.preferences, ["formality": "more"])
        XCTAssertEqual(ip.source, "module.exports = {}")
        XCTAssertEqual(ip.locale, "zh-Hans")
        XCTAssertEqual(ip.qduoVersion, "26.12.40")
        // No action.run before initialize is answered.
        XCTAssertTrue(launcher.last.requests(Method.actionRun).isEmpty)
    }

    func testActionRunCarriesTheFilteredContext() throws {
        let (p, _, _) = startedCall(grants: Permissions(context: []))
        let (_, params) = try XCTUnwrap(p.requests(Method.actionRun).first)
        let ctx = try XCTUnwrap(params?.objectValue?["context"]?.objectValue)
        XCTAssertEqual(ctx["text"], "hello")
        XCTAssertNil(ctx["app"], "app was not granted")
        XCTAssertEqual(supervisor.processState(pid), .ready)
    }

    func testGrantedContextIsSent() throws {
        let (p, _, _) = startedCall(grants: Permissions(context: [.app]))
        let (_, params) = try XCTUnwrap(p.requests(Method.actionRun).first)
        XCTAssertNotNil(params?.objectValue?["context"]?.objectValue?["app"])
    }

    func testLongTextIsTruncatedBeforeSending() throws {
        register()
        invoke(text: String(repeating: "a", count: PluginLimits.maxTextBytes + 10))
        launcher.last.answerInitialize()
        let (_, params) = try XCTUnwrap(launcher.last.requests(Method.actionRun).first)
        let ctx = try XCTUnwrap(params?.objectValue?["context"]?.objectValue)
        XCTAssertEqual(ctx["textTruncated"], true)
        XCTAssertEqual(ctx["text"]?.stringValue?.utf8.count, PluginLimits.maxTextBytes)
    }

    func testSecondCallReusesTheProcess() {
        let (p, id, _) = startedCall()
        p.say(.response(id: id, result: ["type": "text", "text": "ok"]))
        invoke()
        XCTAssertEqual(launcher.processes.count, 1)
        XCTAssertEqual(p.requests(Method.actionRun).count, 2)
    }

    func testCallsQueuedDuringStartAllGoOut() {
        register()
        let a = invoke()
        let b = invoke()
        launcher.last.answerInitialize()
        let sent = launcher.last.requests(Method.actionRun).compactMap { $0.1?.objectValue?["call"]?.stringValue }
        XCTAssertEqual(sent, [a.rawValue, b.rawValue])
    }

    func testLaunchFailure() {
        register()
        launcher.failNext = .disclaimUnavailable
        let c = invoke()
        XCTAssertEqual(outcomes[c], .failed(.couldNotStart(.launch(.disclaimUnavailable))))
        XCTAssertEqual(supervisor.processState(pid), .notRunning)
    }

    func testInitializeTimeout() {
        register()
        let c = invoke()
        clock.advance(by: PluginLimits.initializeTimeout + 0.01)
        XCTAssertEqual(outcomes[c], .failed(.couldNotStart(.initializeTimedOut)))
        XCTAssertTrue(launcher.last.signals.contains(.kill) || launcher.last.signals.contains(.terminate))
    }

    func testInitializeError() {
        register()
        let c = invoke()
        let (id, _) = launcher.last.requests(Method.initialize)[0]
        launcher.last.say(.error(id: id, RPCError(code: -32603, message: "SyntaxError: Unexpected token")))
        XCTAssertEqual(outcomes[c], .failed(.couldNotStart(.initializeFailed(RPCError(code: -32603, message: "SyntaxError: Unexpected token")))))
    }

    func testUnsupportedAPIVersion() {
        register()
        let c = invoke()
        launcher.last.answerInitialize(apiVersion: 2)
        XCTAssertEqual(outcomes[c], .failed(.couldNotStart(.unsupportedAPIVersion(2))))
    }

    func testExitDuringStartCarriesStderr() {
        register()
        let c = invoke()
        launcher.last.stderr("line 1\nTraceback: boom\n")
        launcher.last.exit(.exited(code: 1))
        guard case .failed(.couldNotStart(.exitedDuringStart(.exited(code: 1), let tail))) = outcomes[c] else {
            return XCTFail("\(String(describing: outcomes[c]))")
        }
        XCTAssertTrue(tail.contains("Traceback: boom"))
    }

    func testActionNotExportedByTheCode() {
        register(testManifest(actions: [["id": "go", "title": "Go"], ["id": "other", "title": "Other"]]))
        let c = invoke("other")
        launcher.last.answerInitialize(actions: ["go"])
        XCTAssertEqual(outcomes[c], .failed(.notExported("other")))
    }

    func testUnknownPluginAndUnknownAction() {
        let c = invoke(plugin: PluginID(unchecked: "no.such"))
        XCTAssertEqual(outcomes[c], .failed(.pluginNotRegistered))
        register()
        let d = invoke("not-in-manifest")
        XCTAssertEqual(outcomes[d], .failed(.notExported("not-in-manifest")))
    }

    // MARK: Results

    func testTextResult() {
        let (p, id, c) = startedCall()
        p.say(.response(id: id, result: ["type": "text", "text": "你好"]))
        XCTAssertEqual(outcomes[c], .finished(.text("你好"), panel: nil))
        XCTAssertTrue(supervisor.runningCalls(pid).isEmpty)
    }

    func testPanelContentIsFlushedWithTheResult() {
        let (p, id, c) = startedCall()
        p.say(.notification(method: "ui.append", params: ["call": .string(c.rawValue), "text": "part 1"]))
        p.say(.notification(method: "ui.append", params: ["call": .string(c.rawValue), "text": " part 2"]))
        p.say(.response(id: id, result: ["type": "keep"]))
        XCTAssertEqual(outcomes[c], .finished(.keep, panel: PanelSnapshot(markdown: "part 1 part 2", truncated: false)))
    }

    func testPluginError() {
        let (p, id, c) = startedCall()
        p.say(.error(id: id, RPCError(code: 1, message: "DeepL returned 403")))
        XCTAssertEqual(outcomes[c], .failed(.pluginError(RPCError(code: 1, message: "DeepL returned 403"))))
    }

    func testInvalidResult() {
        let (p, id, c) = startedCall()
        p.say(.response(id: id, result: ["type": "video"]))
        XCTAssertEqual(outcomes[c], .failed(.invalidResult(.unknownType("video"))))
    }

    func testTranslate() throws {
        register(testManifest(actions: [], translators: [["id": "deepl", "title": "DeepL", "languages": ["en", "zh"]]]))
        var outcome: CallOutcome?
        supervisor.translate(pid, translator: "deepl", text: "hello", from: nil, to: "zh") { outcome = $0 }
        launcher.last.answerInitialize(actions: [], translators: ["deepl"])
        let (id, params) = try XCTUnwrap(launcher.last.requests(Method.translate).first)
        XCTAssertEqual(try TranslateParams.parse(params).get().to, "zh")
        launcher.last.say(.response(id: id, result: ["type": "text", "text": "你好"]))
        XCTAssertEqual(outcome, .finished(.text("你好"), panel: nil))
    }

    func testTranslateMustReturnText() throws {
        register(testManifest(actions: [], translators: [["id": "deepl", "title": "DeepL", "languages": ["en"]]]))
        var outcome: CallOutcome?
        supervisor.translate(pid, translator: "deepl", text: "hello", from: "en", to: "zh") { outcome = $0 }
        launcher.last.answerInitialize(actions: [], translators: ["deepl"])
        let (id, _) = try XCTUnwrap(launcher.last.requests(Method.translate).first)
        launcher.last.say(.response(id: id, result: ["type": "markdown", "text": "x"]))
        XCTAssertEqual(outcome, .failed(.invalidResult(.wrongType("translator result must be text"))))
    }

    // MARK: Limits on calls

    func testBusyAfterEightConcurrentCalls() {
        let (_, _, _) = startedCall()
        for _ in 1..<PluginLimits.maxConcurrentCalls { invoke() }
        XCTAssertEqual(supervisor.runningCalls(pid).count, PluginLimits.maxConcurrentCalls)
        let ninth = invoke()
        XCTAssertEqual(outcomes[ninth], .failed(.busy))
    }

    func testLongRunningSlots() {
        register(testManifest(actions: [["id": "go", "title": "Go", "longRunning": true]]))
        var calls: [CallID] = []
        for _ in 0..<PluginLimits.maxLongRunningTasks { calls.append(invoke()) }
        let extra = invoke()
        XCTAssertEqual(outcomes[extra], .failed(.tooManyLongTasks))
        _ = calls
    }

    // MARK: Timeouts and cancellation

    func testWorkTimeout() {
        let (p, _, c) = startedCall()
        clock.advance(by: 60)
        XCTAssertEqual(outcomes[c], .failed(.timedOut(.workTimeUsedUp)))
        XCTAssertEqual(p.notifications(Method.callCancel).count, 1)
        // 5 s later, no answer and no other call: the process is ended.
        clock.advance(by: PluginLimits.cancelGrace)
        XCTAssertFalse(p.signals.isEmpty)
    }

    func testAnswerWithinGraceKeepsTheProcess() {
        let (p, id, c) = startedCall()
        clock.advance(by: 60)
        p.say(.error(id: id, RPCError(.userCancelled, "cancelled")))
        clock.advance(by: PluginLimits.cancelGrace + 1)
        XCTAssertTrue(p.signals.isEmpty)
        XCTAssertEqual(outcomes[c], .failed(.timedOut(.workTimeUsedUp)))   // the first outcome stands
    }

    func testUserCancel() {
        let (p, _, c) = startedCall()
        supervisor.cancel(c)
        XCTAssertEqual(outcomes[c], .failed(.cancelled))
        XCTAssertEqual(p.notifications(Method.callCancel).first??.objectValue?["call"], .string(c.rawValue))
        clock.advance(by: PluginLimits.cancelGrace)
        XCTAssertFalse(p.signals.isEmpty, "a stuck plugin is ended after the grace period")
    }

    func testStuckCallTakesOtherCallsDownWithIt() {
        let (p, _, first) = startedCall()
        let second = invoke()
        supervisor.cancel(first)
        clock.advance(by: PluginLimits.cancelGrace)
        XCTAssertFalse(p.signals.isEmpty)
        p.exit(.signaled(signal: 9))
        guard case .failed(.processExited) = outcomes[second] else { return XCTFail("\(String(describing: outcomes[second]))") }
    }

    func testCancellingAnEndedCallDoesNothing() {
        let (p, id, c) = startedCall()
        p.say(.response(id: id, result: nil))
        supervisor.cancel(c)
        XCTAssertTrue(p.notifications(Method.callCancel).isEmpty)
        XCTAssertEqual(outcomes[c], .finished(.nothing, panel: nil))
    }

    func testChoosePausesTheClockAndCancelAnswersIt() throws {
        let (p, _, c) = startedCall()
        p.say(.request(id: .number(100), method: "ui.choose",
                       params: ["call": .string(c.rawValue), "items": [["title": "A", "value": 1]]]))
        XCTAssertEqual(services.chooseReplies.count, 1)
        clock.advance(by: 600)                        // the user thinks for 10 minutes
        XCTAssertNil(outcomes[c])
        services.chooseReplies[0](.success([1]))
        XCTAssertEqual(resultReply(p, for: .number(100)), [1])
    }

    /// A pending ui.choose learns WHY it ended: the user cancelled (-32002) or the
    /// call timed out (-32003); a late answer from the panel is dropped.
    func testPendingChooseIsAnsweredWhenTheUserCancels() {
        let (p, _, c) = startedCall()
        p.say(.request(id: .number(100), method: "ui.choose",
                       params: ["call": .string(c.rawValue), "items": [["title": "A", "value": 1]]]))
        supervisor.cancel(c)
        XCTAssertEqual(errorReply(p, for: .number(100))?.code, PluginErrorCode.userCancelled.rawValue)
        services.chooseReplies[0](.success([1]))
        XCTAssertNil(resultReply(p, for: .number(100)), "a late answer is not delivered")
    }

    func testPendingRequestIsAnsweredTimedOutOnTimeout() {
        let (p, _, c) = startedCall(grants: Permissions(ai: true))
        clock.advance(by: 59)
        p.say(.request(id: .number(100), method: "ui.input", params: ["call": .string(c.rawValue)]))
        clock.advance(by: PluginLimits.callWallClockLimit)
        XCTAssertEqual(errorReply(p, for: .number(100))?.code, PluginErrorCode.timedOut.rawValue)
    }

    /// During the cancel grace period the call may only answer: no spending, no
    /// clipboard, no opening anything.
    func testCancelledCallCannotSpend() {
        let (p, _, c) = startedCall(grants: Permissions(ai: true, clipboard: .write))
        supervisor.cancel(c)
        p.say(.request(id: .number(9), method: "ai.complete", params: ["call": .string(c.rawValue), "text": "hi"]))
        p.say(.request(id: .number(10), method: "effect.copy", params: ["call": .string(c.rawValue), "text": "x"]))
        XCTAssertEqual(errorReply(p, for: .number(9))?.code, PluginErrorCode.callEnded.rawValue)
        XCTAssertEqual(errorReply(p, for: .number(10))?.code, PluginErrorCode.callEnded.rawValue)
        XCTAssertTrue(services.aiRequests.isEmpty)
        XCTAssertTrue(services.effects.isEmpty)
    }

    func testPluginsCannotUseEachOthersCallIDs() {
        let other = PluginID(unchecked: "com.example.other")
        let (p1, _, c1) = startedCall()
        supervisor.register(RegisteredPlugin(manifest: testManifest(id: other.rawValue), grants: .none,
                                             launch: LaunchSpec(executable: "/h", arguments: [], environment: [:], workingDirectory: "/o"),
                                             source: "x", preferences: [:], isJSHost: true))
        invoke(plugin: other)
        let p2 = launcher.last
        p2.answerInitialize()
        // Plugin 2 writes into plugin 1's panel using plugin 1's call id.
        p2.say(.request(id: .number(5), method: "ui.input", params: ["call": .string(c1.rawValue)]))
        XCTAssertEqual(errorReply(p2, for: .number(5))?.code, PluginErrorCode.callEnded.rawValue)
        XCTAssertTrue(services.inputReplies.isEmpty)
        _ = p1
    }

    func testNotificationOnlyMethodSentWithAnIDIsRefused() {
        let (p, _, c) = startedCall()
        p.say(.request(id: .number(7), method: "ui.append", params: ["call": .string(c.rawValue), "text": "x"]))
        XCTAssertEqual(errorReply(p, for: .number(7))?.code, -32600)
        XCTAssertTrue(services.panels.isEmpty)
    }

    func testWorkTimeStartsWhenTheCallIsSent() {
        register()
        let c = invoke()
        clock.advance(by: 4)                       // a slow start
        launcher.last.answerInitialize()
        clock.advance(by: 59)
        XCTAssertNil(outcomes[c], "the start-up time is not the plugin's working time")
        clock.advance(by: 1)
        XCTAssertEqual(outcomes[c], .failed(.timedOut(.workTimeUsedUp)))
    }

    func testSecretsNeverReachTheLogs() {
        let m = testManifest(preferences: [["id": "apiKey", "type": "secret", "title": "Key"]])
        let (p, _, c) = startedCall(manifest: m)
        services.secrets["apiKey"] = "sk-real-123456"
        p.say(.request(id: .number(1), method: "secrets.get", params: ["call": .string(c.rawValue), "id": "apiKey"]))
        p.say(.notification(method: "log", params: ["level": "info", "message": "calling with sk-real-123456"]))
        p.stderr("Authorization: Bearer sk-real-123456\n")
        p.sayRaw("debug: key=sk-real-123456\n")
        let everything = delegate.logs.map(\.2).joined() + delegate.problems.map(\.1).joined()
        XCTAssertFalse(everything.contains("sk-real-123456"))
        XCTAssertTrue(everything.contains("<secret>"))
    }

    func testSlowSecretDoesNotBlock() {
        let m = testManifest(preferences: [["id": "apiKey", "type": "secret", "title": "Key"]])
        let (p, _, c) = startedCall(manifest: m)
        services.holdSecrets = true
        p.say(.request(id: .number(1), method: "secrets.get", params: ["call": .string(c.rawValue), "id": "apiKey"]))
        // Meanwhile the supervisor keeps working.
        p.say(.notification(method: "ui.set", params: ["call": .string(c.rawValue), "markdown": "still alive"]))
        XCTAssertEqual(services.panels.last?.1.markdown, "still alive")
        services.secrets["apiKey"] = "later"
        services.heldSecretReplies.forEach { $0() }
        XCTAssertNotNil(resultReply(p, for: .number(1)))
    }

    func testOversizedImageResult() {
        let (p, id, c) = startedCall()
        var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52])
        png += withUnsafeBytes(of: UInt32(20_000).bigEndian) { Data($0) }
        png += withUnsafeBytes(of: UInt32(20_000).bigEndian) { Data($0) }
        png += Data([8, 6, 0, 0, 0, 0, 0, 0, 0])
        p.say(.response(id: id, result: ["type": "image", "data": .string(png.base64EncodedString()), "mime": "image/png"]))
        XCTAssertEqual(outcomes[c], .failed(.invalidResult(.imageDimensionsTooLarge(width: 20_000, height: 20_000))))
    }

    func testWallClockLimitWhileWaitingOnTheUser() {
        let (p, _, c) = startedCall()
        p.say(.request(id: .number(100), method: "ui.input", params: ["call": .string(c.rawValue)]))
        clock.advance(by: PluginLimits.callWallClockLimit)
        XCTAssertEqual(outcomes[c], .failed(.timedOut(.wallClockLimit)))
    }

    // MARK: The process ends

    func testCrashDuringACall() {
        let (p, _, c) = startedCall()
        p.stderr((1...30).map { "line \($0)" }.joined(separator: "\n") + "\n")
        p.exit(.signaled(signal: 11))
        guard case .failed(.processExited(.signaled(signal: 11), let tail)) = outcomes[c] else {
            return XCTFail("\(String(describing: outcomes[c]))")
        }
        XCTAssertEqual(tail.split(separator: "\n").count, 20)
        XCTAssertTrue(tail.hasSuffix("line 30"))
        XCTAssertEqual(supervisor.processState(pid), .notRunning)
    }

    func testThreeCrashesDisableThePlugin() {
        register()
        for _ in 0..<3 {
            invoke()
            launcher.last.answerInitialize()
            launcher.last.exit(.signaled(signal: 11))
            clock.advance(by: 10)
        }
        XCTAssertTrue(supervisor.isDisabled(pid))
        XCTAssertEqual(delegate.disabled.map(\.1), [.crashedRepeatedly])
        let c = invoke()
        XCTAssertEqual(outcomes[c], .failed(.pluginDisabled))
        register()                                     // an update re-enables it
        XCTAssertFalse(supervisor.isDisabled(pid))
    }

    func testStdoutClosedMeansGone() {
        let (p, _, c) = startedCall()
        p.events?.processClosedStdout()
        XCTAssertTrue(p.signals.contains(.kill) || p.signals.contains(.terminate))
        p.exit(.signaled(signal: 9))
        guard case .failed = outcomes[c] else { return XCTFail() }
    }

    // MARK: Broken streams

    func testNonJSONOutputIsLogged() {
        let (p, id, c) = startedCall()
        p.sayRaw("Loading model weights…\n")
        p.say(.response(id: id, result: ["type": "text", "text": "ok"]))
        XCTAssertTrue(delegate.logs.contains { $0.2.contains("Loading model weights") })
        XCTAssertEqual(outcomes[c], .finished(.text("ok"), panel: nil))
    }

    func testInvalidJSONRPCIsAProtocolProblem() {
        let (p, _, _) = startedCall()
        p.sayRaw(#"{"jsonrpc":"1.0","method":"x"}"# + "\n")
        XCTAssertEqual(delegate.problems.count, 1)
        XCTAssertTrue(p.signals.isEmpty, "a bad message alone does not end the process")
    }

    func testOverflowingLineEndsTheProcess() {
        let (p, _, c) = startedCall()
        p.events?.processWroteStdout(Data(repeating: 0x61, count: PluginLimits.maxMessageBytes + 1))
        XCTAssertFalse(p.signals.isEmpty)
        p.exit(.signaled(signal: 9))
        guard case .failed(.protocolViolation) = outcomes[c] else { return XCTFail("\(String(describing: outcomes[c]))") }
    }

    func testNotUTF8EndsTheProcess() {
        let (p, _, c) = startedCall()
        p.events?.processWroteStdout(Data([0x7B, 0xFF, 0x7D, 0x0A]))
        XCTAssertFalse(p.signals.isEmpty)
        p.exit(.signaled(signal: 9))
        guard case .failed(.protocolViolation) = outcomes[c] else { return XCTFail() }
    }

    func testWriteQueueFullEndsTheProcess() {
        register()
        launcher.failNext = nil
        invoke()
        let p = launcher.last
        p.answerInitialize()
        p.acceptWrites = false
        let c = invoke()
        XCTAssertFalse(p.signals.isEmpty)
        p.exit(.signaled(signal: 9))
        guard case .failed(.protocolViolation) = outcomes[c] else { return XCTFail("\(String(describing: outcomes[c]))") }
    }

    func testReplyToUnknownRequestIsLoggedAndIgnored() {
        let (p, id, c) = startedCall()
        p.say(.response(id: .number(424242), result: nil))
        XCTAssertEqual(delegate.problems.count, 1)
        p.say(.response(id: id, result: ["type": "text", "text": "ok"]))
        p.say(.response(id: id, result: ["type": "text", "text": "again"]))   // duplicate
        XCTAssertEqual(outcomes[c], .finished(.text("ok"), panel: nil))
        XCTAssertEqual(delegate.problems.count, 2)
    }

    func testRequestOnlyMethodSentAsNotificationIsAProblem() {
        let (p, _, c) = startedCall()
        p.say(.notification(method: "ui.choose", params: ["call": .string(c.rawValue), "items": [["title": "a", "value": 1]]]))
        XCTAssertEqual(services.chooseReplies.count, 0)
        XCTAssertEqual(delegate.problems.count, 1)
    }

    func testUnknownMethodGetsMethodNotFound() {
        let (p, _, _) = startedCall()
        p.say(.request(id: .number(5), method: "fs.read", params: ["path": "/etc/passwd"]))
        XCTAssertEqual(errorReply(p, for: .number(5))?.code, -32601)
    }

    // MARK: Capabilities through the gate

    func testDeniedCapabilityGetsAnError() {
        let (p, _, c) = startedCall(grants: .none)
        p.say(.request(id: .number(9), method: "ai.complete", params: ["call": .string(c.rawValue), "text": "hi"]))
        XCTAssertEqual(errorReply(p, for: .number(9))?.code, PluginErrorCode.permissionDenied.rawValue)
        XCTAssertTrue(services.aiRequests.isEmpty)
    }

    func testDroppedNotificationIsLogged() {
        let (p, id, c) = startedCall()
        p.say(.response(id: id, result: nil))
        p.say(.notification(method: "ui.append", params: ["call": .string(c.rawValue), "text": "late"]))
        XCTAssertTrue(delegate.logs.contains { $0.2.contains("ui.append") })
        XCTAssertTrue(services.panels.isEmpty)
    }

    func testAIStreamDeltasAndAnswer() throws {
        let (p, _, c) = startedCall(grants: Permissions(ai: true))
        p.say(.request(id: .number(9), method: "ai.stream", params: ["call": .string(c.rawValue), "text": "hi"]))
        XCTAssertEqual(services.aiRequests.first?.1, true)
        services.aiCumulative[0]("Hel")
        services.aiCumulative[0]("Hello")
        let deltas = try p.notifications(Method.aiDelta).map { try AIDelta.parse($0).get() }
        XCTAssertEqual(deltas, [AIDelta(request: .number(9), text: "Hel"), AIDelta(request: .number(9), text: "lo")])
        services.aiReplies[0](.success(AIAnswer(text: "Hello", model: "deepseek/deepseek-chat")))
        XCTAssertEqual(resultReply(p, for: .number(9)), ["text": "Hello", "model": "deepseek/deepseek-chat"])
    }

    func testCancellingACallStopsItsAIRequests() {
        let (p, _, c) = startedCall(grants: Permissions(ai: true))
        p.say(.request(id: .number(9), method: "ai.stream", params: ["call": .string(c.rawValue), "text": "hi"]))
        supervisor.cancel(c)
        XCTAssertTrue(services.aiCancellables[0].cancelled, "no more paid tokens after cancel")
    }

    func testAIWaitDoesNotCountAsWorkTime() {
        let (p, _, c) = startedCall(grants: Permissions(ai: true))
        p.say(.request(id: .number(9), method: "ai.complete", params: ["call": .string(c.rawValue), "text": "hi"]))
        clock.advance(by: 200)                         // a slow model
        XCTAssertNil(outcomes[c])
        services.aiReplies[0](.success(AIAnswer(text: "x", model: "m")))
        clock.advance(by: 59)
        XCTAssertNil(outcomes[c])
    }

    func testEffectsAreForwarded() {
        // quickLook only accepts paths the plugin was given, so `paths` is granted.
        let (p, _, c) = startedCall(grants: Permissions(clipboard: .write, openURLSchemes: ["https"], context: [.paths]),
                                    paths: ["/Users/u/a.txt"])
        p.say(.request(id: .number(1), method: "effect.copy", params: ["call": .string(c.rawValue), "text": "t"]))
        p.say(.request(id: .number(2), method: "effect.openURL", params: ["call": .string(c.rawValue), "url": "https://a.com", "in": "preview"]))
        p.say(.request(id: .number(3), method: "effect.quickLook", params: ["call": .string(c.rawValue), "path": "/Users/u/a.txt"]))
        XCTAssertEqual(services.effects.map(\.0), [.copy("t"), .openURL(URL(string: "https://a.com")!, inPreview: true),
                                                   .quickLook(path: "/Users/u/a.txt")])
        XCTAssertEqual(resultReply(p, for: .number(1)), .null)
    }

    func testEffectFailureIsReported() {
        let (p, _, c) = startedCall(grants: Permissions(clipboard: .write))
        services.effectResult = .failure(RPCError(code: -32603, message: "pasteboard unavailable"))
        p.say(.request(id: .number(1), method: "effect.copy", params: ["call": .string(c.rawValue), "text": "t"]))
        XCTAssertEqual(errorReply(p, for: .number(1))?.message, "pasteboard unavailable")
    }

    func testUIMessagesReachTheServices() {
        let (p, _, c) = startedCall()
        p.say(.notification(method: "ui.progress", params: ["call": .string(c.rawValue), "message": "Fetching", "fraction": 0.5]))
        p.say(.notification(method: "ui.addButton", params: ["call": .string(c.rawValue), "title": "Copy", "action": "copyIt", "data": ["n": 1]]))
        p.say(.notification(method: "ui.notify", params: ["call": .string(c.rawValue), "title": "Done"]))
        p.say(.notification(method: "ui.set", params: ["call": .string(c.rawValue), "markdown": "# Title"]))
        XCTAssertEqual(services.progress.first?.1, "Fetching")
        XCTAssertEqual(services.buttons.first?.2, "copyIt")
        XCTAssertEqual(services.notifications.first?.1, "Done")
        XCTAssertEqual(services.panels.last?.1.markdown, "# Title")
    }

    func testPanelRefreshesWaitForTheLastRender() {
        let (p, _, c) = startedCall()
        for i in 0..<100 {
            p.say(.notification(method: "ui.append", params: ["call": .string(c.rawValue), "text": .string("\(i) ")]))
        }
        XCTAssertEqual(services.panels.count, 1, "only the first refresh goes out at once")
        clock.advance(by: 1)
        XCTAssertEqual(services.panels.count, 1, "nothing more until the panel says it drew the first")
        supervisor.panelDidRender(c, duration: 0.2)
        clock.advance(by: 0.4)
        XCTAssertEqual(services.panels.count, 2, "the rest arrive as one coalesced refresh")
        XCTAssertTrue(services.panels.last!.1.markdown.hasSuffix("99 "))
    }

    func testPanelRefreshFallsBackWhenNoRenderReportComes() {
        let (p, _, c) = startedCall()
        p.say(.notification(method: "ui.append", params: ["call": .string(c.rawValue), "text": "a"]))
        p.say(.notification(method: "ui.append", params: ["call": .string(c.rawValue), "text": "b"]))
        clock.advance(by: PanelCoalescer.renderAcknowledgementTimeout)
        XCTAssertEqual(services.panels.count, 2)
    }

    func testStorage() {
        let (p, _, _) = startedCall()
        p.say(.request(id: .number(1), method: "storage.set", params: ["key": "k", "value": ["a": 1]]))
        p.say(.request(id: .number(2), method: "storage.get", params: ["key": "k"]))
        p.say(.request(id: .number(3), method: "storage.keys", params: nil))
        p.say(.request(id: .number(4), method: "storage.delete", params: ["key": "k"]))
        XCTAssertEqual(resultReply(p, for: .number(2)), ["a": 1])
        XCTAssertEqual(resultReply(p, for: .number(3)), ["k"])
        XCTAssertEqual(services.storages[pid]?.values["k"], nil)
    }

    func testStorageQuota() {
        let (p, _, _) = startedCall()
        let big = JSONValue.string(String(repeating: "x", count: PluginLimits.maxStorageValueBytes))
        p.say(.request(id: .number(1), method: "storage.set", params: ["key": "k", "value": big]))
        XCTAssertEqual(errorReply(p, for: .number(1))?.code, PluginErrorCode.limitExceeded.rawValue)
    }

    func testStorageOutsideAnyCallIsRefused() {
        let (p, id, _) = startedCall()
        p.say(.response(id: id, result: nil))
        p.say(.request(id: .number(1), method: "storage.get", params: ["key": "k"]))
        XCTAssertEqual(errorReply(p, for: .number(1))?.code, PluginErrorCode.notNow.rawValue)
    }

    func testSecrets() {
        let m = testManifest(preferences: [["id": "apiKey", "type": "secret", "title": "Key"]])
        let (p, _, c) = startedCall(manifest: m)
        services.secrets["apiKey"] = "s3cret-value"
        p.say(.request(id: .number(1), method: "secrets.get", params: ["call": .string(c.rawValue), "id": "apiKey"]))
        p.say(.request(id: .number(2), method: "secrets.get", params: ["call": .string(c.rawValue), "id": "other"]))
        XCTAssertEqual(resultReply(p, for: .number(1)), "s3cret-value")
        XCTAssertEqual(errorReply(p, for: .number(2))?.code, PluginErrorCode.permissionDenied.rawValue)
        XCTAssertEqual(services.secretReads, ["apiKey"])
    }

    func testPluginLogsGoToTheDelegate() {
        let (p, _, _) = startedCall()
        p.say(.notification(method: "log", params: ["level": "warn", "message": "careful"]))
        XCTAssertEqual(delegate.logs.last?.1, .warn)
        XCTAssertEqual(delegate.logs.last?.2, "careful")
    }

    func testStderrGoesToTheLog() {
        let (p, _, _) = startedCall()
        p.stderr("a warning from python\n")
        XCTAssertTrue(delegate.logs.contains { $0.2.contains("a warning from python") })
    }

    // MARK: Lifecycle

    func testIdleProcessIsStoppedGracefully() throws {
        let (p, id, _) = startedCall()
        p.say(.response(id: id, result: nil))
        clock.advance(by: PluginLimits.idleExit - 1)
        XCTAssertTrue(p.requests(Method.shutdown).isEmpty)
        clock.advance(by: 1)
        XCTAssertEqual(p.requests(Method.shutdown).count, 1)
        XCTAssertEqual(supervisor.processState(pid), .stopping)
        clock.advance(by: PluginLimits.shutdownGrace)
        XCTAssertEqual(p.signals, [.terminate])
        clock.advance(by: PluginLimits.terminateGrace)
        XCTAssertEqual(p.signals, [.terminate, .kill])
        p.exit(.signaled(signal: 9))
        XCTAssertEqual(supervisor.processState(pid), .notRunning)
        XCTAssertTrue(delegate.disabled.isEmpty, "an exit we asked for is not a crash")
    }

    func testCleanExitAfterShutdownStopsTheSequence() {
        let (p, id, _) = startedCall()
        p.say(.response(id: id, result: nil))
        clock.advance(by: PluginLimits.idleExit)
        let (sid, _) = p.requests(Method.shutdown)[0]
        p.say(.response(id: sid, result: [:]))
        p.exit()
        clock.advance(by: 10)
        XCTAssertTrue(p.signals.isEmpty)
    }

    func testANewCallDuringShutdownStartsAFreshProcess() {
        let (p, id, _) = startedCall()
        p.say(.response(id: id, result: nil))
        clock.advance(by: PluginLimits.idleExit)
        invoke()
        p.exit()
        XCTAssertEqual(launcher.processes.count, 2)
    }

    func testMemoryLimitForJSHost() {
        let (p, _, c) = startedCall()
        memory.footprints[p.pid] = PluginLimits.jsHostMemoryLimit + 1
        clock.advance(by: PluginLimits.memoryCheckInterval)
        XCTAssertFalse(p.signals.isEmpty)
        p.exit(.signaled(signal: 9))
        XCTAssertEqual(outcomes[c], .failed(.memoryLimit(PluginLimits.jsHostMemoryLimit + 1)))
    }

    func testNoMemoryLimitForProcessPlugins() {
        let m = testManifest(runtime: "process")
        supervisor.register(RegisteredPlugin(manifest: m, grants: .none,
                                             launch: LaunchSpec(executable: "/p/main.py", arguments: [], environment: [:], workingDirectory: "/p"),
                                             source: nil, preferences: [:], isJSHost: false))
        invoke()
        let p = launcher.last
        p.answerInitialize()
        memory.footprints[p.pid] = 8 * 1024 * 1024 * 1024
        clock.advance(by: 10)
        XCTAssertTrue(p.signals.isEmpty)
    }

    func testPreferencesChanged() {
        let (p, _, _) = startedCall()
        supervisor.updatePreferences(pid, ["formality": "less"])
        XCTAssertEqual(p.notifications(Method.preferencesChanged).first??.objectValue?["preferences"], ["formality": "less"])
    }

    func testUpdateLetsRunningCallsFinishOnTheOldProcess() {
        let (old, id, c) = startedCall()
        register()                                       // new version
        XCTAssertTrue(supervisor.hasRunningCalls(pid))
        let fresh = invoke()
        XCTAssertEqual(launcher.processes.count, 2, "new calls go to a new process")
        old.say(.response(id: id, result: ["type": "text", "text": "old ok"]))
        XCTAssertEqual(outcomes[c], .finished(.text("old ok"), panel: nil))
        XCTAssertEqual(old.requests(Method.shutdown).count, 1, "the old process is stopped once drained")
        _ = fresh
    }

    func testUnregisterFailsRunningCalls() {
        let (p, _, c) = startedCall()
        supervisor.unregister(pid)
        XCTAssertEqual(outcomes[c], .failed(.pluginRemoved))
        XCTAssertFalse(p.requests(Method.shutdown).isEmpty && p.signals.isEmpty)
    }

    func testStopAll() {
        let (p, _, c) = startedCall()
        var done = false
        supervisor.stopAll { done = true }
        XCTAssertEqual(outcomes[c], .failed(.pluginRemoved))
        XCTAssertFalse(done)
        p.exit()
        XCTAssertTrue(done)
    }

    func testStopAllWithNothingRunning() {
        var done = false
        supervisor.stopAll { done = true }
        XCTAssertTrue(done)
    }
}
