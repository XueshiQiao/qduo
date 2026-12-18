import XCTest
import PluginTestSupport
import PluginModel
@testable import PluginStore

/// Boundaries found while implementing step 3, block 7 (the plugin store).
final class RecordEdgeCaseTests: XCTestCase {

    var fs: MemoryFileSystem!
    var keys: MemoryKeyStore!
    var store: InstallRecordStore!
    let dir = "/AppSupport/plugins"

    override func setUp() {
        fs = MemoryFileSystem()
        fs.addDirectory(dir)
        keys = MemoryKeyStore()
        store = InstallRecordStore(fileSystem: fs, keys: keys, directory: dir, now: { Date(timeIntervalSince1970: 50) })
    }

    func entryJSON(_ changes: [String: JSONValue]) -> JSONValue {
        var o: [String: JSONValue] = ["version": "1.0.0", "mode": "installed", "location": "/p",
                                      "source": ["kind": "folder", "path": "/s"],
                                      "runtime": ["kind": "js", "main": "main.js"], "granted": [:],
                                      "pinnedFiles": [:], "installedAt": 0]
        for (k, v) in changes { o[k] = v }
        return .object(o)
    }

    func parsedEntry(_ changes: [String: JSONValue]) -> InstalledPlugin? {
        InstallRecord.parse(["sequence": 1, "plugins": ["a.b": entryJSON(changes)]])?.plugins[PluginID(unchecked: "a.b")]
    }

    func testEntriesThisBuildCannotRead() {
        let unreadable: [[String: JSONValue]] = [
            ["runtime": ["kind": "wasm"]],
            ["runtime": ["kind": "process", "command": []]],
            ["runtime": ["kind": "process", "command": ["./a", 3]]],
            ["runtime": "js"],
            ["source": ["kind": "store"]],
            ["source": ["kind": "folder"]],
            ["source": "folder"],
            ["pinnedFiles": ["a": 1]],
            ["granted": ["network": ["https://x/"]]],
            ["version": "1"],
            ["installedAt": "now"],
        ]
        for changes in unreadable {
            XCTAssertNil(parsedEntry(changes), "\(changes)")
        }
        XCTAssertNil(InstallRecord.parse(["sequence": -1, "plugins": [:]]))
        XCTAssertNil(InstallRecord.parse(["sequence": 1, "plugins": []]))
    }

    func testProcessRuntimeWithoutRequires() {
        XCTAssertEqual(parsedEntry(["runtime": ["kind": "process", "command": ["./a"]]])?.runtime,
                       .process(command: ["./a"], requires: []))
    }

    func testSignatureHexRules() {
        let signer = RecordSigner(key: Data(repeating: 1, count: 32))
        let sig = signer.signature(of: ["a": 1])
        XCTAssertEqual(sig.count, 64)
        XCTAssertTrue(signer.verify(["a": 1], signature: sig.uppercased()))
        XCTAssertFalse(signer.verify(["a": 1], signature: String(sig.dropLast())))   // odd length
        XCTAssertFalse(signer.verify(["a": 1], signature: ""))
    }

    func testTwoBackupsInTheSameSecond() throws {
        fs.addFile("\(dir)/installed.json", "garbage")
        let first = try store.backUpTamperedRecord()
        let second = try store.backUpTamperedRecord()
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(fs.text(second), "garbage")
    }

    /// The file was deleted but the key is still there: the key is reused, not
    /// replaced, so a build sharing it keeps working.
    func testDeletedFileReusesTheKey() throws {
        _ = try store.save(InstallRecord())
        let key = keys.key
        try fs.removeItem("\(dir)/installed.json")
        let again = try store.save(InstallRecord())
        XCTAssertEqual(again.sequence, 1)
        XCTAssertEqual(keys.key, key)
    }

    func testSavingOverATamperedRecordIsRefused() throws {
        _ = try store.save(InstallRecord())
        fs.addFile("\(dir)/installed.json", "garbage")
        XCTAssertThrowsError(try store.save(InstallRecord(sequence: 1))) { XCTAssertEqual($0 as? StoreError, .io("the record on disk could not be verified; it must be started over")) }
    }

    func testStartOverWithoutAFile() throws {
        let fresh = try store.startOver()
        XCTAssertEqual(fresh.sequence, 1)
        XCTAssertFalse(fs.nodes.keys.contains { $0.hasSuffix(".bak") })
    }

    func testRepairWhenNothingIsInstalled() throws {
        XCTAssertFalse(try store.repairSequenceIfNeeded())
    }
}

final class StoreEdgeCaseTests: XCTestCase {

    var fs: MemoryFileSystem!
    var stager: PluginStager!
    let plugins = "/AppSupport/plugins"

    override func setUp() {
        fs = MemoryFileSystem()
        fs.addDirectory(plugins)
        var n = 0
        stager = PluginStager(fileSystem: fs, reader: testReader, pluginsDirectory: plugins, randomName: { n += 1; return "s\(n)" })
    }

    func failure(_ source: InstallSource) -> StageFailure? {
        if case .failure(let f) = stager.stage(source) { return f }
        return nil
    }

    func testMissingFolderIsAnIOError() {
        guard case .io? = failure(.folder("/nope")) else { return XCTFail() }
        XCTAssertTrue((try? fs.entries(in: "\(plugins)/.staging"))?.isEmpty ?? true)
    }

    func testArchiveWithFolderEntries() throws {
        var b = TestZipBuilder()
        b.add("qduo-plugin.json", manifestJSON(extra: ["main": "dist/main.js"]))
        b.items.append(.init(name: "dist/", data: Data(), unixMode: 0o040755))
        b.add("dist/main.js", "module.exports={}")
        fs.addFile("/Downloads/p.qduoplugin", b.build())
        let s = try stager.stage(.archive("/Downloads/p.qduoplugin")).get()
        XCTAssertEqual(fs.itemType(at: "\(s.stagingPath)/dist"), .directory)
        XCTAssertNotNil(s.pinnedContents["dist/main.js"])
    }

    func testDamagedEntryInsideAnArchive() {
        var b = TestZipBuilder()
        b.add("qduo-plugin.json", manifestJSON())
        b.items.append(.init(name: "main.js", data: Data("x".utf8), crcOverride: 1))
        fs.addFile("/Downloads/p.qduoplugin", b.build())
        guard case .invalid(let issues)? = failure(.archive("/Downloads/p.qduoplugin")) else { return XCTFail() }
        XCTAssertEqual(issues.map(\.code), [.archiveInvalid])
    }

    func testArchiveWhoseTopFolderHasNoManifest() {
        var b = TestZipBuilder()
        b.add("x/main.js", "module.exports={}")
        fs.addFile("/Downloads/p.qduoplugin", b.build())
        guard case .invalid(let issues)? = failure(.archive("/Downloads/p.qduoplugin")) else { return XCTFail() }
        XCTAssertEqual(issues.map(\.code), [.manifestNotFound])
    }

    func testFolderWithTwoSubfoldersAndNoManifest() {
        fs.addFile("/src/outer/a/qduo-plugin.json", manifestJSON())
        fs.addFile("/src/outer/b/x", "x")
        guard case .invalid(let issues)? = failure(.folder("/src/outer")) else { return XCTFail() }
        XCTAssertEqual(issues.map(\.code), [.manifestNotFound])
    }

    func testWarningsAreKept() throws {
        fs.addFile("/src/p/qduo-plugin.json", manifestJSON(extra: ["homepage": "https://example.com"]))
        fs.addFile("/src/p/main.js", "x")
        let s = try stager.stage(.folder("/src/p")).get()
        XCTAssertEqual(s.warnings.map(\.code), [.unknownField])
    }

    func testFolderOverThePackageLimits() {
        fs.addFile("/src/p/qduo-plugin.json", manifestJSON())
        fs.addFile("/src/p/main.js", Data(count: Int(PluginLimits.maxPackageBytes) - 10))
        fs.addFile("/src/p/more.bin", Data(count: 100))
        guard case .invalid(let issues)? = failure(.folder("/src/p")) else { return XCTFail() }
        XCTAssertEqual(issues.map(\.code), [.archiveTooLarge])
    }

    func testFolderWithTooManyFiles() {
        fs.addFile("/src/p/qduo-plugin.json", manifestJSON())
        fs.addFile("/src/p/main.js", "x")
        for i in 0..<PluginLimits.maxPackageFiles { fs.addFile("/src/p/f/\(i)", "") }
        guard case .invalid(let issues)? = failure(.folder("/src/p")) else { return XCTFail() }
        XCTAssertEqual(issues.map(\.code), [.archiveTooManyFiles])
    }

    /// A symlink inside the folder that stays inside is fine, and its target's
    /// bytes are what get pinned.
    func testSymlinkThatStaysInside() throws {
        fs.addFile("/src/p/qduo-plugin.json", manifestJSON())
        fs.addFile("/src/p/real.js", "module.exports={}")
        fs.addSymlink("/src/p/main.js", to: "real.js")
        let s = try stager.stage(.folder("/src/p")).get()
        XCTAssertEqual(s.pinnedContents["main.js"], Data("module.exports={}".utf8))
    }

    func testMigrationOfChoices() {
        let m = testReader.read(Data(manifestJSON(extra: ["preferences": [
            ["id": "tone", "type": "choice", "title": "T", "values": [["value": "a", "title": "A"], ["value": "b", "title": "B"]], "default": "a"],
            ["id": "note", "type": "text", "title": "N"],
        ]]).utf8)).manifest!
        XCTAssertEqual(PreferenceMigration.migrate(["tone": "b", "note": "hi"], to: m, previousSecretIDs: []).values, ["tone": "b", "note": "hi"])
        XCTAssertEqual(PreferenceMigration.migrate(["tone": "gone", "note": 3], to: m, previousSecretIDs: []).values, ["tone": "a"])
    }

    func testIconProblems() {
        XCTAssertNil(PackageFiles.iconProblem(makePNG(width: 1024, height: 1024)))
        XCTAssertNotNil(PackageFiles.iconProblem(makePNG(width: 16, height: 1025)))
    }

    func testCommonFolder() {
        XCTAssertEqual(ZipLayout.commonFolder(["a/qduo-plugin.json", "a/main.js"]), "a/")
        XCTAssertEqual(ZipLayout.commonFolder(["qduo-plugin.json", "a/main.js"]), "")
        XCTAssertEqual(ZipLayout.commonFolder(["a/qduo-plugin.json", "b/main.js"]), "")
        XCTAssertEqual(ZipLayout.commonFolder([]), "")
    }

    func testVerifierWithAnUnreadableFolderListing() {
        // A JS plugin whose folder exists but cannot be listed.
        final class Unlistable: FileSystemProxy {
            override func entries(in directory: String) throws -> [FileEntry] { throw StoreError.io("denied") }
        }
        let inner = MemoryFileSystem()
        inner.addFile("/p/main.js", "code")
        let entry = InstalledPlugin(id: PluginID(unchecked: "a.b"), version: SemanticVersion("1.0.0")!, mode: .installed,
                                    location: "/p", source: .folder(path: "/s"), runtime: .js(main: "main.js"),
                                    granted: .none, pinnedFiles: ["main.js": SHA256Hex.digest(Data("code".utf8))], installedAt: 0)
        XCTAssertEqual(LaunchVerifier().verify(entry, fileSystem: Unlistable(inner)).failure, .io("io(\"denied\")"))
        final class Unreadable: FileSystemProxy {
            override func contents(of path: String) throws -> Data { throw StoreError.io("denied") }
        }
        XCTAssertEqual(LaunchVerifier().verify(entry, fileSystem: Unreadable(inner)).failure, .io("io(\"denied\")"))
    }
}

final class ZipEdgeCaseTests: XCTestCase {

    func testNonUnixArchiveHasNoMode() throws {
        var b = TestZipBuilder()
        b.items.append(.init(name: "a.js", data: Data("x".utf8), unixMode: nil, versionMadeBy: 0x0014))
        let zip = try ZipArchive(data: b.build())
        XCTAssertNil(zip.entries[0].unixMode)
        XCTAssertEqual(ZipArchive.extractedMode(for: zip.entries[0]), 0o644)
    }

    func testUnixArchiveWithoutMode() throws {
        var b = TestZipBuilder()
        b.items.append(.init(name: "a.js", data: Data("x".utf8), unixMode: nil))
        XCTAssertNil(try ZipArchive(data: b.build()).entries[0].unixMode)
    }

    func testLargeDeflatedEntry() throws {
        // More than one 64 KB output buffer.
        let big = Data((0..<300_000).map { UInt8($0 % 251) })
        let data = ZipWriter.archive([.init(path: "big.bin", data: big, mode: 0o644)])
        let zip = try ZipArchive(data: data)
        var budget = PluginLimits.maxPackageBytes
        XCTAssertEqual(try zip.extract(zip.entries[0], from: data, budget: &budget), big)
        XCTAssertEqual(budget, PluginLimits.maxPackageBytes - 300_000)
    }

    func testInflateOfNothingIsDamaged() {
        XCTAssertNil(Inflate.raw(Data(), limit: 10))
    }

    func testTruncatedStream() throws {
        let full = try (Data(String(repeating: "abcdef", count: 1000).utf8) as NSData).compressed(using: .zlib) as Data
        XCTAssertNil(Inflate.raw(full.prefix(full.count / 2), limit: 100_000))
    }

    func testArchiveWithAComment() throws {
        var b = TestZipBuilder()
        b.add("a", "x")
        var data = b.build()
        // Give the end record a 5-byte comment.
        data.replaceSubrange((data.count - 2)..<data.count, with: Data([5, 0]))
        data += Data("hello".utf8)
        XCTAssertEqual(try ZipArchive(data: data).entries.count, 1)
    }

    func testCentralDirectoryOutsideTheFile() {
        var b = TestZipBuilder()
        b.add("a", "x")
        var data = b.build()
        data.replaceSubrange((data.count - 6)..<(data.count - 2), with: withUnsafeBytes(of: UInt32(9999).littleEndian) { Data($0) })
        XCTAssertThrowsError(try ZipArchive(data: data)) { XCTAssertEqual($0 as? ZipProblem, .truncated) }
    }

    func testEntryCountLargerThanTheDirectory() {
        var b = TestZipBuilder()
        b.add("a", "x")
        var data = b.build()
        // Claim two entries while there is one.
        data.replaceSubrange((data.count - 14)..<(data.count - 10), with: Data([2, 0, 2, 0]))
        XCTAssertThrowsError(try ZipArchive(data: data)) { XCTAssertEqual($0 as? ZipProblem, .truncated) }
    }

    func testZip64Locator() {
        var b = TestZipBuilder()
        b.add("a", "x")
        var data = b.build()
        let end = data.count - 22
        var locator = withUnsafeBytes(of: UInt32(0x0706_4b50).littleEndian) { Data($0) }
        locator += Data(count: 16)
        data.insert(contentsOf: locator, at: end)
        XCTAssertThrowsError(try ZipArchive(data: data)) { XCTAssertEqual($0 as? ZipProblem, .zip64) }
    }

    func testZip64SizesInAnEntry() {
        var b = TestZipBuilder()
        b.items.append(.init(name: "a", data: Data("x".utf8), declaredSizeOverride: 0xFFFF_FFFF))
        XCTAssertThrowsError(try ZipArchive(data: b.build())) { XCTAssertEqual($0 as? ZipProblem, .zip64) }
    }

    func testLocalHeaderMissing() throws {
        var b = TestZipBuilder()
        b.add("a", "x")
        var data = b.build()
        data[0] = 0
        let zip = try ZipArchive(data: data)
        var budget = PluginLimits.maxPackageBytes
        XCTAssertThrowsError(try zip.extract(zip.entries[0], from: data, budget: &budget)) {
            XCTAssertEqual($0 as? ZipProblem, .corruptData(path: "a"))
        }
        let entry = ZipArchive.Entry(path: "a", isDirectory: false, uncompressedSize: 1, compressedSize: 1, method: 0,
                                     crc32: 0, unixMode: nil, localHeaderOffset: 999_999)
        XCTAssertThrowsError(try zip.extract(entry, from: data, budget: &budget)) { XCTAssertEqual($0 as? ZipProblem, .truncated) }
    }

    func testMoreUnsafeNames() {
        XCTAssertFalse(ZipArchive.isSafe(""))
        XCTAssertFalse(ZipArchive.isSafe("a\u{0}b"))
        XCTAssertTrue(ZipArchive.isSafe("a/b.js"))
    }

    func testFolderThenFileOfTheSameName() {
        var b = TestZipBuilder()
        b.add("lib/x.js", "x")
        b.add("LIB", "a file")
        XCTAssertThrowsError(try ZipArchive(data: b.build())) {
            XCTAssertEqual($0 as? ZipProblem, .caseCollision(path: "LIB", other: "lib/x.js"))
        }
    }
}

/// Forwards everything to a MemoryFileSystem; subclasses override one call to fail.
class FileSystemProxy: FileSystem {
    let inner: MemoryFileSystem
    init(_ inner: MemoryFileSystem) { self.inner = inner }
    func contents(of path: String) throws -> Data { try inner.contents(of: path) }
    func size(of path: String) throws -> UInt64 { try inner.size(of: path) }
    func write(_ data: Data, to path: String) throws { try inner.write(data, to: path) }
    func entries(in directory: String) throws -> [FileEntry] { try inner.entries(in: directory) }
    func itemType(at path: String) -> ItemType? { inner.itemType(at: path) }
    func createDirectory(_ path: String) throws { try inner.createDirectory(path) }
    func removeItem(_ path: String) throws { try inner.removeItem(path) }
    func moveItem(from: String, to: String) throws { try inner.moveItem(from: from, to: to) }
    func copyItem(from: String, to: String) throws { try inner.copyItem(from: from, to: to) }
    func resolvingSymlinks(_ path: String) -> String { inner.resolvingSymlinks(path) }
    func isExecutable(_ path: String) -> Bool { inner.isExecutable(path) }
    func setPermissions(_ path: String, posix: UInt16) throws { try inner.setPermissions(path, posix: posix) }
    func quarantine(of path: String) -> Data? { inner.quarantine(of: path) }
    func setQuarantine(_ value: Data, on path: String) throws { try inner.setQuarantine(value, on: path) }
}

final class StoreRegionEdgeCaseTests: XCTestCase {

    func testNonHexSignature() {
        XCTAssertFalse(RecordSigner(key: Data(repeating: 1, count: 32)).verify(["a": 1], signature: "zz"))
    }

    /// QDuo crashed during an earlier update and left the moved-aside folder.
    func testCommitAfterACrashLeftTheOldFolderAside() throws {
        let fs = MemoryFileSystem()
        let plugins = "/AppSupport/plugins"
        fs.addDirectory(plugins)
        let records = InstallRecordStore(fileSystem: fs, keys: MemoryKeyStore(), directory: plugins, now: { Date() })
        let stager = PluginStager(fileSystem: fs, reader: testReader, pluginsDirectory: plugins, randomName: { "s" })
        let installer = PluginInstaller(fileSystem: fs, records: records, pluginsDirectory: plugins, now: { Date() })
        fs.addFile("/src/p/qduo-plugin.json", manifestJSON())
        fs.addFile("/src/p/main.js", "x")
        fs.addFile("\(plugins)/.com.example.p.old/main.js", "stale")
        let s = try stager.stage(.folder("/src/p")).get()
        _ = try installer.commit(s, granted: .none, record: InstallRecord())
        XCTAssertNil(fs.itemType(at: "\(plugins)/.com.example.p.old"))
        XCTAssertEqual(fs.text("\(plugins)/com.example.p/main.js"), "x")
    }

    func testSameCommandIsNotAChange() {
        let m = testReader.read(Data(manifestJSON(runtime: "process").utf8)).manifest!
        let entry = InstalledPlugin(id: m.id, version: m.version, mode: .installed, location: "/p", source: .folder(path: "/s"),
                                    runtime: .process(command: ["./main.py"], requires: ["old-tool"]), granted: .none,
                                    pinnedFiles: [:], installedAt: 0)
        XCTAssertEqual(LaunchGate.decide(installed: entry, current: m), .launch, "requires changing is not a widening")
    }

    func testLeftoversWithoutAStagingFolder() {
        let fs = MemoryFileSystem()
        let stager = PluginStager(fileSystem: fs, reader: testReader, pluginsDirectory: "/none", randomName: { "s" })
        stager.removeLeftoverStaging()
        XCTAssertNil(fs.itemType(at: "/none/.staging"))
    }

    func testOnlySubfolderWithoutAManifest() {
        let fs = MemoryFileSystem()
        fs.addFile("/src/outer/inner/main.js", "x")
        let stager = PluginStager(fileSystem: fs, reader: testReader, pluginsDirectory: "/plugins", randomName: { "s" })
        guard case .failure(.invalid(let issues)) = stager.stage(.folder("/src/outer")) else { return XCTFail() }
        XCTAssertEqual(issues.map(\.code), [.manifestNotFound])
    }

    func testEntryNameRunningPastTheDirectory() {
        var b = TestZipBuilder()
        b.add("a", "x")
        var data = b.build()
        let cd = data.range(of: Data([0x50, 0x4B, 0x01, 0x02]))!.lowerBound
        data.replaceSubrange((cd + 28)..<(cd + 30), with: Data([0xFF, 0x00]))   // name length 255
        XCTAssertThrowsError(try ZipArchive(data: data)) { XCTAssertEqual($0 as? ZipProblem, .truncated) }
    }
}
