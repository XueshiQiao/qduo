import XCTest
import JavaScriptCore
import PluginModel
import PluginProtocol
@testable import PluginJSRuntime

final class HostRuntimeLoadTests: XCTestCase {

    func testInitializeReportsExports() throws {
        let h = HostHarness()
        let id = h.initialize("""
        module.exports = {
          actions: { go: () => 'x', other: async () => 'y' },
          services: { translators: { deepl: () => 'z' } }
        }
        """)
        let result = try XCTUnwrap(h.transport.result(for: id))
        let parsed = try InitializeResult.parse(result).get()
        XCTAssertEqual(parsed.apiVersion, 1)
        XCTAssertEqual(Set(parsed.actions), ["go", "other"])
        XCTAssertEqual(parsed.translators, ["deepl"])
    }

    /// Only own properties are exports: `toString` on the prototype is not an action.
    func testOnlyOwnPropertiesAreExports() throws {
        let h = HostHarness()
        let id = h.initialize("module.exports = { actions: { go: () => 'x', notAFunction: 3 } }")
        XCTAssertEqual(try InitializeResult.parse(h.transport.result(for: id)!).get().actions, ["go"])
        XCTAssertEqual(h.transport.error(for: h.run("toString").0)?.code, -32601)
        XCTAssertEqual(h.transport.error(for: h.run("constructor").0)?.code, -32601)
        XCTAssertEqual(h.transport.error(for: h.run("__proto__").0)?.code, -32601)
    }

    func testLoadTimeFetchAndTimersAreRefusedAndReported() throws {
        let h = HostHarness()
        let id = h.initialize("""
        fetch('https://api.x.com/').catch(() => {}); setTimeout(() => {}, 10)
        module.exports = { actions: { go: () => 'x' } }
        """, grants: Permissions(network: NetworkAllowlist(patterns: [.exact(host: "api.x.com", port: nil)])))
        XCTAssertTrue(h.network.requests.isEmpty, "nothing leaves while no call is running")
        let r = try InitializeResult.parse(h.transport.result(for: id)!).get()
        XCTAssertEqual(r.loadWarnings.count, 2)
    }

    func testSyntaxErrorIsReported() {
        let h = HostHarness()
        let id = h.initialize("module.exports = { actions: { go: ( } }")
        let e = h.transport.error(for: id)
        XCTAssertEqual(e?.code, -32603)
        XCTAssertTrue(e?.message.contains("SyntaxError") ?? false)
    }

    func testModuleSyntaxGetsAHint() {
        let h = HostHarness()
        let id = h.initialize("export const actions = { go: () => 'x' }")
        XCTAssertTrue(h.transport.error(for: id)?.message.contains("CommonJS") ?? false)
    }

    func testThrowingAtLoadIsReported() {
        let h = HostHarness()
        let id = h.initialize("throw new Error('boom at load')")
        XCTAssertTrue(h.transport.error(for: id)?.message.contains("boom at load") ?? false)
    }

    func testEnvironmentHasNoDangerousGlobals() throws {
        let h = HostHarness()
        _ = h.initialize("""
        module.exports = { actions: { go: () => JSON.stringify({
          wasm: typeof WebAssembly, req: typeof require, proc: typeof process,
          xhr: typeof XMLHttpRequest, ws: typeof WebSocket
        }) } }
        """)
        let (id, _) = h.run()
        let text = try CallResult.parse(h.transport.result(for: id)!).get()
        XCTAssertEqual(text, .text(#"{"wasm":"undefined","req":"undefined","proc":"undefined","xhr":"undefined","ws":"undefined"}"#))
    }

    func testWebAPIsExist() throws {
        let h = HostHarness()
        _ = h.initialize("""
        module.exports = { actions: { go: async () => {
          const u = new URL('https://a.com/p?x=1#h'); u.searchParams.append('y', '2 3')
          const enc = new TextEncoder().encode('中')
          const dec = new TextDecoder().decode(enc)
          const b = btoa('hi'), a = atob(b)
          const id = crypto.randomUUID()
          const rnd = crypto.getRandomValues(new Uint8Array(4)).length
          const d = new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode('abc')))
          const hex = Array.from(d).map(x => x.toString(16).padStart(2, '0')).join('')
          const ac = new AbortController(); ac.abort()
          return JSON.stringify({ href: u.href, bytes: enc.length, dec, b, a, uuid: id.length, rnd, hex, aborted: ac.signal.aborted,
                                  qs: new URLSearchParams({ q: 'a b' }).toString() })
        } } }
        """)
        let (id, _) = h.run()
        guard case .text(let json) = try CallResult.parse(h.transport.result(for: id)!).get() else { return XCTFail() }
        let v = try JSONValue.parse(Data(json.utf8))
        XCTAssertEqual(v.objectValue?["href"], "https://a.com/p?x=1&y=2+3#h")
        XCTAssertEqual(v.objectValue?["bytes"], 3)
        XCTAssertEqual(v.objectValue?["dec"], "中")
        XCTAssertEqual(v.objectValue?["b"], "aGk=")
        XCTAssertEqual(v.objectValue?["a"], "hi")
        XCTAssertEqual(v.objectValue?["uuid"], 36)
        XCTAssertEqual(v.objectValue?["rnd"], 4)
        XCTAssertEqual(v.objectValue?["hex"], "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(v.objectValue?["aborted"], true)
        XCTAssertEqual(v.objectValue?["qs"], "q=a+b")
    }

    func testHMAC() throws {
        let h = HostHarness()
        _ = h.initialize("""
        module.exports = { actions: { go: async () => {
          const key = await crypto.subtle.importKey('raw', new TextEncoder().encode('key'), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign'])
          const sig = new Uint8Array(await crypto.subtle.sign('HMAC', key, new TextEncoder().encode('The quick brown fox jumps over the lazy dog')))
          return Array.from(sig).map(x => x.toString(16).padStart(2, '0')).join('')
        } } }
        """)
        let (id, _) = h.run()
        XCTAssertEqual(try CallResult.parse(h.transport.result(for: id)!).get(),
                       .text("f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8"))
    }
}

final class HostRuntimeCallTests: XCTestCase {

    func result(_ h: HostHarness, _ id: RPCID) -> CallResult? {
        h.transport.result(for: id).flatMap { try? CallResult.parse($0).get() }
    }

    func testStringResultIsText() {
        let h = HostHarness()
        _ = h.initialize("module.exports = { actions: { go: (input) => input.text.toUpperCase() } }")
        let (id, _) = h.run(text: "abc")
        XCTAssertEqual(result(h, id), .text("ABC"))
    }

    func testAsyncAndStructuredResults() {
        let h = HostHarness()
        _ = h.initialize("""
        module.exports = { actions: {
          md: async () => ({ type: 'markdown', text: '**b**' }),
          none: () => null,
          img: () => ({ type: 'image', data: 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAAAAAA', mime: 'image/png', alt: 'x' })
        } }
        """)
        XCTAssertEqual(result(h, h.run("md").0), .markdown("**b**"))
        XCTAssertEqual(result(h, h.run("none").0), .nothing)
        XCTAssertEqual(result(h, h.run("img").0), .image(base64: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAAAAAA", mime: "image/png", alt: "x"))
    }

    func testUndefinedMeansKeepOnlyAfterWritingToThePanel() {
        let h = HostHarness()
        _ = h.initialize("""
        module.exports = { actions: {
          wrote: (input, qduo) => { qduo.ui.append('hi') },
          silent: () => {}
        } }
        """)
        XCTAssertEqual(result(h, h.run("wrote").0), .keep)
        XCTAssertEqual(result(h, h.run("silent").0), .nothing)
    }

    func testThrownErrorsBecomeErrorReplies() {
        let h = HostHarness()
        _ = h.initialize("""
        module.exports = { actions: {
          sync: () => { throw new Error('DeepL returned 403') },
          rejected: async () => { throw new TypeError('bad input') },
          weird: () => { throw 'a string' }
        } }
        """)
        XCTAssertEqual(h.transport.error(for: h.run("sync").0)?.message, "DeepL returned 403")
        XCTAssertEqual(h.transport.error(for: h.run("rejected").0)?.message, "TypeError: bad input")
        XCTAssertEqual(h.transport.error(for: h.run("weird").0)?.message, "a string")
    }

    func testUnsupportedReturnValue() {
        let h = HostHarness()
        _ = h.initialize("module.exports = { actions: { go: () => 42 } }")
        XCTAssertEqual(h.transport.error(for: h.run().0)?.code, -32603)
    }

    func testUnknownAction() {
        let h = HostHarness()
        _ = h.initialize("module.exports = { actions: { go: () => 'x' } }")
        XCTAssertEqual(h.transport.error(for: h.run("nope").0)?.code, -32601)
    }

    func testInputCarriesContextAndData() {
        let h = HostHarness()
        _ = h.initialize("module.exports = { actions: { go: (input, qduo, data) => JSON.stringify([input.text, input.app.bundleID, input.trigger, data.page]) } }")
        let (id, _) = h.run(text: "t", data: ["page": 2]) { $0.app = .init(bundleID: "a.b", name: "B", windowTitle: nil) }
        XCTAssertEqual(result(h, id), .text(#"["t","a.b","selection",2]"#))
    }

    func testRunBeforeInitializeIsRefused() {
        let h = HostHarness()
        XCTAssertEqual(h.transport.error(for: h.run().0)?.code, PluginErrorCode.notNow.rawValue)
    }

    func testUIMessagesCarryTheCallID() {
        let h = HostHarness()
        _ = h.initialize("""
        module.exports = { actions: { go: (input, qduo) => {
          qduo.ui.append('a'); qduo.ui.set('# b'); qduo.ui.progress('working', 0.5)
          qduo.ui.addButton({ title: 'Copy', action: 'copyIt', data: { n: 1 } }); qduo.ui.notify('Done', 'body')
          return 'ok'
        } } }
        """)
        let (_, call) = h.run()
        let c: JSONValue = .string(call.rawValue)
        XCTAssertEqual(h.transport.notifications("ui.append").first, ["call": c, "text": "a"])
        XCTAssertEqual(h.transport.notifications("ui.set").first, ["call": c, "markdown": "# b"])
        XCTAssertEqual(h.transport.notifications("ui.progress").first, ["call": c, "message": "working", "fraction": 0.5])
        XCTAssertEqual(h.transport.notifications("ui.addButton").first, ["call": c, "title": "Copy", "action": "copyIt", "data": ["n": 1]])
        XCTAssertEqual(h.transport.notifications("ui.notify").first, ["call": c, "title": "Done", "body": "body"])
    }

    func testChooseAndInputAwaitQDuo() {
        let h = HostHarness()
        _ = h.initialize("""
        module.exports = { actions: { go: async (input, qduo) => {
          const v = await qduo.ui.choose([{ title: 'A', value: 1 }, { title: 'B', value: 2 }], { title: 'Pick' })
          const s = await qduo.ui.input({ placeholder: 'more?' })
          return `${v}-${s}`
        } } }
        """)
        let (id, _) = h.run()
        XCTAssertFalse(h.transport.answered(id))
        h.reply("ui.choose", [2])
        h.reply("ui.input", "yes")
        XCTAssertEqual(result(h, id), .text("2-yes"))
    }

    func testInputMenusGoOutAndComeBack() {
        let h = HostHarness()
        _ = h.initialize("""
        module.exports = { actions: { go: async (input, qduo) => {
          const a = await qduo.ui.input({ menus: [{ id: 'place', title: 'P', items: [{ title: 'A', value: 'a' }] }] })
          return `${a.text}-${a.menus.place}`
        } } }
        """)
        let (id, _) = h.run()
        XCTAssertEqual(h.transport.requests("ui.input").first?.1?.objectValue?["menus"], [["id": "place", "title": "P", "items": [["title": "A", "value": "a"]]]])
        h.reply("ui.input", ["text": "why", "menus": ["place": "a"]])
        XCTAssertEqual(result(h, id), .text("why-a"))
    }

    func testUserCancelRejectsTheAwait() {
        let h = HostHarness()
        _ = h.initialize("""
        module.exports = { actions: { go: async (input, qduo) => {
          try { await qduo.ui.choose([{ title: 'A', value: 1 }]) } catch (e) { return `caught ${e.name} ${e.code}` }
        } } }
        """)
        let (id, _) = h.run()
        h.replyError("ui.choose", RPCError(.userCancelled, "cancelled"))
        XCTAssertEqual(result(h, id), .text("caught UserCancelled -32002"))
    }

    /// A plugin that ignores the abort signal: the host answers for it, so QDuo
    /// does not have to end the process (and every other call in it).
    func testHostAnswersCancelledWhenThePluginIgnoresIt() {
        let h = HostHarness()
        _ = h.initialize("module.exports = { actions: { go: () => new Promise(() => {}) } }")
        let (id, call) = h.run()
        h.runtime.receive(.notification(method: Method.callCancel, params: ["call": .string(call.rawValue)]))
        h.scheduler.advance(by: PluginHostRuntime.cancelReplyDelay - 0.1)
        XCTAssertFalse(h.transport.answered(id))
        h.scheduler.advance(by: 0.1)
        XCTAssertEqual(h.transport.error(for: id)?.code, PluginErrorCode.userCancelled.rawValue)
        XCTAssertEqual(h.runtime.activeCallCount, 0)
    }

    func testAIComplete() {
        let h = HostHarness()
        _ = h.initialize("""
        module.exports = { actions: { go: async (input, qduo) => (await qduo.ai.complete({ system: 's', text: input.text })).text } }
        """)
        let (id, call) = h.run(text: "q")
        XCTAssertEqual(h.transport.requests("ai.complete").first?.1, ["call": .string(call.rawValue), "system": "s", "text": "q"])
        h.reply("ai.complete", ["text": "answer", "model": "m"])
        XCTAssertEqual(result(h, id), .text("answer"))
    }

    func testAIStreamIsAnAsyncIterator() {
        let h = HostHarness()
        _ = h.initialize("""
        module.exports = { actions: { go: async (input, qduo) => {
          let out = ''
          for await (const chunk of qduo.ai.stream({ text: 'q' })) { out += '[' + chunk.delta + '|' + chunk.text + ']' }
          return out
        } } }
        """)
        let (id, _) = h.run()
        let (rid, _) = h.transport.requests("ai.stream")[0]
        h.runtime.receive(.notification(method: Method.aiDelta, params: AIDelta(request: rid, text: "Hel").json))
        h.runtime.receive(.notification(method: Method.aiDelta, params: AIDelta(request: rid, text: "lo").json))
        h.scheduler.advance()
        h.reply("ai.stream", ["text": "Hello", "model": "m"])
        XCTAssertEqual(result(h, id), .text("[Hel|Hel][lo|Hello]"))
    }

    func testAIStreamRewriteRestartsText() {
        let h = HostHarness()
        _ = h.initialize("""
        module.exports = { actions: { go: async (input, qduo) => {
          const s = qduo.ai.stream({ text: 'q' }); let last = '', restarts = 0
          for await (const chunk of s) { last = chunk.text; if (chunk.restarted) restarts++ }
          return `${last}/${restarts}/${(await s.result).model}`
        } } }
        """)
        let (id, _) = h.run()
        let (rid, _) = h.transport.requests("ai.stream")[0]
        h.runtime.receive(.notification(method: Method.aiDelta, params: AIDelta(request: rid, text: "Hel").json))
        h.runtime.receive(.notification(method: Method.aiDelta, params: AIDelta(request: rid, text: "Bye", reset: true).json))
        h.scheduler.advance()
        h.reply("ai.stream", ["text": "Bye", "model": "m"])
        XCTAssertEqual(result(h, id), .text("Bye/1/m"))
    }

    func testSecretsStorageAndPreferences() {
        let h = HostHarness()
        _ = h.initialize("""
        module.exports = { actions: { go: async (input, qduo) => {
          const k = await qduo.secrets.get('apiKey')
          await qduo.storage.set('n', 5)
          const n = await qduo.storage.get('n')
          return `${k}|${n}|${qduo.preferences.formality}`
        } } }
        """, preferences: ["formality": "more"])
        let (id, call) = h.run()
        XCTAssertEqual(h.transport.requests("secrets.get").first?.1, ["call": .string(call.rawValue), "id": "apiKey"])
        h.reply("secrets.get", "k3y")
        XCTAssertEqual(h.transport.requests("storage.set").first?.1, ["key": "n", "value": 5])
        h.reply("storage.set", nil)
        h.reply("storage.get", 5)
        XCTAssertEqual(result(h, id), .text("k3y|5|more"))
    }

    func testPreferencesChanged() {
        let h = HostHarness()
        _ = h.initialize("module.exports = { actions: { go: (i, qduo) => qduo.preferences.formality } }", preferences: ["formality": "more"])
        h.runtime.receive(.notification(method: Method.preferencesChanged, params: ["preferences": ["formality": "less"]]))
        XCTAssertEqual(result(h, h.run().0), .text("less"))
    }

    func testEffects() {
        let h = HostHarness()
        _ = h.initialize("""
        module.exports = { actions: { go: async (input, qduo) => {
          await qduo.copy('c'); await qduo.openURL('https://a.com', { in: 'preview' }); await qduo.speak('s')
          await qduo.quickLook('/p'); await qduo.revealInFinder('/p'); return 'ok'
        } } }
        """)
        let (id, call) = h.run()
        let c: JSONValue = .string(call.rawValue)
        XCTAssertEqual(h.transport.requests("effect.copy").first?.1, ["call": c, "text": "c"])
        h.reply("effect.copy", nil)
        XCTAssertEqual(h.transport.requests("effect.openURL").first?.1, ["call": c, "url": "https://a.com", "in": "preview"])
        h.reply("effect.openURL", nil)
        h.reply("effect.speak", nil)
        h.reply("effect.quickLook", nil)
        h.reply("effect.revealInFinder", nil)
        XCTAssertEqual(result(h, id), .text("ok"))
    }

    func testConsoleGoesToLog() {
        let h = HostHarness()
        _ = h.initialize("module.exports = { actions: { go: () => { console.log('a', 1, {b: 2}); console.warn('w'); console.error('e'); return '' } } }")
        h.run()
        XCTAssertEqual(h.transport.notifications("log").map { $0?.objectValue?["level"] }, ["info", "warn", "error"])
        XCTAssertEqual(h.transport.notifications("log").first??.objectValue?["message"], #"a 1 {"b":2}"#)
    }

    func testTranslator() {
        let h = HostHarness()
        _ = h.initialize("""
        module.exports = { services: { translators: { deepl: async ({ text, from, to }) => `${text}:${from}:${to}` } } }
        """)
        let id = RPCID.number(1)
        h.runtime.receive(.request(id: id, method: Method.translate,
                                   params: TranslateParams(call: CallID("t1"), translator: "deepl", text: "hi", from: nil, to: "zh").json))
        h.scheduler.advance()
        XCTAssertEqual(h.transport.result(for: id).flatMap { try? CallResult.parse($0).get() }, .text("hi:null:zh"))
    }

    func testTranslatorMustReturnAString() {
        let h = HostHarness()
        _ = h.initialize("module.exports = { services: { translators: { t: () => ({ type: 'markdown', text: 'x' }) } } }")
        let id = RPCID.number(1)
        h.runtime.receive(.request(id: id, method: Method.translate,
                                   params: TranslateParams(call: CallID("t1"), translator: "t", text: "hi", from: "en", to: "zh").json))
        h.scheduler.advance()
        XCTAssertEqual(h.transport.error(for: id)?.code, -32603)
    }

    func testCancelAbortsTheSignal() {
        let h = HostHarness()
        _ = h.initialize("""
        module.exports = { actions: { go: (input) => new Promise((resolve) => {
          input.signal.addEventListener('abort', () => resolve('aborted'))
        }) } }
        """)
        let (id, call) = h.run()
        h.runtime.receive(.notification(method: Method.callCancel, params: ["call": .string(call.rawValue)]))
        h.scheduler.advance()
        XCTAssertEqual(result(h, id), .text("aborted"))
    }

    func testShutdown() {
        let h = HostHarness()
        _ = h.initialize("module.exports = { actions: { go: () => 'x' } }")
        XCTAssertFalse(h.runtime.isFinished)
        h.runtime.receive(.request(id: .number(9), method: Method.shutdown, params: nil))
        XCTAssertEqual(h.transport.result(for: .number(9)), [:])
        XCTAssertTrue(h.runtime.isFinished)
    }

    func testActiveCallCount() {
        let h = HostHarness()
        _ = h.initialize("module.exports = { actions: { go: (i, qduo) => qduo.ui.choose([{ title: 'a', value: 1 }]) } }")
        XCTAssertEqual(h.runtime.activeCallCount, 0)
        h.run()
        XCTAssertEqual(h.runtime.activeCallCount, 1)
        h.reply("ui.choose", [1])
        XCTAssertEqual(h.runtime.activeCallCount, 0)
    }
}

final class HostRuntimeFetchAndTimerTests: XCTestCase {

    func result(_ h: HostHarness, _ id: RPCID) -> CallResult? {
        h.transport.result(for: id).flatMap { try? CallResult.parse($0).get() }
    }

    let grants = Permissions(network: NetworkAllowlist(patterns: [.exact(host: "api.x.com", port: nil)]))

    func testFetchAllowedHost() {
        let h = HostHarness()
        _ = h.initialize("""
        module.exports = { actions: { go: async () => {
          const r = await fetch('https://api.x.com/v1', { method: 'POST', headers: { 'X-K': '1' }, body: JSON.stringify({ a: 1 }) })
          return `${r.status} ${r.ok} ${(await r.json()).answer}`
        } } }
        """, grants: grants)
        let (id, _) = h.run()
        let req = h.network.requests[0]
        XCTAssertEqual(req.request.url?.absoluteString, "https://api.x.com/v1")
        XCTAssertEqual(req.request.httpMethod, "POST")
        XCTAssertEqual(req.request.value(forHTTPHeaderField: "X-K"), "1")
        XCTAssertEqual(req.request.httpBody, Data(#"{"a":1}"#.utf8))
        req.respond(body: #"{"answer":42}"#)
        h.scheduler.advance()
        XCTAssertEqual(result(h, id), .text("200 true 42"))
    }

    func testFetchDeniedHostNeverReachesTheNetwork() {
        let h = HostHarness()
        _ = h.initialize("""
        module.exports = { actions: { go: async () => {
          try { await fetch('https://evil.com/') } catch (e) { return e.name + ': ' + e.message }
        } } }
        """, grants: grants)
        let (id, _) = h.run()
        XCTAssertTrue(h.network.requests.isEmpty)
        guard case .text(let t) = result(h, id) else { return XCTFail() }
        XCTAssertTrue(t.hasPrefix("TypeError"))
        XCTAssertTrue(t.contains("evil.com"))
    }

    func testRedirectsAreCheckedEachHop() {
        let h = HostHarness()
        _ = h.initialize("""
        module.exports = { actions: { go: async () => {
          try { await fetch('https://api.x.com/') ; return 'no' } catch (e) { return 'blocked' }
        } } }
        """, grants: grants)
        let (id, _) = h.run()
        XCTAssertFalse(h.network.requests[0].redirect(to: URL(string: "https://internal.corp/")!))
        h.scheduler.advance()
        XCTAssertEqual(result(h, id), .text("blocked"))
    }

    func testForbiddenHeadersAreRefused() {
        let h = HostHarness()
        _ = h.initialize("""
        module.exports = { actions: { go: async () => {
          const out = []
          for (const name of ['Host', 'Cookie', 'Proxy-Authorization', 'Content-Length']) {
            try { await fetch('https://api.x.com/', { headers: { [name]: 'x' } }); out.push('sent') } catch (e) { out.push(e.name) }
          }
          return out.join(',')
        } } }
        """, grants: grants)
        let (id, _) = h.run()
        XCTAssertTrue(h.network.requests.isEmpty)
        XCTAssertEqual(result(h, id), .text("TypeError,TypeError,TypeError,TypeError"))
    }

    func testStreamingBody() {
        let h = HostHarness()
        _ = h.initialize("""
        module.exports = { actions: { go: async () => {
          const r = await fetch('https://api.x.com/sse'); const reader = r.body.getReader(); let n = 0
          for (;;) { const { done, value } = await reader.read(); if (done) break; n += value.length }
          return String(n)
        } } }
        """, grants: grants)
        let (id, _) = h.run()
        let req = h.network.requests[0]
        req.onResponse(HTTPURLResponse(url: req.request.url!, statusCode: 200, httpVersion: nil, headerFields: [:])!)
        h.scheduler.advance()
        req.onData(Data("abc".utf8)); req.onData(Data("de".utf8))
        h.scheduler.advance()
        req.onComplete(nil)
        h.scheduler.advance()
        XCTAssertEqual(result(h, id), .text("5"))
    }

    func testAbortSignalCancelsTheRequest() {
        let h = HostHarness()
        _ = h.initialize("""
        module.exports = { actions: { go: async () => {
          const ac = new AbortController(); const p = fetch('https://api.x.com/', { signal: ac.signal }); ac.abort()
          try { await p } catch (e) { return e.name }
        } } }
        """, grants: grants)
        let (id, _) = h.run()
        XCTAssertTrue(h.network.requests[0].cancelled)
        XCTAssertEqual(result(h, id), .text("AbortError"))
    }

    func testCancellingTheCallCancelsItsRequests() {
        let h = HostHarness()
        _ = h.initialize("module.exports = { actions: { go: () => fetch('https://api.x.com/').then(() => 'x') } }", grants: grants)
        let (_, call) = h.run()
        h.runtime.receive(.notification(method: Method.callCancel, params: ["call": .string(call.rawValue)]))
        h.scheduler.advance()
        XCTAssertTrue(h.network.requests[0].cancelled)
    }

    func testTimersRunDuringACall() {
        let h = HostHarness()
        _ = h.initialize("module.exports = { actions: { go: () => new Promise(r => setTimeout(() => r('late'), 500)) } }")
        let (id, _) = h.run()
        h.scheduler.advance(by: 0.4)
        XCTAssertNil(result(h, id))
        h.scheduler.advance(by: 0.1)
        XCTAssertEqual(result(h, id), .text("late"))
    }

    func testTimersAreClearedWhenNoCallIsActive() {
        let h = HostHarness()
        _ = h.initialize("""
        let ticks = 0
        module.exports = { actions: {
          start: () => { setInterval(() => { ticks++ }, 100); return 'started' },
          count: () => String(ticks)
        } }
        """)
        h.run("start")
        h.scheduler.advance(by: 10)
        XCTAssertEqual(h.scheduler.livePending, 0, "the interval died with the call")
        XCTAssertEqual(result(h, h.run("count").0), .text("0"))
    }

    /// A request left running when the last call ends is cancelled: plugins work
    /// only while they are being used (docs section 5).
    func testRequestsStillRunningWhenTheLastCallEndsAreCancelled() {
        let h = HostHarness()
        _ = h.initialize("module.exports = { actions: { go: () => { fetch('https://api.x.com/').catch(() => {}); return 'x' } } }", grants: grants)
        h.run()
        XCTAssertEqual(h.runtime.activeCallCount, 0)
        XCTAssertEqual(h.network.requests.count, 1)
        XCTAssertTrue(h.network.requests[0].cancelled)
    }

    func testPendingWorkAtTheEndOfACallIsLogged() {
        let h = HostHarness()
        _ = h.initialize("module.exports = { actions: { go: () => { fetch('https://api.x.com/'); setTimeout(() => {}, 1000); return 'done' } } }", grants: grants)
        h.run()
        let logs = h.transport.notifications("log").compactMap { $0?.objectValue?["message"]?.stringValue }
        XCTAssertTrue(logs.contains { $0.contains("1 fetch") && $0.contains("1 timer") }, "\(logs)")
    }
}

final class ExecutionLimiterTests: XCTestCase {

    func testMissingSymbol() {
        let l = SPIExecutionLimiter(lookup: { _ in nil })
        XCTAssertFalse(l.isAvailable)
        XCTAssertFalse(l.apply(limit: 0.01, to: JSContext()))
    }

    func testRealSymbolStopsAnInfiniteLoop() throws {
        let l = try realLimiterOrSkip()
        let ctx = JSContext()!
        XCTAssertTrue(l.apply(limit: 0.01, to: ctx))
        let start = Date()
        ctx.evaluateScript("while (true) {}")
        XCTAssertNotNil(ctx.exception)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
        XCTAssertTrue(l.consumeTermination(in: ctx))
        XCTAssertFalse(l.consumeTermination(in: ctx), "reported once")
        ctx.exception = nil
        ctx.evaluateScript("throw new Error('plain')")
        XCTAssertFalse(l.consumeTermination(in: ctx), "an ordinary exception is not a termination")
    }
}
