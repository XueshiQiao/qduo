import XCTest
@testable import PluginModel

final class PermissionsTests: XCTestCase {

    private func perms(_ json: JSONValue) -> Permissions {
        let (p, issues) = Permissions.read(json, path: "permissions", ownURLSchemes: ["qduo"])
        XCTAssertEqual(issues, [])
        return p
    }

    func testMissingIsNone() {
        let (p, issues) = Permissions.read(nil, path: "permissions", ownURLSchemes: [])
        XCTAssertEqual(p, .none)
        XCTAssertEqual(issues, [])
    }

    func testNotAnObject() {
        let (_, issues) = Permissions.read(["ai"], path: "permissions", ownURLSchemes: [])
        XCTAssertEqual(issues, [ValidationIssue(.error, "permissions", .wrongType, ["object", "array"])])
    }

    func testJSONRoundTrip() {
        let original = perms(["network": ["a.com", "*.b.com", "*"], "ai": true, "clipboard": "write",
                              "openURL": ["https"], "context": ["browser", "app"]])
        XCTAssertEqual(perms(original.json), original)
    }

    func testNoneSerializesCompactly() {
        XCTAssertEqual(Permissions.none.json, [:])
    }

    func testAdditionsWhenNothingChanges() {
        let p = perms(["network": ["a.com"], "ai": true])
        XCTAssertTrue(p.additions(in: p).isEmpty)
    }

    func testAdditionsListOnlyWhatIsNew() {
        let old = perms(["network": ["a.com"], "context": ["app"]])
        let new = perms(["network": ["a.com", "b.com"], "ai": true, "clipboard": "write",
                         "openURL": ["obsidian"], "context": ["app", "browser"]])
        let added = old.additions(in: new)
        XCTAssertEqual(added.networkPatterns, [.exact(host: "b.com", port: nil)])
        XCTAssertFalse(added.networkAny)
        XCTAssertTrue(added.ai)
        XCTAssertTrue(added.clipboardWrite)
        XCTAssertEqual(added.openURLSchemes, ["obsidian"])
        XCTAssertEqual(added.context, [.browser])
        XCTAssertFalse(added.isEmpty)
    }

    func testRemovalsAreNotAdditions() {
        let old = perms(["network": ["a.com", "b.com"], "ai": true])
        let new = perms(["network": ["a.com"]])
        XCTAssertTrue(old.additions(in: new).isEmpty)
    }

    func testGoingToAnyHostIsAnAddition() {
        let added = perms(["network": ["a.com"]]).additions(in: perms(["network": ["*"]]))
        XCTAssertTrue(added.networkAny)
        XCTAssertFalse(added.isEmpty)
    }

    func testANewPortIsAnAddition() {
        let added = perms(["network": ["a.com"]]).additions(in: perms(["network": ["a.com:8443"]]))
        XCTAssertEqual(added.networkPatterns, [.exact(host: "a.com", port: 8443)])
    }
}

final class PluginContextTests: XCTestCase {

    func full() -> PluginContext {
        var c = PluginContext(text: "hello", trigger: .selection, modifiers: ["option"], locale: "zh-Hans")
        c.html = "<b>hello</b>"
        c.rtf = "{\\rtf1 hello}"
        c.links = .init(inText: ["https://a.com"], associated: "https://b.com")
        c.app = .init(bundleID: "com.apple.Safari", name: "Safari", windowTitle: "A page")
        c.browser = .init(url: "https://b.com/page", title: "Page")
        c.paths = ["/tmp/x.txt"]
        c.screenshot = "iVBORw0KGgo="
        return c
    }

    func testFilteringKeepsOnlyGrantedFields() {
        let f = full().filtered(by: [.app, .links])
        XCTAssertEqual(f.text, "hello")
        XCTAssertEqual(f.trigger, .selection)
        XCTAssertEqual(f.modifiers, ["option"])
        XCTAssertEqual(f.locale, "zh-Hans")
        XCTAssertNotNil(f.app)
        XCTAssertNotNil(f.links)
        XCTAssertNil(f.html); XCTAssertNil(f.rtf); XCTAssertNil(f.browser); XCTAssertNil(f.paths); XCTAssertNil(f.screenshot)
    }

    func testRichTextGrantCoversBothForms() {
        let f = full().filtered(by: [.richText])
        XCTAssertNotNil(f.html)
        XCTAssertNotNil(f.rtf)
    }

    func testEveryFieldHasAGrant() {
        let f = full().filtered(by: Set(ContextField.allCases))
        XCTAssertEqual(f, full())
    }

    func testTruncationNeverSplitsACharacter() {
        let c = PluginContext(text: "ab👍🏽c", trigger: .selection, locale: "en")   // 👍🏽 is 8 bytes
        let t = c.truncatingText(toUTF8Bytes: 6)
        XCTAssertEqual(t.text, "ab")
        XCTAssertTrue(t.textTruncated)
        let u = c.truncatingText(toUTF8Bytes: 10)
        XCTAssertEqual(u.text, "ab👍🏽")
        XCTAssertTrue(u.textTruncated)
    }

    func testNoTruncationWhenItFits() {
        let c = PluginContext(text: "中文", trigger: .selection, locale: "en")   // 6 bytes
        let t = c.truncatingText(toUTF8Bytes: 6)
        XCTAssertEqual(t.text, "中文")
        XCTAssertFalse(t.textTruncated)
    }

    func testJSONLeavesOutAbsentFields() {
        let c = PluginContext(text: "x", trigger: .hotkey, locale: "en")
        XCTAssertEqual(c.json, ["text": "x", "textTruncated": false, "trigger": "hotkey", "modifiers": [], "locale": "en"])
    }

    func testJSONOfFullContext() {
        let j = full().json
        XCTAssertEqual(j.objectValue?["app"], ["bundleID": "com.apple.Safari", "name": "Safari", "windowTitle": "A page"])
        XCTAssertEqual(j.objectValue?["links"], ["inText": ["https://a.com"], "associated": "https://b.com"])
        XCTAssertEqual(j.objectValue?["browser"], ["url": "https://b.com/page", "title": "Page"])
        XCTAssertEqual(j.objectValue?["paths"], ["/tmp/x.txt"])
        XCTAssertEqual(j.objectValue?["screenshot"], "iVBORw0KGgo=")
        XCTAssertEqual(j.objectValue?["html"], "<b>hello</b>")
        XCTAssertEqual(j.objectValue?["rtf"], "{\\rtf1 hello}")
    }

    func testJSONOmitsNilInsideNestedObjects() {
        var c = PluginContext(text: "x", trigger: .selection, locale: "en")
        c.app = .init(bundleID: "a.b", name: "B", windowTitle: nil)
        c.links = .init(inText: [], associated: nil)
        c.browser = .init(url: "https://x", title: nil)
        XCTAssertEqual(c.json.objectValue?["app"], ["bundleID": "a.b", "name": "B"])
        XCTAssertEqual(c.json.objectValue?["links"], ["inText": []])
        XCTAssertEqual(c.json.objectValue?["browser"], ["url": "https://x"])
    }
}

final class PluginLimitsTests: XCTestCase {
    /// The error codes are part of the protocol; changing one breaks every plugin.
    func testErrorCodesAreStable() {
        XCTAssertEqual(PluginErrorCode.permissionDenied.rawValue, -32001)
        XCTAssertEqual(PluginErrorCode.userCancelled.rawValue, -32002)
        XCTAssertEqual(PluginErrorCode.timedOut.rawValue, -32003)
        XCTAssertEqual(PluginErrorCode.interfaceClosed.rawValue, -32004)
        XCTAssertEqual(PluginErrorCode.callEnded.rawValue, -32005)
        XCTAssertEqual(PluginErrorCode.limitExceeded.rawValue, -32006)
        XCTAssertEqual(PluginErrorCode.notNow.rawValue, -32007)
    }
}


final class ImageHeaderTests: XCTestCase {

    func png(_ w: UInt32, _ h: UInt32) -> Data {
        var d = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52])
        d += withUnsafeBytes(of: w.bigEndian) { Data($0) }
        d += withUnsafeBytes(of: h.bigEndian) { Data($0) }
        d += Data([8, 6, 0, 0, 0, 0, 0, 0, 0])
        return d
    }

    /// SOI, an APP0 segment to skip, a DHT segment (not a frame), then SOF2.
    func jpeg(_ w: UInt16, _ h: UInt16) -> Data {
        var d = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]) + Data(repeating: 0, count: 14)
        d += Data([0xFF, 0xC4, 0x00, 0x04, 0x00, 0x00])
        d += Data([0xFF, 0xC2, 0x00, 0x11, 0x08])
        d += withUnsafeBytes(of: h.bigEndian) { Data($0) }
        d += withUnsafeBytes(of: w.bigEndian) { Data($0) }
        d += Data(repeating: 0, count: 10)
        return d
    }

    func testPNG() {
        let r = ImageHeader.dimensions(of: png(64, 32))
        XCTAssertEqual(r?.format, .png); XCTAssertEqual(r?.width, 64); XCTAssertEqual(r?.height, 32)
    }

    func testJPEGSkipsNonFrameSegments() {
        let r = ImageHeader.dimensions(of: jpeg(5000, 300))
        XCTAssertEqual(r?.format, .jpeg); XCTAssertEqual(r?.width, 5000); XCTAssertEqual(r?.height, 300)
    }

    func testHugeDeclaredCanvas() {
        // A 100-byte file may claim a 50,000 × 50,000 canvas.
        XCTAssertEqual(ImageHeader.dimensions(of: png(50_000, 50_000))?.width, 50_000)
    }

    func testRejects() {
        XCTAssertNil(ImageHeader.dimensions(of: Data("GIF89a".utf8)))
        XCTAssertNil(ImageHeader.dimensions(of: png(1, 1).prefix(20)))
        XCTAssertNil(ImageHeader.dimensions(of: jpeg(10, 10).prefix(30)))
        XCTAssertNil(ImageHeader.dimensions(of: Data([0xFF, 0xD8, 0xFF, 0xE0, 0xFF, 0xFF])))   // bogus length
        XCTAssertNil(ImageHeader.dimensions(of: Data()))
    }
}

final class SecretRedactorTests: XCTestCase {

    func testRedactsEveryOccurrence() {
        var r = SecretRedactor()
        r.register("sk-real-123")
        XCTAssertEqual(r.redact("Authorization: Bearer sk-real-123 (sk-real-123)"), "Authorization: Bearer <secret> (<secret>)")
    }

    func testLongestFirst() {
        var r = SecretRedactor()
        r.register("abcd")
        r.register("abcdefgh")
        XCTAssertEqual(r.redact("x abcdefgh y abcd"), "x <secret> y <secret>")
    }

    func testShortValuesAreIgnored() {
        var r = SecretRedactor()
        r.register("abc")
        r.register("")
        XCTAssertEqual(r.redact("abc"), "abc")
    }

    func testJSON() {
        var r = SecretRedactor()
        r.register("s3cr3t-value")
        let v: JSONValue = ["a": "s3cr3t-value", "s3cr3t-value": [1, "pre s3cr3t-value post"], "n": 3]
        XCTAssertEqual(r.redact(v), ["a": "<secret>", "<secret>": [1, "pre <secret> post"], "n": 3])
    }
}
