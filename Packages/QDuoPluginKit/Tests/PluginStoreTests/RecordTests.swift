import XCTest
import PluginTestSupport
import PluginModel
@testable import PluginStore

final class InstallRecordTests: XCTestCase {

    func sample() -> InstallRecord {
        let p = InstalledPlugin(id: PluginID(unchecked: "com.example.p"), version: SemanticVersion("1.2.0")!,
                                mode: .installed, location: "/plugins/com.example.p",
                                source: .archive(fileName: "p.qduoplugin"), runtime: .js(main: "main.js"),
                                granted: Permissions(ai: true), pinnedFiles: ["main.js": "ab12", "qduo-plugin.json": "cd34"],
                                installedAt: 1_765_000_000)
        let d = InstalledPlugin(id: PluginID(unchecked: "com.example.dev"), version: SemanticVersion("0.1.0")!,
                                mode: .development, location: "/Users/u/Code/dev", source: .development(path: "/Users/u/Code/dev"),
                                runtime: .process(command: ["./main.py"], requires: ["python3"]), granted: .none, pinnedFiles: [:],
                                installedAt: 1_765_000_100)
        return InstallRecord(sequence: 7, plugins: [p.id: p, d.id: d])
    }

    func testJSONRoundTrip() {
        let r = sample()
        XCTAssertEqual(InstallRecord.parse(r.json), r)
    }

    func testFolderSourceRoundTrip() {
        var r = sample()
        r.plugins[PluginID(unchecked: "com.example.p")]!.source = .folder(path: "/Users/u/p")
        XCTAssertEqual(InstallRecord.parse(r.json), r)
    }

    func testParseRejectsGarbage() {
        XCTAssertNil(InstallRecord.parse("x"))
        XCTAssertNil(InstallRecord.parse(["sequence": "seven", "plugins": [:]]))
        XCTAssertNil(InstallRecord.parse(["sequence": 1, "plugins": ["bad id!": [:]]]))
    }

    func testSignerDetectsAnyChange() {
        let signer = RecordSigner(key: Data(repeating: 1, count: 32))
        let r = sample()
        let sig = signer.signature(of: r.json)
        XCTAssertTrue(signer.verify(r.json, signature: sig))
        var changed = r
        changed.plugins[PluginID(unchecked: "com.example.p")]!.granted = Permissions(ai: true, clipboard: .write)
        XCTAssertFalse(signer.verify(changed.json, signature: sig))
        var older = r
        older.sequence = 6
        XCTAssertFalse(signer.verify(older.json, signature: sig))
        XCTAssertFalse(RecordSigner(key: Data(repeating: 2, count: 32)).verify(r.json, signature: sig))
        XCTAssertFalse(signer.verify(r.json, signature: "not-hex"))
    }

    /// Fields a newer build wrote survive a read and write by this build, so the
    /// two builds sharing the file never break each other's signature.
    func testUnknownFieldsSurvive() throws {
        var json = sample().json.objectValue!
        json["futureTopLevel"] = ["x": 1]
        var plugins = json["plugins"]!.objectValue!
        var entry = plugins["com.example.p"]!.objectValue!
        entry["futureField"] = "kept"
        plugins["com.example.p"] = .object(entry)
        var devEntry = plugins["com.example.dev"]!.objectValue!
        devEntry["mode"] = "sandboxed-preview"                 // a mode this build does not know
        plugins["com.example.dev"] = .object(devEntry)
        plugins["com.example.newer"] = ["formatVersion": 9]    // an entry this build cannot read
        json["plugins"] = .object(plugins)
        let parsed = try XCTUnwrap(InstallRecord.parse(.object(json)))
        XCTAssertEqual(parsed.unknownFields["futureTopLevel"], ["x": 1])
        XCTAssertEqual(parsed.plugins[PluginID(unchecked: "com.example.p")]?.unknownFields["futureField"], "kept")
        XCTAssertNil(parsed.plugins[PluginID(unchecked: "com.example.dev")]?.mode)
        XCTAssertEqual(parsed.plugins[PluginID(unchecked: "com.example.dev")]?.rawMode, "sandboxed-preview")
        XCTAssertNotNil(parsed.unreadableEntries["com.example.newer"])
        XCTAssertEqual(parsed.json, .object(json), "written back exactly as read")
    }

    func testNewKeysAreRandom() {
        XCTAssertEqual(RecordSigner.newKey().count, 32)
        XCTAssertNotEqual(RecordSigner.newKey(), RecordSigner.newKey())
    }

    func testFileNames() {
        XCTAssertEqual(InstallRecordStore.fileName(sharedAccessGroup: true), "installed.json")
        XCTAssertEqual(InstallRecordStore.fileName(sharedAccessGroup: false), "installed-legacy.json")
    }
}

final class InstallRecordStoreTests: XCTestCase {

    var fs: MemoryFileSystem!
    var keys: MemoryKeyStore!
    var store: InstallRecordStore!
    let dir = "/AppSupport/plugins"

    override func setUp() {
        fs = MemoryFileSystem()
        fs.addDirectory(dir)
        keys = MemoryKeyStore()
        store = InstallRecordStore(fileSystem: fs, keys: keys, directory: dir, now: { Date(timeIntervalSince1970: 1_765_000_000) })
    }

    func entry(_ id: String) -> InstalledPlugin {
        InstalledPlugin(id: PluginID(unchecked: id), version: SemanticVersion("1.0.0")!, mode: .installed,
                        location: "\(dir)/\(id)", source: .folder(path: "/src"), runtime: .js(main: "main.js"),
                        granted: .none, pinnedFiles: ["main.js": "00"], installedAt: 0)
    }

    func testEmptyWhenNoFile() {
        XCTAssertEqual(store.load(), .empty)
        XCTAssertNil(keys.key, "the key is made on the first save, not on load")
    }

    func testSaveThenLoad() throws {
        var r = InstallRecord()
        r.plugins[PluginID(unchecked: "a.b")] = entry("a.b")
        let saved = try store.save(r)
        XCTAssertEqual(saved.sequence, 1)
        XCTAssertNotNil(keys.key)
        XCTAssertEqual(keys.sequence, 1)
        XCTAssertEqual(store.load(), .loaded(saved))
        let again = try store.save(saved)
        XCTAssertEqual(again.sequence, 2)
        XCTAssertEqual(keys.sequence, 2)
    }

    func testLoadChangesNothingOnDisk() throws {
        _ = try store.save(InstallRecord(plugins: [PluginID(unchecked: "a.b"): entry("a.b")]))
        fs.addFile("\(dir)/installed.json", "garbage")
        let before = fs.nodes.keys.sorted()
        guard case .tampered(.notARecord) = store.load() else { return XCTFail() }
        XCTAssertEqual(fs.nodes.keys.sorted(), before, "no backup written by load()")
        let backup = try store.backUpTamperedRecord()
        XCTAssertEqual(fs.text(backup), "garbage")
    }

    func testCrashBetweenFileAndKeychainIsRepaired() throws {
        let saved = try store.save(InstallRecord(plugins: [PluginID(unchecked: "a.b"): entry("a.b")]))
        keys.sequence = saved.sequence - 1                  // the keychain write never happened
        XCTAssertEqual(store.load(), .loaded(saved))
        let next = try store.save(saved)
        XCTAssertEqual(keys.sequence, next.sequence)
    }

    func testRepairClosesTheReplayGap() throws {
        let beforeCrash = try store.save(InstallRecord(plugins: [PluginID(unchecked: "a.b"): entry("a.b")]))
        let oldBytes = fs.text("\(dir)/installed.json")!
        let afterCrash = try store.save(InstallRecord(sequence: beforeCrash.sequence, plugins: [:]))
        keys.sequence = afterCrash.sequence - 1           // crashed before the keychain write
        XCTAssertTrue(try store.repairSequenceIfNeeded())
        XCTAssertEqual(keys.sequence, afterCrash.sequence)
        XCTAssertFalse(try store.repairSequenceIfNeeded(), "nothing left to repair")
        fs.addFile("\(dir)/installed.json", oldBytes)      // the pre-crash file put back
        guard case .tampered(.sequenceMismatch) = store.load() else { return XCTFail() }
    }

    func testTwoBehindIsNotACrash() throws {
        let saved = try store.save(InstallRecord(plugins: [PluginID(unchecked: "a.b"): entry("a.b")]))
        keys.sequence = saved.sequence + 1                  // the file is older than the keychain
        XCTAssertEqual(store.load(), .tampered(.sequenceMismatch(file: saved.sequence, keychain: saved.sequence + 1)))
    }

    func testStaleSaveIsRefused() throws {
        let first = try store.save(InstallRecord(plugins: [PluginID(unchecked: "a.b"): entry("a.b")]))
        _ = try store.save(first)                             // someone else saved
        XCTAssertThrowsError(try store.save(first)) { XCTAssertEqual($0 as? StoreError, .staleRecord) }
    }

    func testEditedFileIsTampered() throws {
        _ = try store.save(InstallRecord(plugins: [PluginID(unchecked: "a.b"): entry("a.b")]))
        let path = "\(dir)/installed.json"
        // Change the record (as an agent granting itself a permission would) and
        // keep the old signature.
        var file = try JSONValue.parse(fs.contents(of: path)).objectValue!
        var record = file["record"]!.objectValue!
        record["sequence"] = .number(record["sequence"]!.numberValue!)   // unchanged
        var plugins = record["plugins"]!.objectValue!
        var entry = plugins["a.b"]!.objectValue!
        entry["granted"] = ["ai": true]
        plugins["a.b"] = .object(entry)
        record["plugins"] = .object(plugins)
        file["record"] = .object(record)
        fs.addFile(path, JSONValue.object(file).serialized())
        XCTAssertEqual(store.load(), .tampered(.signatureMismatch))
    }

    func testRecordAddedByAnotherProcessIsTampered() throws {
        // An agent writes its own installed.json without the key.
        fs.addFile("\(dir)/installed.json", #"{"record":{"sequence":1,"plugins":{}},"hmac":"00"}"#)
        keys.key = RecordSigner.newKey()
        keys.sequence = 0
        guard case .tampered = store.load() else { return XCTFail() }
    }

    func testOldRecordPutBackIsTampered() throws {
        let first = try store.save(InstallRecord(plugins: [PluginID(unchecked: "a.b"): entry("a.b")]))
        let oldBytes = fs.text("\(dir)/installed.json")!
        let second = try store.save(InstallRecord(sequence: first.sequence, plugins: [:]))   // uninstalled
        _ = try store.save(second)                                                         // and one more save
        fs.addFile("\(dir)/installed.json", oldBytes)                                       // put back
        guard case .tampered(.sequenceMismatch) = store.load() else { return XCTFail("a valid but outdated record must be refused") }
    }

    func testNotJSONIsTampered() {
        fs.addFile("\(dir)/installed.json", "garbage")
        keys.key = RecordSigner.newKey()
        guard case .tampered = store.load() else { return XCTFail() }
    }

    func testKeychainFailureNeverMakesANewKey() throws {
        _ = try store.save(InstallRecord(plugins: [PluginID(unchecked: "a.b"): entry("a.b")]))
        let original = keys.key
        keys.failReads = true
        guard case .keyUnavailable = store.load() else { return XCTFail() }
        XCTAssertThrowsError(try store.save(InstallRecord()))
        keys.failReads = false
        XCTAssertEqual(keys.key, original)
    }

    func testMissingKeyWithAnExistingFileDoesNotMakeANewKey() throws {
        _ = try store.save(InstallRecord(plugins: [PluginID(unchecked: "a.b"): entry("a.b")]))
        keys.key = nil                 // e.g. a build that cannot see the shared group
        guard case .keyUnavailable = store.load() else { return XCTFail() }
        XCTAssertThrowsError(try store.save(InstallRecord()))
        XCTAssertNil(keys.key, "the record must not be re-keyed behind the user's back")
    }

    func testLegacyBuildsUseTheirOwnFile() throws {
        keys.hasSharedAccessGroup = false
        let legacy = InstallRecordStore(fileSystem: fs, keys: keys, directory: dir, now: { Date() })
        _ = try legacy.save(InstallRecord())
        XCTAssertNotNil(fs.text("\(dir)/installed-legacy.json"))
        XCTAssertNil(fs.text("\(dir)/installed.json"))
    }

    func testStartOver() throws {
        _ = try store.save(InstallRecord(plugins: [PluginID(unchecked: "a.b"): entry("a.b")]))
        keys.key = nil
        let fresh = try store.startOver()
        XCTAssertEqual(fresh.plugins, [:])
        XCTAssertNotNil(keys.key)
        XCTAssertEqual(store.load(), .loaded(fresh))
        XCTAssertTrue(fs.nodes.keys.contains { $0.hasPrefix("\(dir)/installed.json.") && $0.hasSuffix(".bak") })
    }

    func testFailedWriteLeavesTheOldRecord() throws {
        let first = try store.save(InstallRecord(plugins: [PluginID(unchecked: "a.b"): entry("a.b")]))
        fs.failWrites = ["\(dir)/installed.json"]
        XCTAssertThrowsError(try store.save(InstallRecord(sequence: first.sequence, plugins: [:])))
        fs.failWrites = []
        XCTAssertEqual(store.load(), .loaded(first), "the keychain sequence is only bumped after the file is written")
    }
}
