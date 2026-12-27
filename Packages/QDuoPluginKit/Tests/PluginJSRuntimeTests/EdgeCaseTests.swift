import XCTest
import JavaScriptCore
import PluginModel
import PluginProtocol
@testable import PluginJSRuntime

/// Boundaries found while implementing step 3, block 5 (the JS runtime).
final class HostRuntimeEdgeCaseTests: XCTestCase {

    let grants = Permissions(network: NetworkAllowlist(patterns: [.exact(host: "api.x.com", port: nil)]))

    func text(_ h: HostHarness, _ id: RPCID) -> String? {
        guard case .text(let t)? = h.transport.result(for: id).flatMap({ try? CallResult.parse($0).get() }) else { return nil }
        return t
    }

    func testOtherMessagesFromQDuo() {
        let h = HostHarness()
        _ = h.initialize("module.exports = { actions: { go: () => 'x' } }")
        h.runtime.receive(.request(id: .number(5), method: "plugin.explode", params: nil))
        XCTAssertEqual(h.transport.error(for: .number(5))?.code, -32601)
        h.runtime.receive(.notification(method: "something.new", params: nil))
        h.runtime.receive(.error(id: nil, RPCError(code: 1, message: "m")))
        h.runtime.receive(.response(id: .number(999), result: nil))     // nobody asked
        h.runtime.receive(.notification(method: Method.aiDelta, params: ["request": "s", "text": "x"]))
        h.runtime.receive(.notification(method: Method.callCancel, params: [:]))
        h.runtime.receive(.notification(method: Method.preferencesChanged, params: ["preferences": 3]))
        XCTAssertEqual(text(h, h.run().0), "x")
    }

    func testInitializeTwiceAndBadParams() {
        let h = HostHarness()
        let first = h.initialize("module.exports = {}")
        XCTAssertNotNil(h.transport.result(for: first))
        let again = h.initialize("module.exports = {}")
        XCTAssertEqual(h.transport.error(for: again)?.code, -32600)
        let g = HostHarness()
        g.runtime.receive(.request(id: .number(1), method: Method.initialize, params: ["x": 1]))
        XCTAssertEqual(g.transport.error(for: .number(1))?.code, -32602)
        var p = InitializeParams(apiVersion: 1, qduoVersion: "1", locale: "en", pluginID: PluginID(unchecked: "a.b"),
                                 pluginVersion: "1.0.0", grants: .none, preferences: [:], source: nil)
        g.runtime.receive(.request(id: .number(2), method: Method.initialize, params: p.json))
        XCTAssertEqual(g.transport.error(for: .number(2))?.code, -32602)
        p.source = "throw 1"
        g.runtime.receive(.request(id: .number(3), method: Method.initialize, params: p.json))
        XCTAssertEqual(g.transport.error(for: .number(3))?.message, "1")
    }

    func testBadCallParamsAndReusedCallIDs() {
        let h = HostHarness()
        _ = h.initialize("module.exports = { actions: { go: () => new Promise(() => {}) }, services: { translators: { t: () => 'x' } } }")
        h.runtime.receive(.request(id: .number(1), method: Method.actionRun, params: ["call": "c"]))
        XCTAssertEqual(h.transport.error(for: .number(1))?.code, -32602)
        h.runtime.receive(.request(id: .number(2), method: Method.translate, params: ["call": "c"]))
        XCTAssertEqual(h.transport.error(for: .number(2))?.code, -32602)
        let (_, call) = h.run()
        let ctx = PluginContext(text: "t", trigger: .selection, locale: "en")
        h.runtime.receive(.request(id: .number(3), method: Method.actionRun, params: ActionRunParams(call: call, action: "go", context: ctx, data: nil).json))
        XCTAssertEqual(h.transport.error(for: .number(3))?.code, -32600)
        h.runtime.receive(.request(id: .number(4), method: Method.translate,
                                   params: TranslateParams(call: CallID("t2"), translator: "missing", text: "x", from: "en", to: "zh").json))
        XCTAssertEqual(h.transport.error(for: .number(4))?.code, -32601)
    }

    /// A plugin that replaces JSON.stringify cannot crash the host.
    func testReplacedJSONStringify() {
        let h = HostHarness()
        _ = h.initialize("""
        module.exports = { actions: {
          garbage: (i, qduo) => { JSON.stringify = () => 'not json'; qduo.ui.append('x'); return 'y' },
          empty: () => { JSON.stringify = () => '{}'; throw new Error('e') },
          emptyOK: () => { JSON.stringify = () => '{}'; return 'y' }
        } }
        """)
        XCTAssertEqual(h.transport.error(for: h.run("garbage").0)?.message, "the plugin's answer could not be read")
        XCTAssertEqual(h.transport.notifications("ui.append").first, [:])
        let e = h.transport.error(for: h.run("empty").0)
        XCTAssertEqual(e?.code, -32000)
        XCTAssertEqual(e?.message, "error")
        XCTAssertEqual(h.transport.error(for: h.run("emptyOK").0)?.code, -32603)
    }

    func testPluginErrorWithItsOwnCode() {
        let h = HostHarness()
        _ = h.initialize("module.exports = { actions: { go: () => { const e = new Error('quota'); e.code = 429; throw e } } }")
        let e = h.transport.error(for: h.run().0)
        XCTAssertEqual(e?.code, 429)
        XCTAssertEqual(e?.message, "quota")
    }

    func testInvalidResultObject() {
        let h = HostHarness()
        _ = h.initialize("module.exports = { actions: { go: () => ({ type: 'video' }), arr: () => [1] } }")
        XCTAssertEqual(h.transport.error(for: h.run().0)?.code, -32603)
        XCTAssertTrue(h.transport.error(for: h.run("arr").0)?.message.contains("an array") ?? false)
    }

    func testClearTimeoutAndIntervals() {
        let h = HostHarness()
        _ = h.initialize("""
        module.exports = { actions: { go: () => new Promise(resolve => {
          let n = 0
          const never = setTimeout(() => resolve('wrong'), 10); clearTimeout(never)
          const tick = setInterval(() => { n++; if (n === 3) { clearInterval(tick); resolve('ticks ' + n) } }, 100)
        }) } }
        """)
        let (id, _) = h.run()
        h.scheduler.advance(by: 1)
        XCTAssertEqual(text(h, id), "ticks 3")
    }

    func testErrorInATimerIsLogged() {
        let h = HostHarness()
        _ = h.initialize("module.exports = { actions: { go: () => new Promise(r => { setTimeout(() => { throw new Error('in timer') }, 1); setTimeout(() => r('ok'), 2) }) } }")
        let (id, _) = h.run()
        h.scheduler.advance(by: 1)
        XCTAssertEqual(text(h, id), "ok")
        XCTAssertTrue(h.transport.notifications("log").contains { $0?.objectValue?["message"]?.stringValue?.contains("in timer") ?? false })
    }

    func testFetchRefusals() {
        let h = HostHarness()
        _ = h.initialize("""
        module.exports = { actions: { go: async () => {
          const out = []
          for (const u of ['mailto:a', 'https://bad host/']) {
            try { await fetch(u) } catch (e) { out.push(e.message) }
          }
          try { await fetch('https://api.x.com/', { headers: { 'Sec-Fetch-Site': 'x' } }) } catch (e) { out.push(e.message) }
          const original = JSON.stringify
          JSON.stringify = () => 'oops'
          try { await fetch('https://api.x.com/') } catch (e) { out.push(e.message) }
          JSON.stringify = original
          return out.join('|')
        } } }
        """, grants: grants)
        let t = text(h, h.run().0) ?? ""
        XCTAssertTrue(t.contains("fetch to mailto:a is not allowed"), t)
        XCTAssertTrue(t.contains("sec-fetch-site"), t)
        XCTAssertTrue(t.contains("could not be read"), t)
        XCTAssertTrue(h.network.requests.isEmpty)
    }

    func testFetchBodiesAndResponses() throws {
        let h = HostHarness()
        _ = h.initialize("""
        module.exports = { actions: { go: async () => {
          const a = await fetch(new URL('https://api.x.com/a'), { body: new URLSearchParams({ q: 'a b' }), method: 'post' })
          const b = await fetch({ url: 'https://api.x.com/b' }, { body: new Uint8Array([1, 2, 3]) })
          const c = await fetch('https://api.x.com/c', { body: 'plain' })
          const buf = new Uint8Array(await a.arrayBuffer())
          return [a.status, a.ok, a.headers.get('x-test'), a.redirected, buf.length, await b.text(), (await c.json()).k].join(',')
        } } }
        """, grants: grants)
        let (id, _) = h.run()
        let reqs = h.network.requests
        XCTAssertEqual(reqs.count, 1)
        XCTAssertEqual(reqs[0].request.value(forHTTPHeaderField: "content-type"), "application/x-www-form-urlencoded;charset=UTF-8")
        XCTAssertEqual(reqs[0].request.httpBody, Data("q=a+b".utf8))
        XCTAssertEqual(reqs[0].request.httpMethod, "POST")
        reqs[0].respond(status: 404, headers: ["X-Test": "yes"], body: "abc")
        h.scheduler.advance()
        XCTAssertEqual(h.network.requests[1].request.httpBody, Data([1, 2, 3]))
        h.network.requests[1].respond(body: "bee")
        h.scheduler.advance()
        XCTAssertEqual(h.network.requests[2].request.value(forHTTPHeaderField: "content-type"), "text/plain;charset=UTF-8")
        h.network.requests[2].respond(body: #"{"k":7}"#)
        h.scheduler.advance()
        XCTAssertEqual(text(h, id), "404,false,yes,false,3,bee,7")
    }

    func testRedirectToAHostlessURLAndTransportErrors() {
        let h = HostHarness()
        _ = h.initialize("""
        module.exports = { actions: { go: async () => {
          const out = []
          for (const p of ['a', 'b', 'c']) { try { await fetch('https://api.x.com/' + p) } catch (e) { out.push(e.message) } }
          return out.join('|')
        } } }
        """, grants: grants)
        let (id, _) = h.run()
        _ = h.network.requests[0].redirect(to: URL(string: "file:///etc/passwd")!)
        h.scheduler.advance()
        h.network.requests[1].onComplete(.transport("offline"))
        h.scheduler.advance()
        h.network.requests[2].onComplete(.cancelled)
        h.scheduler.advance()
        let t = text(h, id) ?? ""
        XCTAssertTrue(t.contains("redirect to file:///etc/passwd"), t)
        XCTAssertTrue(t.contains("fetch failed: offline"), t)
        XCTAssertTrue(t.contains("fetch was cancelled"), t)
    }

    func testStreamErrorEndsTheIteration() {
        let h = HostHarness()
        _ = h.initialize("""
        module.exports = { actions: { go: async () => {
          const r = await fetch('https://api.x.com/'); const reader = r.body.getReader()
          try { await reader.read(); await reader.read() } catch (e) { return 'failed: ' + e.message }
        } } }
        """, grants: grants)
        let (id, _) = h.run()
        let req = h.network.requests[0]
        req.onResponse(HTTPURLResponse(url: req.request.url!, statusCode: 200, httpVersion: nil, headerFields: [:])!)
        h.scheduler.advance()
        req.onData(Data("x".utf8))
        req.onComplete(.transport("reset"))
        h.scheduler.advance()
        XCTAssertEqual(text(h, id), "failed: fetch failed: reset")
    }

    func testReaderCancelAndAbortAfterTheResponse() {
        let h = HostHarness()
        _ = h.initialize("""
        module.exports = { actions: { go: async () => {
          const r = await fetch('https://api.x.com/a'); const reader = r.body.getReader(); await reader.cancel()
          const end = await reader.read()
          const ac = new AbortController(); const s = await fetch('https://api.x.com/b', { signal: ac.signal })
          const sr = s.body.getReader(); ac.abort(); ac.abort()
          try { await sr.read(); return 'no' } catch (e) { return String(end.done) + ' ' + e.name }
        } } }
        """, grants: grants)
        let (id, _) = h.run()
        let a = h.network.requests[0]
        a.onResponse(HTTPURLResponse(url: a.request.url!, statusCode: 200, httpVersion: nil, headerFields: [:])!)
        h.scheduler.advance()
        XCTAssertTrue(a.cancelled)
        a.onData(Data("late".utf8))                      // after the cancel: dropped
        h.scheduler.advance()
        let b = h.network.requests[1]
        b.onResponse(HTTPURLResponse(url: b.request.url!, statusCode: 200, httpVersion: nil, headerFields: [:])!)
        h.scheduler.advance()
        XCTAssertEqual(text(h, id), "true AbortError")
    }

    func testAbortedSignalBeforeFetch() {
        let h = HostHarness()
        _ = h.initialize("""
        module.exports = { actions: { go: async () => {
          try { await fetch('https://api.x.com/', { signal: AbortSignal.abort() }) } catch (e) { return e.name }
        } } }
        """, grants: grants)
        XCTAssertEqual(text(h, h.run().0), "AbortError")
        XCTAssertTrue(h.network.requests.isEmpty)
    }

    func testAIStreamFailure() {
        let h = HostHarness()
        _ = h.initialize("""
        module.exports = { actions: { go: async (i, qduo) => {
          const s = qduo.ai.stream({ text: 'q' })
          try { for await (const c of s) {} } catch (e) { return e.name + ' ' + e.code }
        } } }
        """)
        let (id, _) = h.run()
        h.replyError("ai.stream", RPCError(.limitExceeded, "too many"))
        XCTAssertEqual(text(h, id), "LimitExceeded -32006")
    }

    func testUnknownErrorCodeAndMultipleChoice() {
        let h = HostHarness()
        _ = h.initialize("""
        module.exports = { actions: {
          one: async (i, qduo) => { try { await qduo.storage.keys() } catch (e) { return e.name + ' ' + e.code } },
          many: async (i, qduo) => JSON.stringify(await qduo.ui.choose([{ title: 'a', value: 1 }], { multiple: true })),
          missing: async (i, qduo) => String(await qduo.storage.get('nope')) + String(await qduo.secrets.get('nope')),
          misc: async (i, qduo) => { await qduo.storage.delete('k'); qduo.ui.progress(); qduo.ui.notify('t'); qduo.ui.addButton({ title: 't', action: 'a' }); return 'ok' }
        } }
        """)
        let (one, _) = h.run("one")
        h.replyError("storage.keys", RPCError(code: 7, message: "odd"))
        XCTAssertEqual(text(h, one), "QDuoError 7")
        let (many, _) = h.run("many")
        h.reply("ui.choose", [1])
        XCTAssertEqual(text(h, many), "[1]")
        let (missing, _) = h.run("missing")
        h.reply("storage.get", nil)
        h.reply("secrets.get", nil)
        XCTAssertEqual(text(h, missing), "undefinedundefined")
        let (misc, _) = h.run("misc")
        h.reply("storage.delete", nil)
        XCTAssertEqual(text(h, misc), "ok")
    }
}

final class WebAPIEdgeCaseTests: XCTestCase {

    func run(_ body: String) throws -> String {
        let h = HostHarness()
        _ = h.initialize("module.exports = { actions: { go: async () => { \(body) } } }")
        let (id, _) = h.run()
        h.scheduler.advance()
        if let e = h.transport.error(for: id) { return "error: \(e.message)" }
        guard case .text(let t) = try CallResult.parse(XCTUnwrap(h.transport.result(for: id))).get() else { return "" }
        return t
    }

    func testURLs() throws {
        XCTAssertEqual(try run("return new URL('http://U:P@Example.com:8080/a?b#c').href"), "http://U:P@example.com:8080/a?b#c")
        XCTAssertEqual(try run("return new URL('https://a.com:443').href"), "https://a.com/")
        XCTAssertEqual(try run("return new URL('mailto:x@example.com').href + ' ' + new URL('mailto:x@example.com').origin"),
                       "mailto:x@example.com null")
        XCTAssertEqual(try run("return new URL('../b?x=1', 'https://a.com/p/q').href"), "https://a.com/b?x=1")
        XCTAssertEqual(try run("try { new URL('/p', 'not a url') } catch (e) { return e.name }"), "TypeError")
        XCTAssertEqual(try run("try { new URL('no scheme') } catch (e) { return e.name }"), "TypeError")
        XCTAssertEqual(try run("const u = new URL('https://a.com/?a=1'); u.search = '?z=2'; return u.searchParams.get('z') + u.host + u.origin + JSON.stringify(u) + String(u)"),
                       #"2a.comhttps://a.com"https://a.com/?z=2"https://a.com/?z=2"#)
    }

    func testURLSearchParams() throws {
        XCTAssertEqual(try run("""
        const p = new URLSearchParams('?a=1&b=2&a=3&c&d=%E4%B8%AD&e=%ZZ&&')
        const out = [p.get('a'), p.getAll('a').join('+'), p.has('c'), p.get('c'), p.get('d'), p.get('e'), p.get('none'), p.size]
        p.set('a', 'x'); p.delete('b'); p.sort(); out.push(p.toString())
        const seen = []; p.forEach((v, k) => seen.push(k)); out.push(seen.join(''), [...p.keys()].join(''), [...p.values()].length)
        out.push(new URLSearchParams([['k', "it's (ok)!~"]]).toString(), new URLSearchParams(p).toString() === p.toString())
        try { new URLSearchParams([['only']]) } catch (e) { out.push(e.name) }
        return out.join('|')
        """), "1|1+3|true||中|%ZZ||6|a=x&c=&d=%E4%B8%AD&e=%25ZZ|acde|acde|4|k=it%27s+%28ok%29%21%7E|true|TypeError")
    }

    func testTextAndBase64() throws {
        XCTAssertEqual(try run("""
        const e = new TextEncoder(), d = new TextDecoder('utf8')
        const s = 'a¢中😀\\uD800x'
        const back = d.decode(e.encode(s))
        const bad = d.decode(new Uint8Array([0xFF, 0xC0, 0x80, 0xE0, 0x80, 0x80, 0xF0, 0x80, 0x80, 0x80, 0xF4, 0x90, 0x80, 0x80, 0xED, 0xA0, 0x80]))
        const out = [back === 'a¢中😀\\uFFFDx', e.encoding, d.encoding, d.decode(), e.encode().length, [...bad].every(c => c === '\\uFFFD'),
                     d.decode(new Uint8Array([0xD8]).buffer), e.encode('\\uDC00')[0]]
        try { new TextDecoder('latin1') } catch (x) { out.push(x.name) }
        try { btoa('中') } catch (x) { out.push(x.name) }
        try { atob('a') } catch (x) { out.push(x.name) }
        try { atob('a=b=') } catch (x) { out.push(x.name) }
        out.push(atob(' aGk= '), btoa('ab'), btoa(''), atob(btoa('\\xff\\x00')).charCodeAt(0))
        try { d.decode('x') } catch (x) { out.push(x.name) }
        return out.join('|')
        """), "true|utf-8|utf-8||0|true|\u{FFFD}|239|RangeError|InvalidCharacterError|InvalidCharacterError|InvalidCharacterError|hi|YWI=||255|TypeError")
    }

    func testCrypto() throws {
        XCTAssertEqual(try run("""
        const out = []
        const enc = s => new TextEncoder().encode(s)
        const hex = b => Array.from(new Uint8Array(b)).map(x => x.toString(16).padStart(2, '0')).join('')
        for (const a of ['SHA-1', { name: 'sha-384' }, 'SHA-512']) out.push(hex(await crypto.subtle.digest(a, enc('abc'))).slice(0, 8))
        try { await crypto.subtle.digest('MD5', enc('x')) } catch (e) { out.push(e.name) }
        for (const h of ['SHA-1', 'SHA-384', 'SHA-512']) {
          const k = await crypto.subtle.importKey('raw', enc('key'), { name: 'HMAC', hash: { name: h } }, true, ['sign', 'verify'])
          out.push(hex(await crypto.subtle.sign({ name: 'HMAC' }, k, enc('m'))).slice(0, 8))
        }
        const k = await crypto.subtle.importKey('raw', enc('key'), { name: 'HMAC', hash: 'SHA-256' }, false)
        const sig = await crypto.subtle.sign('HMAC', k, enc('m'))
        out.push(await crypto.subtle.verify('HMAC', k, sig, enc('m')), await crypto.subtle.verify('HMAC', k, sig, enc('n')),
                 await crypto.subtle.verify('HMAC', k, new Uint8Array(3), enc('m')))
        try { await crypto.subtle.importKey('jwk', {}, { name: 'HMAC', hash: 'SHA-256' }) } catch (e) { out.push(e.name) }
        try { await crypto.subtle.sign('RSA', k, enc('m')) } catch (e) { out.push(e.name) }
        const odd = await crypto.subtle.importKey('raw', enc('key'), { name: 'HMAC', hash: 'MD5' })
        try { await crypto.subtle.sign('HMAC', odd, enc('m')) } catch (e) { out.push(e.name) }
        try { crypto.getRandomValues(new Float32Array(2)) } catch (e) { out.push(e.name) }
        try { crypto.getRandomValues(new Uint8Array(70000)) } catch (e) { out.push(e.name) }
        try { crypto.subtle.digest('SHA-256', 'text').catch(e => {}); bytes = 1 } catch (e) {}
        out.push(crypto.getRandomValues(new Uint32Array(2)).length)
        return out.join('|')
        """), "a9993e36|cb00753f|ddaf35a1|NotSupportedError|9b33d81d|c7b45659|a6e701b3|true|false|false|NotSupportedError|NotSupportedError|NotSupportedError|TypeError|QuotaExceededError|2")
    }

    func testEventsConsoleAndMicrotasks() throws {
        let h = HostHarness()
        _ = h.initialize("""
        module.exports = { actions: { go: async () => {
          const out = []
          const t = new EventTarget(); const f = () => out.push('f')
          t.addEventListener('x', f); t.addEventListener('x', 'not a function'); t.onx = () => out.push('on')
          t.dispatchEvent({ type: 'x' }); t.removeEventListener('x', f); t.removeEventListener('y', f); t.dispatchEvent({ type: 'x' })
          const c = new AbortController(); c.abort('why')
          out.push(c.signal.reason)
          try { c.signal.throwIfAborted() } catch (e) { out.push(e) }
          new AbortController().signal.throwIfAborted()
          await new Promise(r => queueMicrotask(r))
          const cyc = {}; cyc.self = cyc
          console.debug(undefined, () => 1, Symbol('s'), new TypeError('te'), cyc, 2n)
          out.push(new DOMException().name, new DOMException('m', 'N').name)
          return out.join(',')
        } } }
        """)
        let (id, _) = h.run()
        XCTAssertEqual(h.transport.result(for: id).flatMap { try? CallResult.parse($0).get() }, .text("on,f,on,why,why,Error,N"))
        let debug = h.transport.notifications("log").first { $0?.objectValue?["level"] == "debug" }
        XCTAssertNotNil(debug)
        XCTAssertTrue(debug??.objectValue?["message"]?.stringValue?.hasPrefix("undefined () => 1 Symbol(s) TypeError: te [object Object] 2") ?? false)
    }

    func testHeaders() throws {
        XCTAssertEqual(try run("""
        const h = new Headers([['A', '1'], ['a', '2']]); h.set('B', 'x'); h.delete('nope')
        const copy = new Headers(h); const out = [h.get('a'), h.has('b'), copy.get('B'), h.get('none')]
        const seen = []; h.forEach((v, k) => seen.push(k + '=' + v)); out.push(seen.join(';'), [...h.keys()].join(''), [...h.values()].length, [...h.entries()].length)
        h.delete('A'); out.push(h.has('a'))
        return out.join('|')
        """), "1, 2|true|x||a=1, 2;b=x|ab|2|2|false")
    }

    func testTimerNeedsAFunction() throws {
        XCTAssertEqual(try run("try { setTimeout('code', 1) } catch (e) { return e.message }"), "setTimeout needs a function")
    }
}

final class LimiterAndInspectorEdgeCaseTests: XCTestCase {

    func testInspectorReportsAThrowAtLoad() {
        let r = JSExportInspector.inspect(source: "throw new Error('nope')", path: "main.js", limiter: FakeLimiter())
        XCTAssertEqual(r.issues, [ValidationIssue(.error, "main.js", .scriptError, ["Error: nope"])])
    }

    func testInspectorWithOddExports() {
        XCTAssertEqual(JSExportInspector.inspect(source: "module.exports = 3", path: "main.js", limiter: FakeLimiter()).actions, [])
        XCTAssertEqual(JSExportInspector.inspect(source: "module.exports = { actions: 3, services: 4 }", path: "main.js", limiter: FakeLimiter()).translators, [])
        XCTAssertEqual(JSExportInspector.inspect(source: "module.exports = { services: { translators: { t: () => 1 } } }", path: "main.js", limiter: FakeLimiter()).translators, ["t"])
        XCTAssertEqual(JSExportInspector.conditionFunctions(source: "throw 1", path: "c.js", limiter: FakeLimiter()).issues.map(\.code), [.scriptError])
    }

    func testInspectorReportsATopLevelTimeout() {
        let limiter = FakeLimiter()
        limiter.terminated = true
        let r = JSExportInspector.inspect(source: "throw new Error('stopped')", path: "main.js", limiter: limiter, timeLimit: 0.5)
        XCTAssertEqual(r.issues, [ValidationIssue(.error, "main.js", .scriptError, ["main.js ran for more than 0.5 s while loading"])])
    }

    func testRealLimiterIsAvailable() throws {
        let l = try realLimiterOrSkip()
        XCTAssertTrue(l.isAvailable)
    }
}

final class ConditionRuntimeEdgeCaseTests: XCTestCase {

    let transport = FakeTransport()
    let a = PluginID(unchecked: "com.example.a")

    func testOtherMessagesAreIgnored() {
        let rt = ConditionHostRuntime(transport: transport, limiter: FakeLimiter())
        rt.receive(.response(id: .number(1), result: nil))
        rt.receive(.notification(method: "x", params: nil))
        rt.receive(.request(id: .number(2), method: Method.conditionsLoad, params: ["plugin": "x"]))
        XCTAssertEqual(transport.error(for: .number(2))?.code, -32602)
        XCTAssertFalse(rt.isFinished)
    }

    /// Top-level code that fits the load limit but not the per-call limit: every
    /// function then times out, and the next request gets a fresh try.
    func testHeavyTopLevelCode() throws {
        // The time limit counts CPU time, so the top level spins a counted loop (about
        // 70 ms of CPU: well over the 10 ms evaluation limit, well under the 1 s load
        // limit). A loop timed by Date.now() can end early in CPU terms on a busy machine.
        let rt = ConditionHostRuntime(transport: transport, limiter: try realLimiterOrSkip())
        rt.receive(.request(id: .number(1), method: Method.conditionsLoad, params: ConditionMessages.loadParams(plugin: a, source: """
        let n = 0; for (let i = 0; i < 1e7; i++) n += i
        module.exports = { f: s => true, g: s => true }
        """)))
        XCTAssertNotNil(transport.result(for: .number(1)))
        rt.receive(.request(id: .number(2), method: Method.conditionsEvaluate, params: ConditionMessages.evaluateParams(
            plugin: a, functions: ["f", "g"], selection: ["text": "x", "length": 1, "lines": 1, "scripts": [], "hasLink": false], timeLimit: 0.01)))
        XCTAssertEqual(transport.result(for: .number(2)).flatMap(ConditionMessages.parseEvaluateResult),
                       ["f": .unknown(.timedOut), "g": .unknown(.timedOut)])
    }

    func testFunctionThatThrowsAtLoadInAFreshContext() {
        let limiter = FakeLimiter()
        let rt = ConditionHostRuntime(transport: transport, limiter: limiter)
        rt.receive(.request(id: .number(1), method: Method.conditionsLoad, params: ConditionMessages.loadParams(plugin: a, source: """
        if (globalThis.__second) throw new Error('x'); module.exports = { f: s => true }
        """)))
        // Each evaluation is a fresh context, so the load behaves the same: the
        // module loads and the function runs.
        rt.receive(.request(id: .number(2), method: Method.conditionsEvaluate, params: ConditionMessages.evaluateParams(
            plugin: a, functions: ["f"], selection: ["text": "x", "length": 1, "lines": 1, "scripts": [], "hasLink": false], timeLimit: 0.01)))
        XCTAssertEqual(transport.result(for: .number(2)).flatMap(ConditionMessages.parseEvaluateResult), ["f": .yes])
    }
}
