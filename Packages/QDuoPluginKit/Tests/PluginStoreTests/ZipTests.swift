import XCTest
import PluginTestSupport
import PluginModel
@testable import PluginStore

final class ZipArchiveTests: XCTestCase {

    private func extractAll(_ data: Data) throws -> [String: Data] {
        let zip = try ZipArchive(data: data)
        var budget = PluginLimits.maxPackageBytes
        var out: [String: Data] = [:]
        for e in zip.entries where !e.isDirectory { out[e.path] = try zip.extract(e, from: data, budget: &budget) }
        return out
    }

    private func problem(_ data: Data) -> ZipProblem? {
        do { _ = try ZipArchive(data: data); return nil } catch { return error as? ZipProblem }
    }

    // MARK: Real archives

    func testZipCommandArchive() throws {
        let files = try extractAll(fixture("zip-made.qduoplugin"))
        XCTAssertEqual(Set(files.keys), ["qduo-plugin.json", "main.js", "icon.png", "README.md"])
        XCTAssertTrue(String(decoding: files["main.js"]!, as: UTF8.self).contains("toUpperCase"))
        XCTAssertEqual(files["README.md"]?.count, 1330)                 // deflated, 96% compression
    }

    /// Made by ditto — what Finder's Compress uses: a top-level folder, __MACOSX
    /// AppleDouble entries, data descriptors.
    func testDittoArchiveSkipsMacNoise() throws {
        let files = try extractAll(fixture("ditto-made.qduoplugin"))
        XCTAssertTrue(files.keys.allSatisfy { $0.hasPrefix("com.example.zipped/") })
        XCTAssertFalse(files.keys.contains { $0.contains("__MACOSX") || $0.hasSuffix(".DS_Store") })
        XCTAssertNotNil(files["com.example.zipped/qduo-plugin.json"])
    }

    func testCRC32() {
        XCTAssertEqual(CRC32.checksum(Data("123456789".utf8)), 0xCBF4_3926)
        XCTAssertEqual(CRC32.checksum(Data()), 0)
    }

    // MARK: Hand-made bad archives

    func testUnsafePaths() {
        for name in ["../evil.js", "a/../../evil.js", "/etc/evil", "C:\\evil", "a\\..\\evil", "./../x"] {
            var b = TestZipBuilder()
            b.add(name, "x")
            XCTAssertEqual(problem(b.build()), .unsafePath(path: name), name)
        }
    }

    func testSymlinkEntry() {
        var b = TestZipBuilder()
        b.add("link", "/etc/passwd", mode: 0o120777)
        XCTAssertEqual(problem(b.build()), .symlink(path: "link"))
    }

    func testEncryptedEntry() {
        var b = TestZipBuilder()
        b.items.append(.init(name: "secret.js", data: Data("x".utf8), flags: 0x0001))
        XCTAssertEqual(problem(b.build()), .encrypted(path: "secret.js"))
    }

    func testUnsupportedMethod() {
        var b = TestZipBuilder()
        b.items.append(.init(name: "a.js", data: Data("x".utf8), method: 14))   // LZMA
        XCTAssertEqual(problem(b.build()), .unsupportedMethod(path: "a.js", method: 14))
    }

    func testZip64AndMultiDisk() {
        var b = TestZipBuilder()
        b.add("a", "x")
        b.zip64Marker = true
        XCTAssertEqual(problem(b.build()), .zip64)
        var c = TestZipBuilder()
        c.add("a", "x")
        c.diskNumber = 1
        XCTAssertEqual(problem(c.build()), .multiDisk)
    }

    func testCaseCollision() {
        var b = TestZipBuilder()
        b.add("Main.js", "a")
        b.add("main.js", "b")
        XCTAssertEqual(problem(b.build()), .caseCollision(path: "main.js", other: "Main.js"))
    }

    func testNotAZipAndTruncated() {
        XCTAssertEqual(problem(Data("hello".utf8)), .notAZip)
        var b = TestZipBuilder()
        b.add("a", "x")
        let full = b.build()
        XCTAssertEqual(problem(full.prefix(full.count - 30)), .notAZip)   // end record cut off
        XCTAssertEqual(problem(Data()), .notAZip)
    }

    func testTooManyFiles() {
        var b = TestZipBuilder()
        for i in 0..<6 { b.add("f\(i)", "x") }
        var limits = ZipArchive.Limits()
        limits.maxFiles = 5
        XCTAssertThrowsError(try ZipArchive(data: b.build(), limits: limits)) {
            XCTAssertEqual($0 as? ZipProblem, .tooManyFiles(limit: 5))
        }
    }

    func testDeclaredSizeOverLimit() {
        var b = TestZipBuilder()
        b.add("big", String(repeating: "x", count: 1000))
        var limits = ZipArchive.Limits()
        limits.maxTotalBytes = 999
        XCTAssertThrowsError(try ZipArchive(data: b.build(), limits: limits)) {
            XCTAssertEqual($0 as? ZipProblem, .tooLarge(limit: 999))
        }
    }

    func testExtractionBudgetCountsRealBytes() throws {
        var b = TestZipBuilder()
        b.add("a", String(repeating: "x", count: 100))
        let data = b.build()
        let zip = try ZipArchive(data: data)
        var budget: UInt64 = 50
        XCTAssertThrowsError(try zip.extract(zip.entries[0], from: data, budget: &budget)) {
            XCTAssertEqual($0 as? ZipProblem, .tooLarge(limit: 50))
        }
    }

    func testCRCMismatch() throws {
        var b = TestZipBuilder()
        b.items.append(.init(name: "a.js", data: Data("x".utf8), crcOverride: 0xDEAD_BEEF))
        let data = b.build()
        let zip = try ZipArchive(data: data)
        var budget = PluginLimits.maxPackageBytes
        XCTAssertThrowsError(try zip.extract(zip.entries[0], from: data, budget: &budget)) {
            XCTAssertEqual($0 as? ZipProblem, .crcMismatch(path: "a.js"))
        }
    }

    func testExtractedModeKeepsExecuteDropsSetuid() {
        func entry(_ mode: UInt16?) -> ZipArchive.Entry {
            .init(path: "x", isDirectory: false, uncompressedSize: 0, compressedSize: 0, method: 0, crc32: 0,
                  unixMode: mode, localHeaderOffset: 0)
        }
        XCTAssertEqual(ZipArchive.extractedMode(for: entry(0o100755)), 0o755)
        XCTAssertEqual(ZipArchive.extractedMode(for: entry(0o104755)), 0o755)   // setuid dropped
        XCTAssertEqual(ZipArchive.extractedMode(for: entry(0o102755)), 0o755)   // setgid dropped
        XCTAssertEqual(ZipArchive.extractedMode(for: entry(0o100600)), 0o600)
        XCTAssertEqual(ZipArchive.extractedMode(for: entry(nil)), 0o644)        // not recorded
    }

    func testDirectoriesAreEntries() throws {
        var b = TestZipBuilder()
        b.items.append(.init(name: "dist/", data: Data(), unixMode: 0o040755))
        b.add("dist/main.js", "x")
        let zip = try ZipArchive(data: b.build())
        XCTAssertEqual(zip.entries.map(\.isDirectory), [true, false])
    }

    // MARK: Damage found while extracting

    private func extractProblem(_ b: TestZipBuilder) -> ZipProblem? {
        let data = b.build()
        do {
            let zip = try ZipArchive(data: data)
            var budget = PluginLimits.maxPackageBytes
            for e in zip.entries where !e.isDirectory { _ = try zip.extract(e, from: data, budget: &budget) }
            return nil
        } catch { return error as? ZipProblem }
    }

    func testDeflatedEntryRoundTrips() {
        var b = TestZipBuilder()
        b.items.append(.init(name: "a.js", data: Data(String(repeating: "abc", count: 500).utf8), deflate: true))
        XCTAssertNil(extractProblem(b))
    }

    func testDeflateProducingMoreThanDeclared() {
        // A bomb's trick: the header says 10 bytes, the stream inflates to 1500.
        var b = TestZipBuilder()
        b.items.append(.init(name: "a.js", data: Data(String(repeating: "abc", count: 500).utf8), deflate: true, declaredSizeOverride: 10))
        XCTAssertEqual(extractProblem(b), .sizeMismatch(path: "a.js"))
    }

    func testCorruptDeflateStream() {
        var b = TestZipBuilder()
        b.items.append(.init(name: "a.js", data: Data("hello".utf8), deflate: true, storedBytesOverride: Data([0xFF, 0xFF, 0xFF, 0xFF])))
        XCTAssertEqual(extractProblem(b), .corruptData(path: "a.js"))
    }

    func testEntryRunningPastTheEnd() {
        var b = TestZipBuilder()
        b.add("a.js", "hello")
        var data = b.build()
        // Make the central directory claim a far larger compressed size.
        let cd = data.range(of: Data([0x50, 0x4B, 0x01, 0x02]))!.lowerBound
        data.replaceSubrange((cd + 20)..<(cd + 24), with: withUnsafeBytes(of: UInt32(1_000_000).littleEndian) { Data($0) })
        do {
            let zip = try ZipArchive(data: data)
            var budget = PluginLimits.maxPackageBytes
            XCTAssertThrowsError(try zip.extract(zip.entries[0], from: data, budget: &budget)) {
                XCTAssertEqual($0 as? ZipProblem, .truncated)
            }
        } catch { XCTAssertEqual(error as? ZipProblem, .truncated) }
    }

    func testDuplicateNames() {
        var b = TestZipBuilder()
        b.add("main.js", "a")
        b.add("main.js", "b")
        XCTAssertEqual(problem(b.build()), .caseCollision(path: "main.js", other: "main.js"))
    }

    func testLocalHeaderNameMismatch() {
        var b = TestZipBuilder()
        b.items.append(.init(name: "main.js", data: Data("x".utf8), localNameOverride: "../evil.js"))
        XCTAssertEqual(extractProblem(b), .corruptData(path: "main.js"))
    }

    func testFileAndFolderWithTheSameName() {
        var b = TestZipBuilder()
        b.add("lib", "a file")
        b.add("lib/x.js", "inside a folder of the same name")
        XCTAssertEqual(problem(b.build()), .caseCollision(path: "lib/x.js", other: "lib"))
    }

    func testProblemsBecomeIssues() {
        XCTAssertEqual(ZipProblem.unsafePath(path: "../x").issue.code, .archiveUnsafePath)
        XCTAssertEqual(ZipProblem.symlink(path: "x").issue.code, .archiveSymlink)
        XCTAssertEqual(ZipProblem.encrypted(path: "x").issue.code, .archiveUnsupported)
        XCTAssertEqual(ZipProblem.zip64.issue.code, .archiveUnsupported)
        XCTAssertEqual(ZipProblem.multiDisk.issue.code, .archiveUnsupported)
        XCTAssertEqual(ZipProblem.unsupportedMethod(path: "x", method: 14).issue.code, .archiveUnsupported)
        XCTAssertEqual(ZipProblem.caseCollision(path: "a", other: "A").issue.code, .archiveCaseCollision)
        XCTAssertEqual(ZipProblem.tooLarge(limit: 1).issue.code, .archiveTooLarge)
        XCTAssertEqual(ZipProblem.tooManyFiles(limit: 1).issue.code, .archiveTooManyFiles)
        for p: ZipProblem in [.notAZip, .truncated, .crcMismatch(path: "x"), .sizeMismatch(path: "x"), .corruptData(path: "x")] {
            XCTAssertEqual(p.issue.code, .archiveInvalid)
        }
    }
}

final class SmallStoreHelpersTests: XCTestCase {

    func testSHA256Hex() {
        XCTAssertEqual(SHA256Hex.digest(Data("abc".utf8)),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testDevelopmentWatch() {
        let js = testReader.read(Data(manifestJSON(extra: ["conditions": "conditions.js",
                                                          "actions": [["id": "go", "title": "Go", "icon": "icon.png"]]]).utf8)).manifest!
        XCTAssertEqual(Set(DevelopmentWatch.files(for: js)), ["qduo-plugin.json", "main.js", "conditions.js", "icon.png"])
        let proc = testReader.read(Data(manifestJSON(runtime: "process").utf8)).manifest!
        XCTAssertEqual(DevelopmentWatch.files(for: proc), ["qduo-plugin.json"])
    }

    func testPreferenceMigration() {
        let m = testReader.read(Data(manifestJSON(extra: ["preferences": [
            ["id": "kept", "type": "string", "title": "K"],
            ["id": "retyped", "type": "number", "title": "R", "default": 3],
            ["id": "added", "type": "boolean", "title": "A", "default": true],
            ["id": "newKey", "type": "secret", "title": "S"],
        ]]).utf8)).manifest!
        let (values, removed) = PreferenceMigration.migrate(["kept": "x", "retyped": "not a number", "gone": "y"],
                                                            to: m, previousSecretIDs: ["oldKey", "newKey"])
        XCTAssertEqual(values, ["kept": "x", "retyped": 3, "added": true])
        XCTAssertEqual(removed, ["oldKey"])
    }
}

final class ZipWriterTests: XCTestCase {

    func testRoundTrip() throws {
        let files = [ZipWriter.File(path: "qduo-plugin.json", data: Data("{}".utf8), mode: 0o644),
                     ZipWriter.File(path: "main.py", data: Data(String(repeating: "print(1)\n", count: 200).utf8), mode: 0o755),
                     ZipWriter.File(path: "lib/util.js", data: Data(), mode: 0o644)]
        let data = ZipWriter.archive(files)
        let zip = try ZipArchive(data: data)
        var budget = PluginLimits.maxPackageBytes
        XCTAssertEqual(zip.entries.filter { !$0.isDirectory }.map(\.path), ["lib/util.js", "main.py", "qduo-plugin.json"])
        for f in files {
            let e = zip.entries.first { $0.path == f.path }!
            XCTAssertEqual(try zip.extract(e, from: data, budget: &budget), f.data)
            XCTAssertEqual(ZipArchive.extractedMode(for: e), f.mode)
        }
        XCTAssertEqual(zip.entries.first { $0.path == "main.py" }?.method, 8, "repetitive content is deflated")
    }

    func testDeterministic() {
        let a = ZipWriter.archive([.init(path: "b", data: Data("2".utf8), mode: 0o644), .init(path: "a", data: Data("1".utf8), mode: 0o644)])
        let b = ZipWriter.archive([.init(path: "a", data: Data("1".utf8), mode: 0o644), .init(path: "b", data: Data("2".utf8), mode: 0o644)])
        XCTAssertEqual(a, b)
    }

}
