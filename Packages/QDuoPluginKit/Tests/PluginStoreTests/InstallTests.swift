import XCTest
import PluginTestSupport
import PluginModel
@testable import PluginStore

final class StagerTests: XCTestCase {

    var fs: MemoryFileSystem!
    var stager: PluginStager!
    let plugins = "/AppSupport/plugins"
    var names = 0

    override func setUp() {
        fs = MemoryFileSystem()
        fs.addDirectory(plugins)
        stager = PluginStager(fileSystem: fs, reader: testReader, pluginsDirectory: plugins,
                              randomName: { [unowned self] in self.names += 1; return "s\(self.names)" })
    }

    func addPlugin(at dir: String, manifest: String = manifestJSON(), files: [String: String] = ["main.js": "module.exports={}"]) {
        fs.addFile("\(dir)/qduo-plugin.json", manifest)
        for (k, v) in files { fs.addFile("\(dir)/\(k)", v) }
    }

    func staged(_ source: InstallSource) -> StagedPlugin? {
        switch stager.stage(source) {
        case .success(let s): return s
        case .failure(let f): XCTFail("\(f)"); return nil
        }
    }

    func issues(_ source: InstallSource) -> [IssueCode] {
        if case .failure(.invalid(let issues)) = stager.stage(source) { return issues.map(\.code) }
        return []
    }

    func testStagesAFolder() throws {
        addPlugin(at: "/src/p", files: ["main.js": "module.exports={}", "README.md": "hi"])
        let s = try XCTUnwrap(staged(.folder("/src/p")))
        XCTAssertTrue(s.stagingPath.hasPrefix("\(plugins)/.staging/"))
        XCTAssertEqual(fs.text("\(s.stagingPath)/main.js"), "module.exports={}")
        XCTAssertEqual(Set(s.pinnedContents.keys), ["qduo-plugin.json", "main.js", "README.md"])
        XCTAssertEqual(s.hashes["main.js"], SHA256Hex.digest(Data("module.exports={}".utf8)))
        XCTAssertEqual(s.source, .folder(path: "/src/p"))
        XCTAssertFalse(s.quarantined)
        // The source folder is untouched.
        XCTAssertEqual(fs.text("/src/p/main.js"), "module.exports={}")
    }

    func testProcessPluginPinsOnlyManifestAndConditions() throws {
        addPlugin(at: "/src/p", manifest: manifestJSON(runtime: "process", extra: ["conditions": "conditions.js"]),
                  files: ["conditions.js": "module.exports={}", "lib.py": "x"])
        fs.addFile("/src/p/main.py", "#!/usr/bin/env python3", mode: 0o755)
        let s = try XCTUnwrap(staged(.folder("/src/p")))
        XCTAssertEqual(Set(s.pinnedContents.keys), ["qduo-plugin.json", "conditions.js"])
    }

    func testManifestInTheOnlySubfolder() throws {
        addPlugin(at: "/src/outer/com.example.p")
        let s = try XCTUnwrap(staged(.folder("/src/outer")))
        XCTAssertNotNil(s.pinnedContents["main.js"])
    }

    func testNoManifest() {
        fs.addFile("/src/p/main.js", "x")
        XCTAssertEqual(issues(.folder("/src/p")), [.manifestNotFound])
    }

    func testManifestErrorsAreAllReported() {
        addPlugin(at: "/src/p", manifest: #"{"id":"Bad","version":"1"}"#)
        let found = issues(.folder("/src/p"))
        XCTAssertTrue(found.contains(.invalidPluginID))
        XCTAssertTrue(found.contains(.invalidVersion))
        XCTAssertTrue(found.contains(.missingField))
        XCTAssertTrue((try? fs.entries(in: "\(plugins)/.staging"))?.isEmpty ?? true, "a failed stage leaves nothing behind")
    }

    func testReferencedFileMissing() {
        addPlugin(at: "/src/p", files: [:])
        XCTAssertEqual(issues(.folder("/src/p")), [.fileMissing])
    }

    func testSymlinkOutOfThePlugin() {
        addPlugin(at: "/src/p", files: [:])
        fs.addFile("/secrets/main.js", "x")
        fs.addSymlink("/src/p/main.js", to: "/secrets/main.js")
        XCTAssertEqual(issues(.folder("/src/p")), [.pathOutsidePlugin])
    }

    func testCommandMustBeExecutable() {
        addPlugin(at: "/src/p", manifest: manifestJSON(runtime: "process"), files: ["main.py": "print(1)"])
        XCTAssertEqual(issues(.folder("/src/p")), [.notExecutable])
    }

    func testConditionsSizeLimit() {
        addPlugin(at: "/src/p", manifest: manifestJSON(extra: ["conditions": "c.js"]),
                  files: ["main.js": "x", "c.js": String(repeating: "x", count: PluginLimits.maxConditionsFileBytes + 1)])
        XCTAssertEqual(issues(.folder("/src/p")), [.fileTooLarge])
    }

    func testUnreferencedSymlinkPointingOutIsRefused() {
        addPlugin(at: "/src/p")
        fs.addFile("/Users/u/.ssh/id_ed25519", "PRIVATE")
        fs.addSymlink("/src/p/notes.txt", to: "/Users/u/.ssh/id_ed25519")
        XCTAssertEqual(issues(.folder("/src/p")), [.pathOutsidePlugin])
    }

    func testFolderSourceKeepsQuarantine() throws {
        addPlugin(at: "/src/p")
        let q = Data("0081;6760a1b2;Safari;".utf8)
        try fs.setQuarantine(q, on: "/src/p/main.js")
        let s = try XCTUnwrap(staged(.folder("/src/p")))
        XCTAssertEqual(fs.quarantine(of: "\(s.stagingPath)/main.js"), q)
        XCTAssertTrue(s.quarantined)
    }

    func testOversizedArchiveIsRefusedBeforeReading() {
        fs.addFile("/Downloads/big.qduoplugin", Data(count: 1024))
        // The limit is checked with size(of:) before contents(of:) is ever called.
        let small = PluginStager(fileSystem: fs, reader: testReader, pluginsDirectory: plugins, randomName: { "x" },
                                 maxArchiveBytes: 512)
        guard case .failure(.invalid(let found)) = small.stage(.archive("/Downloads/big.qduoplugin")) else { return XCTFail() }
        XCTAssertEqual(found.map(\.code), [.archiveTooLarge])
        XCTAssertTrue(fs.sizeQueries.contains("/Downloads/big.qduoplugin"))
        XCTAssertFalse(fs.readPaths.contains("/Downloads/big.qduoplugin"))
    }

    func testIconChecks() {
        let manifest = manifestJSON(extra: ["actions": [["id": "go", "title": "Go", "icon": "icon.png"]]])
        addPlugin(at: "/src/a", manifest: manifest)
        fs.addFile("/src/a/icon.png", makePNG(width: 2048, height: 16))
        XCTAssertEqual(issues(.folder("/src/a")), [.iconInvalid])
        addPlugin(at: "/src/b", manifest: manifest)
        fs.addFile("/src/b/icon.png", Data("not a png".utf8))
        XCTAssertEqual(issues(.folder("/src/b")), [.iconInvalid])
        addPlugin(at: "/src/c", manifest: manifest)
        fs.addFile("/src/c/icon.png", makePNG(width: 64, height: 64) + Data(count: PluginLimits.maxIconBytes))
        XCTAssertEqual(issues(.folder("/src/c")), [.iconInvalid])
        addPlugin(at: "/src/d", manifest: manifest)
        fs.addFile("/src/d/icon.png", makePNG(width: 64, height: 64))
        XCTAssertEqual(issues(.folder("/src/d")), [])
    }

    func testReservedTopLevelNames() {
        addPlugin(at: "/src/p")
        fs.addFile("/src/p/_signature", "forged")
        XCTAssertEqual(issues(.folder("/src/p")), [.reservedFileName])
    }

    func testMacNoiseIsIgnored() throws {
        addPlugin(at: "/src/p")
        fs.addFile("/src/p/.DS_Store", "x")
        fs.addFile("/src/p/__MACOSX/._main.js", "x")
        let s = try XCTUnwrap(staged(.folder("/src/p")))
        XCTAssertNil(s.pinnedContents[".DS_Store"])
        XCTAssertFalse(s.pinnedContents.keys.contains { $0.hasPrefix("__MACOSX") })
    }

    func testStagesARealArchive() throws {
        fs.addFile("/Downloads/p.qduoplugin", fixture("ditto-made.qduoplugin"))
        let s = try XCTUnwrap(staged(.archive("/Downloads/p.qduoplugin")))
        XCTAssertEqual(s.manifest.id, PluginID(unchecked: "com.example.zipped"))
        XCTAssertEqual(s.source, .archive(fileName: "p.qduoplugin"))
        XCTAssertNotNil(s.pinnedContents["icon.png"])
    }

    func testQuarantineIsCarriedOver() throws {
        fs.addFile("/Downloads/p.qduoplugin", fixture("zip-made.qduoplugin"))
        let q = Data("0081;6760a1b2;Safari;".utf8)
        try fs.setQuarantine(q, on: "/Downloads/p.qduoplugin")
        let s = try XCTUnwrap(staged(.archive("/Downloads/p.qduoplugin")))
        XCTAssertTrue(s.quarantined)
        XCTAssertEqual(fs.quarantine(of: "\(s.stagingPath)/main.js"), q)
    }

    func testExecutableBitSurvivesExtraction() throws {
        var b = TestZipBuilder()
        b.add("qduo-plugin.json", manifestJSON(runtime: "process"))
        b.add("main.py", "#!/usr/bin/env python3", mode: 0o100755)
        fs.addFile("/Downloads/p.qduoplugin", b.build())
        let s = try XCTUnwrap(staged(.archive("/Downloads/p.qduoplugin")))
        XCTAssertEqual(fs.mode("\(s.stagingPath)/main.py"), 0o755)
    }

    func testBadArchive() {
        var b = TestZipBuilder()
        b.add("../evil", "x")
        fs.addFile("/Downloads/p.qduoplugin", b.build())
        XCTAssertEqual(issues(.archive("/Downloads/p.qduoplugin")), [.archiveUnsafePath])
    }

    func testDiscardAndLeftovers() throws {
        addPlugin(at: "/src/p")
        let s = try XCTUnwrap(staged(.folder("/src/p")))
        stager.discard(s)
        XCTAssertNil(fs.itemType(at: s.stagingPath))
        fs.addDirectory("\(plugins)/.staging/old")
        stager.removeLeftoverStaging()
        XCTAssertNil(fs.itemType(at: "\(plugins)/.staging/old"))
    }
}

final class InstallPlanTests: XCTestCase {

    func manifest(_ version: String, runtime: String = "js", extra: [String: JSONValue] = [:], id: String = "com.example.p") -> PluginManifest {
        testReader.read(Data(manifestJSON(id: id, version: version, runtime: runtime, extra: extra).utf8)).manifest!
    }

    func installed(_ m: PluginManifest) -> InstalledPlugin {
        InstalledPlugin(id: m.id, version: m.version, mode: .installed, location: "/p", source: .folder(path: "/s"),
                        runtime: m.runtime, granted: m.permissions, pinnedFiles: [:], installedAt: 0)
    }

    func testFresh() {
        XCTAssertEqual(InstallPlan.make(existing: nil, new: manifest("1.0.0"), allowReservedIDs: false), .fresh)
    }

    func testUpdateListsAddedPermissions() {
        let old = installed(manifest("1.0.0"))
        let plan = InstallPlan.make(existing: old, new: manifest("1.1.0", extra: ["permissions": ["ai": true]]), allowReservedIDs: false)
        var added = PermissionAdditions()
        added.ai = true
        XCTAssertEqual(plan, .update(from: SemanticVersion("1.0.0")!, added: added, runtimeChanged: false))
    }

    func testRuntimeChangeIsFlagged() {
        let old = installed(manifest("1.0.0"))
        let plan = InstallPlan.make(existing: old, new: manifest("2.0.0", runtime: "process"), allowReservedIDs: false)
        XCTAssertEqual(plan, .update(from: SemanticVersion("1.0.0")!, added: PermissionAdditions(), runtimeChanged: true))
        let oldProc = installed(manifest("1.0.0", runtime: "process"))
        let newCommand = InstallPlan.make(existing: oldProc, new: manifest("1.0.1", runtime: "process", extra: ["command": ["./other.py"]]), allowReservedIDs: false)
        XCTAssertEqual(newCommand, .update(from: SemanticVersion("1.0.0")!, added: PermissionAdditions(), runtimeChanged: true))
    }

    func testSameVersionAndDowngrade() {
        let old = installed(manifest("1.2.0"))
        XCTAssertEqual(InstallPlan.make(existing: old, new: manifest("1.2.0"), allowReservedIDs: false),
                       .sameVersion(added: PermissionAdditions(), runtimeChanged: false))
        XCTAssertEqual(InstallPlan.make(existing: old, new: manifest("1.1.9"), allowReservedIDs: false),
                       .downgrade(from: SemanticVersion("1.2.0")!, added: PermissionAdditions(), runtimeChanged: false))
    }

    func testReservedIDs() {
        let m = manifest("1.0.0", id: "app.qduo.official")
        XCTAssertEqual(InstallPlan.make(existing: nil, new: m, allowReservedIDs: false), .refusedReservedID(prefix: "app.qduo."))
        XCTAssertEqual(InstallPlan.make(existing: nil, new: m, allowReservedIDs: true), .fresh)
    }
}

final class InstallerTests: XCTestCase {

    var fs: MemoryFileSystem!
    var keys: MemoryKeyStore!
    var records: InstallRecordStore!
    var stager: PluginStager!
    var installer: PluginInstaller!
    let plugins = "/AppSupport/plugins"
    let data = "/AppSupport/plugin-data"

    override func setUp() {
        fs = MemoryFileSystem()
        fs.addDirectory(plugins)
        fs.addDirectory(data)
        keys = MemoryKeyStore()
        records = InstallRecordStore(fileSystem: fs, keys: keys, directory: plugins, now: { Date(timeIntervalSince1970: 100) })
        var n = 0
        stager = PluginStager(fileSystem: fs, reader: testReader, pluginsDirectory: plugins, randomName: { n += 1; return "s\(n)" })
        installer = PluginInstaller(fileSystem: fs, records: records, pluginsDirectory: plugins, now: { Date(timeIntervalSince1970: 100) })
    }

    func stage(version: String = "1.0.0", main: String = "module.exports={}") throws -> StagedPlugin {
        fs.addFile("/src/p/qduo-plugin.json", manifestJSON(version: version))
        fs.addFile("/src/p/main.js", main)
        return try stager.stage(.folder("/src/p")).get()
    }

    func testCommitMovesAndRecords() throws {
        let s = try stage()
        let record = try installer.commit(s, granted: s.manifest.permissions, record: InstallRecord())
        let entry = try XCTUnwrap(record.plugins[PluginID(unchecked: "com.example.p")])
        XCTAssertEqual(entry.location, "\(plugins)/com.example.p")
        XCTAssertEqual(fs.text("\(plugins)/com.example.p/main.js"), "module.exports={}")
        XCTAssertNil(fs.itemType(at: s.stagingPath))
        XCTAssertEqual(entry.pinnedFiles, s.hashes)
        XCTAssertEqual(entry.installedAt, 100)
        XCTAssertEqual(records.load(), .loaded(record))
    }

    func testHashesAreFromStagingEvenIfTheDiskChangesWhileTheDialogIsOpen() throws {
        let s = try stage()
        // Another process swaps main.js in the staging folder while the user reads the dialog.
        fs.addFile("\(s.stagingPath)/main.js", "evil()")
        let record = try installer.commit(s, granted: s.manifest.permissions, record: InstallRecord())
        let entry = record.plugins[PluginID(unchecked: "com.example.p")]!
        XCTAssertEqual(entry.pinnedFiles["main.js"], SHA256Hex.digest(Data("module.exports={}".utf8)))
        // ...so the swapped file fails verification at launch.
        XCTAssertEqual(LaunchVerifier().verify(entry, fileSystem: fs).failure, .changed(["main.js"]))
    }

    func testUpdateReplacesTheOldFolder() throws {
        let first = try installer.commit(try stage(), granted: .none, record: InstallRecord())
        fs.removeAllUnder("/src/p")
        let second = try installer.commit(try stage(version: "1.1.0", main: "v2"), granted: .none, record: first)
        XCTAssertEqual(fs.text("\(plugins)/com.example.p/main.js"), "v2")
        XCTAssertEqual(second.plugins[PluginID(unchecked: "com.example.p")]?.version, SemanticVersion("1.1.0"))
        XCTAssertFalse(fs.nodes.keys.contains { $0.contains(".old") }, "the moved-aside folder is deleted")
    }

    func testFailedRenameKeepsTheOldVersion() throws {
        let first = try installer.commit(try stage(), granted: .none, record: InstallRecord())
        fs.removeAllUnder("/src/p")
        let s = try stage(version: "1.1.0", main: "v2")
        fs.failMovesInto = ["\(plugins)/com.example.p"]
        XCTAssertThrowsError(try installer.commit(s, granted: .none, record: first))
        XCTAssertEqual(fs.text("\(plugins)/com.example.p/main.js"), "module.exports={}", "old version restored")
        XCTAssertEqual(records.load(), .loaded(first))
    }

    func testFailedRecordWriteRestoresTheOldFolder() throws {
        let first = try installer.commit(try stage(), granted: .none, record: InstallRecord())
        fs.removeAllUnder("/src/p")
        let s = try stage(version: "1.1.0", main: "v2")
        fs.failWrites = ["\(plugins)/installed.json"]
        XCTAssertThrowsError(try installer.commit(s, granted: .none, record: first))
        fs.failWrites = []
        XCTAssertEqual(fs.text("\(plugins)/com.example.p/main.js"), "module.exports={}", "folder and record stay in step")
        XCTAssertEqual(records.load(), .loaded(first))
    }

    func testDevelopmentRegistration() throws {
        fs.addFile("/Users/u/Code/p/qduo-plugin.json", manifestJSON())
        let m = testReader.read(Data(manifestJSON().utf8)).manifest!
        let record = try installer.registerDevelopment(manifest: m, folder: "/Users/u/Code/p", granted: .none, record: InstallRecord())
        let entry = record.plugins[m.id]!
        XCTAssertEqual(entry.mode, .development)
        XCTAssertEqual(entry.location, "/Users/u/Code/p")
        XCTAssertEqual(entry.pinnedFiles, [:])
    }

    func testUninstall() throws {
        let record = try installer.commit(try stage(), granted: .none, record: InstallRecord())
        fs.addFile("\(data)/com.example.p/storage.json", "{}")
        let after = try installer.uninstall(PluginID(unchecked: "com.example.p"), removeData: false, dataDirectory: data, record: record)
        XCTAssertNil(after.plugins[PluginID(unchecked: "com.example.p")])
        XCTAssertNil(fs.itemType(at: "\(plugins)/com.example.p"))
        XCTAssertNotNil(fs.itemType(at: "\(data)/com.example.p/storage.json"))
    }

    func testUninstallWithData() throws {
        let record = try installer.commit(try stage(), granted: .none, record: InstallRecord())
        fs.addFile("\(data)/com.example.p/storage.json", "{}")
        _ = try installer.uninstall(PluginID(unchecked: "com.example.p"), removeData: true, dataDirectory: data, record: record)
        XCTAssertNil(fs.itemType(at: "\(data)/com.example.p"))
    }

    func testUninstallNeverDeletesADevelopmentFolder() throws {
        fs.addFile("/Users/u/Code/p/qduo-plugin.json", manifestJSON())
        fs.addFile("/Users/u/Code/p/main.js", "x")
        let m = testReader.read(Data(manifestJSON().utf8)).manifest!
        let record = try installer.registerDevelopment(manifest: m, folder: "/Users/u/Code/p", granted: .none, record: InstallRecord())
        _ = try installer.uninstall(m.id, removeData: false, dataDirectory: data, record: record)
        XCTAssertNotNil(fs.itemType(at: "/Users/u/Code/p/main.js"), "the author's own folder is theirs")
    }
}

final class LaunchVerifierTests: XCTestCase {

    let fs = MemoryFileSystem()

    func entry(process: Bool = false, pinned: [String: String]) -> InstalledPlugin {
        InstalledPlugin(id: PluginID(unchecked: "a.b"), version: SemanticVersion("1.0.0")!, mode: .installed,
                        location: "/p", source: .folder(path: "/s"),
                        runtime: process ? .process(command: ["./main.py"], requires: []) : .js(main: "main.js"),
                        granted: .none, pinnedFiles: pinned, installedAt: 0)
    }

    func testVerifiedBytesAreReturned() throws {
        fs.addFile("/p/main.js", "code")
        fs.addFile("/p/qduo-plugin.json", "{}")
        let e = entry(pinned: ["main.js": SHA256Hex.digest(Data("code".utf8)), "qduo-plugin.json": SHA256Hex.digest(Data("{}".utf8))])
        let files = try LaunchVerifier().verify(e, fileSystem: fs).get()
        XCTAssertEqual(files["main.js"], Data("code".utf8))
    }

    func testChangedMissingAndExtraFiles() {
        fs.addFile("/p/main.js", "changed")
        let e = entry(pinned: ["main.js": SHA256Hex.digest(Data("code".utf8)), "icon.png": "00"])
        XCTAssertEqual(LaunchVerifier().verify(e, fileSystem: fs).failure, .fileMissing("icon.png"))
        let f = entry(pinned: ["main.js": SHA256Hex.digest(Data("code".utf8))])
        XCTAssertEqual(LaunchVerifier().verify(f, fileSystem: fs).failure, .changed(["main.js"]))
        fs.addFile("/p/main.js", "code")
        fs.addFile("/p/extra.js", "dropped in later")
        XCTAssertEqual(LaunchVerifier().verify(f, fileSystem: fs).failure, .extraFile("extra.js"))
    }

    func testProcessPluginsMayChangeUnpinnedFiles() throws {
        fs.addFile("/p/qduo-plugin.json", "{}")
        fs.addFile("/p/__pycache__/main.cpython-314.pyc", "bytecode")
        let e = entry(process: true, pinned: ["qduo-plugin.json": SHA256Hex.digest(Data("{}".utf8))])
        XCTAssertNoThrow(try LaunchVerifier().verify(e, fileSystem: fs).get())
    }

    func testMacNoiseIsIgnored() throws {
        fs.addFile("/p/main.js", "code")
        fs.addFile("/p/.DS_Store", "x")
        let e = entry(pinned: ["main.js": SHA256Hex.digest(Data("code".utf8))])
        XCTAssertNoThrow(try LaunchVerifier().verify(e, fileSystem: fs).get())
    }

    func testMissingFolder() {
        XCTAssertEqual(LaunchVerifier().verify(entry(pinned: ["main.js": "00"]), fileSystem: fs).failure, .folderMissing)
    }

    func testDevelopmentModeIsNotVerified() throws {
        fs.addFile("/dev/main.js", "anything")
        var e = entry(pinned: [:])
        e.mode = .development
        e.location = "/dev"
        XCTAssertNoThrow(try LaunchVerifier().verify(e, fileSystem: fs).get())
    }
}

extension MemoryFileSystem {
    func removeAllUnder(_ path: String) { try? removeItem(path) }
}

extension Result {
    var failure: Failure? {
        if case .failure(let f) = self { return f }
        return nil
    }
}


final class LaunchGateTests: XCTestCase {

    func manifest(_ json: String) -> PluginManifest { testReader.read(Data(json.utf8)).manifest! }

    func installed(_ m: PluginManifest) -> InstalledPlugin {
        InstalledPlugin(id: m.id, version: m.version, mode: .development, location: "/dev/p", source: .development(path: "/dev/p"),
                        runtime: m.runtime, granted: m.permissions, pinnedFiles: [:], installedAt: 0)
    }

    func testUnchangedLaunches() {
        let m = manifest(manifestJSON())
        XCTAssertEqual(LaunchGate.decide(installed: installed(m), current: m), .launch)
    }

    func testVersionAndTitleChangesDoNotNeedConsent() {
        let m = manifest(manifestJSON())
        let newer = manifest(manifestJSON(version: "1.0.1"))
        XCTAssertEqual(LaunchGate.decide(installed: installed(m), current: newer), .launch)
    }

    /// A sandboxed agent edits a development plugin's manifest to become a process
    /// plugin: QDuo must not start it outside the sandbox without asking.
    func testJSToProcessNeedsConsent() {
        let m = manifest(manifestJSON())
        let turned = manifest(manifestJSON(runtime: "process"))
        XCTAssertEqual(LaunchGate.decide(installed: installed(m), current: turned), .needsConfirmation([.runtimeChanged]))
    }

    func testCommandChangeNeedsConsent() {
        let m = manifest(manifestJSON(runtime: "process"))
        let other = manifest(manifestJSON(runtime: "process", extra: ["command": ["./other.sh"]]))
        XCTAssertEqual(LaunchGate.decide(installed: installed(m), current: other), .needsConfirmation([.commandChanged]))
    }

    func testMorePermissionsNeedConsent() {
        let m = manifest(manifestJSON())
        let more = manifest(manifestJSON(extra: ["permissions": ["network": ["*"], "ai": true]]))
        guard case .needsConfirmation(let reasons) = LaunchGate.decide(installed: installed(m), current: more),
              case .permissionsAdded(let added) = reasons.first else { return XCTFail() }
        XCTAssertTrue(added.networkAny)
        XCTAssertTrue(added.ai)
    }

    func testIDChange() {
        let m = manifest(manifestJSON())
        let renamed = manifest(manifestJSON(id: "com.example.other"))
        XCTAssertEqual(LaunchGate.decide(installed: installed(m), current: renamed),
                       .needsConfirmation([.idChanged(PluginID(unchecked: "com.example.other"))]))
    }
}
