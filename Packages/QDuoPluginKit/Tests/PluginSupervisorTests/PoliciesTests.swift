import XCTest
import PluginTestSupport
import PluginModel
import PluginProtocol
@testable import PluginSupervisor

final class CallStateTests: XCTestCase {

    func call(budget: TimeInterval = 60, longRunning: Bool = false, paths: Set<String> = []) -> CallState {
        CallState(id: CallID("c"), kind: .action(id: "go"), longRunning: longRunning, startedAt: 0,
                  workBudget: budget, contextPaths: paths)
    }

    func testWorkTimeRunsOut() {
        let c = call(budget: 60)
        XCTAssertNil(c.expiry(at: 59.9))
        XCTAssertEqual(c.expiry(at: 60), .workTimeUsedUp)
        XCTAssertEqual(c.nextCheck(after: 10), 60)
    }

    func testWaitingPausesTheWorkClock() {
        var c = call(budget: 60)
        c.beginWait(at: 10)                  // ui.choose at 10 s
        XCTAssertNil(c.expiry(at: 500))      // the user takes their time
        c.endWait(at: 500)
        XCTAssertNil(c.expiry(at: 549))      // 10 s used before, 49 s after
        XCTAssertEqual(c.expiry(at: 550), .workTimeUsedUp)
        XCTAssertEqual(c.workUsed, 10)
    }

    func testNestedWaitsResumeAfterTheLast() {
        var c = call(budget: 60)
        c.beginWait(at: 10)
        c.beginWait(at: 12)
        c.endWait(at: 20)
        XCTAssertEqual(c.phase, .paused(waitingOn: 1))
        XCTAssertNil(c.expiry(at: 100))
        c.endWait(at: 100)
        XCTAssertEqual(c.phase, .running)
        XCTAssertEqual(c.expiry(at: 150), .workTimeUsedUp)
    }

    func testUnbalancedEndWaitIsHarmless() {
        var c = call()
        c.endWait(at: 5)
        XCTAssertEqual(c.phase, .running)
    }

    func testWallClockCapAppliesWhilePaused() {
        var c = call(budget: 60)
        c.beginWait(at: 1)
        XCTAssertNil(c.expiry(at: PluginLimits.callWallClockLimit - 1))
        XCTAssertEqual(c.expiry(at: PluginLimits.callWallClockLimit), .wallClockLimit)
        XCTAssertEqual(c.nextCheck(after: 5), PluginLimits.callWallClockLimit)
    }

    func testLongRunningHasNoWallClockCap() {
        var c = call(budget: 7200, longRunning: true)
        c.beginWait(at: 1)
        XCTAssertNil(c.expiry(at: 100_000))
        XCTAssertNil(c.nextCheck(after: 5))
    }

    func testCancelGrace() {
        var c = call()
        c.cancel(at: 30)
        XCTAssertEqual(c.phase, .cancelling(at: 30))
        XCTAssertNil(c.expiry(at: 34.9))
        XCTAssertEqual(c.expiry(at: 35), .cancelGraceOver)
        XCTAssertEqual(c.nextCheck(after: 31), 35)
    }

    func testQuotas() {
        var c = call()
        for _ in 0..<PluginLimits.maxAIRequestsPerCall { XCTAssertTrue(c.consume(.ai)) }
        XCTAssertFalse(c.consume(.ai))
        XCTAssertEqual(c.aiRequests, PluginLimits.maxAIRequestsPerCall)
        for _ in 0..<PluginLimits.maxOpenURLPerCall { XCTAssertTrue(c.consume(.openURL)) }
        XCTAssertFalse(c.consume(.openURL))
        for _ in 0..<PluginLimits.maxNotificationsPerCall { XCTAssertTrue(c.consume(.notification)) }
        XCTAssertFalse(c.consume(.notification))
    }

    func testWroteToPanel() {
        var c = call()
        XCTAssertFalse(c.wroteToPanel)
        c.noteWroteToPanel()
        XCTAssertTrue(c.wroteToPanel)
    }
}

final class PermissionGateTests: XCTestCase {

    let id = CallID("c")

    func gate(_ grants: Permissions = .none, secrets: Set<String> = ["apiKey"]) -> PermissionGate {
        PermissionGate(grants: grants, ownURLSchemes: ["qduo"], secretIDs: secrets)
    }

    func active(paths: Set<String> = []) -> CallState? {
        CallState(id: id, kind: .action(id: "go"), longRunning: false, startedAt: 0, workBudget: 60, contextPaths: paths)
    }

    func check(_ g: PermissionGate, _ r: PluginRequest, _ call: inout CallState?, any: Bool = true) -> PermissionGate.Decision {
        g.check(r, call: &call, anyCallActive: any)
    }

    func code(_ d: PermissionGate.Decision) -> Int? {
        if case .deny(let e) = d { return e.code }
        return nil
    }

    func testUIIsAlwaysAllowedDuringACall() {
        var c = active()
        for r: PluginRequest in [.uiAppend(call: id, text: "x"), .uiSet(call: id, markdown: "x"),
                                 .uiProgress(call: id, message: nil, fraction: nil),
                                 .uiAddButton(call: id, title: "t", action: "a", data: nil),
                                 .uiChoose(call: id, title: nil, items: [ChooseItem(title: "a", subtitle: nil, value: 1)], multiple: false),
                                 .uiInput(call: id, title: nil, placeholder: nil, multiline: false, menus: []),
                                 .effectSpeak(call: id, text: "x")] {
            XCTAssertEqual(check(gate(), r, &c), .allow, "\(r)")
        }
    }

    func testEverythingIsRefusedForAnEndedCall() {
        var none: CallState? = nil
        XCTAssertEqual(code(check(gate(), .uiAppend(call: id, text: "x"), &none)), PluginErrorCode.callEnded.rawValue)
        XCTAssertEqual(code(check(gate(), .secretsGet(call: id, id: "apiKey"), &none)), PluginErrorCode.callEnded.rawValue)
    }

    func testStorageNeedsSomeActiveCall() {
        var none: CallState? = nil
        XCTAssertEqual(check(gate(), .storageGet(key: "k"), &none, any: true), .allow)
        XCTAssertEqual(code(check(gate(), .storageGet(key: "k"), &none, any: false)), PluginErrorCode.notNow.rawValue)
        XCTAssertEqual(code(check(gate(), .storageKeys, &none, any: false)), PluginErrorCode.notNow.rawValue)
    }

    func testLogIsAlwaysAllowed() {
        var none: CallState? = nil
        XCTAssertEqual(check(gate(), .log(level: .info, message: "m"), &none, any: false), .allow)
    }

    func testAI() {
        var c = active()
        let req = AIRequest(system: nil, messages: [.init(role: .user, content: "x")], model: .default)
        XCTAssertEqual(code(check(gate(), .aiComplete(call: id, request: req), &c)), PluginErrorCode.permissionDenied.rawValue)
        let g = gate(Permissions(ai: true))
        for _ in 0..<PluginLimits.maxAIRequestsPerCall { XCTAssertEqual(check(g, .aiStream(call: id, request: req), &c), .allow) }
        XCTAssertEqual(code(check(g, .aiComplete(call: id, request: req), &c)), PluginErrorCode.limitExceeded.rawValue)
    }

    func testClipboard() {
        var c = active()
        XCTAssertEqual(code(check(gate(), .effectCopy(call: id, text: "x"), &c)), PluginErrorCode.permissionDenied.rawValue)
        XCTAssertEqual(check(gate(Permissions(clipboard: .write)), .effectCopy(call: id, text: "x"), &c), .allow)
    }

    func testOpenURL() {
        var c = active()
        let g = gate(Permissions(openURLSchemes: ["https"]))
        XCTAssertEqual(code(check(g, .effectOpenURL(call: id, url: "http://a.com", inPreview: false), &c)), PluginErrorCode.permissionDenied.rawValue)
        XCTAssertEqual(code(check(g, .effectOpenURL(call: id, url: "qduo://run/x", inPreview: false), &c)), PluginErrorCode.permissionDenied.rawValue)
        XCTAssertEqual(code(check(g, .effectOpenURL(call: id, url: "not a url", inPreview: false), &c)), -32602)
        for _ in 0..<PluginLimits.maxOpenURLPerCall {
            XCTAssertEqual(check(g, .effectOpenURL(call: id, url: "https://a.com", inPreview: false), &c), .allow)
        }
        XCTAssertEqual(code(check(g, .effectOpenURL(call: id, url: "https://a.com", inPreview: false), &c)), PluginErrorCode.limitExceeded.rawValue)
    }

    func testPreviewIsWebOnly() {
        var c = active()
        let g = gate(Permissions(openURLSchemes: ["https", "obsidian"]))
        XCTAssertEqual(code(check(g, .effectOpenURL(call: id, url: "obsidian://open", inPreview: true), &c)), -32602)
    }

    func testNotificationsQuota() {
        var c = active()
        for _ in 0..<PluginLimits.maxNotificationsPerCall {
            XCTAssertEqual(check(gate(), .uiNotify(call: id, title: "t", body: nil), &c), .allow)
        }
        XCTAssertEqual(code(check(gate(), .uiNotify(call: id, title: "t", body: nil), &c)), PluginErrorCode.limitExceeded.rawValue)
    }

    func testPathsMustComeFromTheContext() {
        var c = active(paths: ["/Users/x/a.txt"])
        XCTAssertEqual(check(gate(), .effectQuickLook(call: id, path: "/Users/x/a.txt"), &c), .allow)
        XCTAssertEqual(check(gate(), .effectRevealInFinder(call: id, path: "/Users/x/a.txt"), &c), .allow)
        XCTAssertEqual(code(check(gate(), .effectQuickLook(call: id, path: "/etc/hosts"), &c)), PluginErrorCode.permissionDenied.rawValue)
        XCTAssertEqual(code(check(gate(), .effectRevealInFinder(call: id, path: "/Users/x/a.txt/../b"), &c)), PluginErrorCode.permissionDenied.rawValue)
    }

    func testSecretsOnlyDeclaredOnes() {
        var c = active()
        XCTAssertEqual(check(gate(), .secretsGet(call: id, id: "apiKey"), &c), .allow)
        XCTAssertEqual(code(check(gate(), .secretsGet(call: id, id: "otherKey"), &c)), PluginErrorCode.permissionDenied.rawValue)
    }

    func testCancellingCallIsTreatedAsEnded() {
        var c = active()
        c?.cancel(at: 5)
        let g = gate(Permissions(ai: true, clipboard: .write, openURLSchemes: ["https"]))
        let req = AIRequest(system: nil, messages: [.init(role: .user, content: "x")], model: .default)
        for r: PluginRequest in [.aiComplete(call: id, request: req), .effectCopy(call: id, text: "x"),
                                 .effectOpenURL(call: id, url: "https://a.com", inPreview: false),
                                 .uiAppend(call: id, text: "x"), .secretsGet(call: id, id: "apiKey")] {
            XCTAssertEqual(code(check(g, r, &c)), PluginErrorCode.callEnded.rawValue, "\(r)")
        }
        XCTAssertEqual(c?.aiRequests, 0, "nothing consumed")
    }

    func testOtherCallsIDsAreUnknown() {
        // The gate is given the state of the call the message names; another
        // plugin's call id is never found, so it arrives here as nil.
        var none: CallState? = nil
        XCTAssertEqual(code(check(gate(Permissions(ai: true)), .uiAppend(call: CallID("someone-else"), text: "x"), &none)),
                       PluginErrorCode.callEnded.rawValue)
    }
}

final class LedgersTests: XCTestCase {

    func testStorageLimits() {
        var s = StorageLedger()
        XCTAssertTrue(s.set("a", valueBytes: PluginLimits.maxStorageValueBytes))
        XCTAssertFalse(s.set("b", valueBytes: PluginLimits.maxStorageValueBytes + 1))
        for i in 0..<4 { XCTAssertTrue(s.set("k\(i)", valueBytes: PluginLimits.maxStorageValueBytes)) }
        XCTAssertEqual(s.totalBytes, 5 * PluginLimits.maxStorageValueBytes)
        XCTAssertFalse(s.set("one-more", valueBytes: 1))
        // Overwriting a key counts the new size, not both.
        XCTAssertTrue(s.set("a", valueBytes: 10))
        XCTAssertTrue(s.set("one-more", valueBytes: 100))
        s.delete("a")
        s.delete("never-there")
        XCTAssertEqual(s.sizes["a"], nil)
    }

    func testStorageSeededFromDisk() {
        let s = StorageLedger(sizes: ["x": 100, "y": 50])
        XCTAssertEqual(s.totalBytes, 150)
    }

    func testCrashLedger() {
        var l = CrashLedger()
        let p = PluginID(unchecked: "a.b")
        XCTAssertFalse(l.recordCrash(p, at: 0))
        XCTAssertFalse(l.recordCrash(p, at: 100))
        XCTAssertTrue(l.recordCrash(p, at: 599))
        l.reset(p)
        XCTAssertFalse(l.recordCrash(p, at: 600))
        var m = CrashLedger()
        XCTAssertFalse(m.recordCrash(p, at: 0))
        XCTAssertFalse(m.recordCrash(p, at: 200))
        XCTAssertFalse(m.recordCrash(p, at: 700))    // the first fell out of the window
        XCTAssertTrue(m.recordCrash(p, at: 701))
    }

    func testLongTaskSlots() {
        var s = LongTaskSlots()
        for i in 0..<PluginLimits.maxLongRunningTasks { XCTAssertTrue(s.acquire(CallID("c\(i)"))) }
        XCTAssertFalse(s.acquire(CallID("extra")))
        s.release(CallID("c0"))
        s.release(CallID("not-held"))
        XCTAssertTrue(s.acquire(CallID("extra")))
        XCTAssertEqual(s.running.count, PluginLimits.maxLongRunningTasks)
    }

    func testMemoryWatch() {
        let w = MemoryWatch(limit: 100)
        XCTAssertEqual(w.verdict(footprint: 100), .fine)
        XCTAssertEqual(w.verdict(footprint: 101), .overLimit(101))
        XCTAssertEqual(w.verdict(footprint: nil), .processGone)
    }
}

final class StopSequenceTests: XCTestCase {

    func testGraceful() {
        var t = StopSequence(gracefully: true)
        let first = t.start(at: 0)
        XCTAssertEqual(first.0, .sendShutdownRequest)
        XCTAssertEqual(first.nextAt, PluginLimits.shutdownGrace)
        let second = t.advance(at: PluginLimits.shutdownGrace)
        XCTAssertEqual(second.0, .sendTerminate)
        XCTAssertEqual(second.nextAt, PluginLimits.shutdownGrace + PluginLimits.terminateGrace)
        XCTAssertEqual(t.advance(at: second.nextAt!).0, .sendKill)
        XCTAssertEqual(t.advance(at: 100).0, .done)
    }

    func testImmediate() {
        var s = StopSequence(gracefully: false)
        let first = s.start(at: 0)
        XCTAssertEqual(first.0, .sendTerminate)
        XCTAssertEqual(first.nextAt, PluginLimits.terminateGrace)
        XCTAssertEqual(s.advance(at: PluginLimits.terminateGrace).0, .sendKill)
    }

    func testAdvancingTooEarlyDoesNothing() {
        var s = StopSequence(gracefully: true)
        _ = s.start(at: 0)
        let early = s.advance(at: 1)
        XCTAssertEqual(early.0, .sendShutdownRequest)
        XCTAssertEqual(early.nextAt, PluginLimits.shutdownGrace)
    }
}

final class PanelCoalescerTests: XCTestCase {

    func testFirstUpdateIsDueAtOnceThenWaitsForTheRender() {
        var p = PanelCoalescer()
        p.append("Hel")
        XCTAssertEqual(p.takeIfDue(at: 0), PanelSnapshot(markdown: "Hel", truncated: false))
        p.append("lo")
        XCTAssertNil(p.takeIfDue(at: 1), "not drawn yet")
        p.didRender(duration: 0.01, at: 1)
        XCTAssertEqual(p.dueTime(), 1 + PluginLimits.minPanelRefreshInterval)
        XCTAssertNil(p.takeIfDue(at: 1.01))
        XCTAssertEqual(p.takeIfDue(at: 1 + PluginLimits.minPanelRefreshInterval)?.markdown, "Hello")
        p.didRender(duration: 0.01, at: 2)
        XCTAssertNil(p.takeIfDue(at: 10), "nothing new")
        XCTAssertNil(p.dueTime())
    }

    func testNoRenderReportFallsBackAfterTheTimeout() {
        var p = PanelCoalescer()
        p.append("a")
        _ = p.takeIfDue(at: 0)
        p.append("b")
        XCTAssertNil(p.takeIfDue(at: PanelCoalescer.renderAcknowledgementTimeout - 0.01))
        XCTAssertEqual(p.dueTime(), PanelCoalescer.renderAcknowledgementTimeout)
        XCTAssertEqual(p.takeIfDue(at: PanelCoalescer.renderAcknowledgementTimeout)?.markdown, "ab")
    }

    func testSetReplacesAppend() {
        var p = PanelCoalescer()
        p.append("abc")
        p.set("# new")
        p.append("!")
        XCTAssertEqual(p.takeIfDue(at: 0)?.markdown, "# new!")
    }

    func testSlowRendersStretchTheInterval() {
        var p = PanelCoalescer()
        p.append("a")
        _ = p.takeIfDue(at: 0)
        p.didRender(duration: 0.2, at: 0.2)
        p.append("b")
        XCTAssertNil(p.takeIfDue(at: 0.3))
        XCTAssertEqual(p.dueTime(), 0.4)                          // 2 × 0.2 after the render finished
        XCTAssertNotNil(p.takeIfDue(at: 0.4))
    }

    func testStreamingCapThenFullFinal() {
        var p = PanelCoalescer()
        let chunk = String(repeating: "x", count: 100 * 1024)
        for _ in 0..<5 { p.append(chunk) }                       // 500 KB
        let streaming = p.takeIfDue(at: 0)!
        XCTAssertTrue(streaming.truncated)
        XCTAssertEqual(streaming.markdown.utf8.count, PluginLimits.maxPanelBytesWhileStreaming)
        p.didRender(duration: 0.01, at: 0.1)
        // Nothing new arrives, but the final allows more than the streaming cut.
        let final = p.finish()!
        XCTAssertFalse(final.truncated)
        XCTAssertEqual(final.markdown.utf8.count, 500 * 1024)
    }

    func testFinalCap() {
        var p = PanelCoalescer()
        let chunk = String(repeating: "x", count: 100 * 1024)
        for _ in 0..<15 { p.append(chunk) }                      // 1.5 MB
        let final = p.finish()!
        XCTAssertTrue(final.truncated)
        XCTAssertEqual(final.markdown.utf8.count, PluginLimits.maxPanelBytesFinal)
    }

    func testCutNeverSplitsACharacter() {
        var p = PanelCoalescer()
        p.append(String(repeating: "中", count: 200_000))         // 600 KB
        let s = p.takeIfDue(at: 0)!
        XCTAssertTrue(s.truncated)
        XCTAssertEqual(s.markdown.utf8.count % 3, 0)
        XCTAssertLessThanOrEqual(s.markdown.utf8.count, PluginLimits.maxPanelBytesWhileStreaming)
        XCTAssertGreaterThan(s.markdown.utf8.count, PluginLimits.maxPanelBytesWhileStreaming - 3)
    }

    func testSettingTheSameContentAgainSendsNothing() {
        var p = PanelCoalescer()
        p.set("a")
        _ = p.takeIfDue(at: 0)
        p.didRender(duration: 0.01, at: 0.01)
        p.set("a")
        XCTAssertNil(p.takeIfDue(at: 1))
        XCTAssertNil(p.dueTime())
    }

    func testAcquiringTheSameSlotTwice() {
        var s = LongTaskSlots()
        XCTAssertTrue(s.acquire(CallID("a")))
        XCTAssertTrue(s.acquire(CallID("a")))
        XCTAssertEqual(s.running.count, 1)
    }

    func testFinishWithNothingPending() {
        var p = PanelCoalescer()
        XCTAssertNil(p.finish())
        p.append("a")
        _ = p.takeIfDue(at: 0)
        XCTAssertNil(p.finish())                                  // already shown in full
    }
}
