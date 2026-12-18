import XCTest
import PluginTestSupport
import PluginModel
import PluginStore
@testable import PluginSupervisor

final class LaunchPlannerTests: XCTestCase {

    func installed(_ m: PluginManifest, location: String = "/AppSupport/plugins/com.example.p") -> InstalledPlugin {
        InstalledPlugin(id: m.id, version: m.version, mode: .installed, location: location, source: .folder(path: "/s"),
                        runtime: m.runtime, granted: Permissions(ai: true), pinnedFiles: [:], installedAt: 0)
    }

    func inputs(_ m: PluginManifest, files: [String: Data]) -> LaunchPlanner.Inputs {
        .init(installed: installed(m), manifest: m, files: files, preferences: ["k": "v"],
              hostExecutable: "/App/QDuo.app/Contents/Helpers/QDuoPluginHost",
              dataDirectory: "/AppSupport/plugin-data/com.example.p",
              baseEnvironment: ["HOME": "/Users/u", "LANG": "en_US.UTF-8", "SECRET": "x"], loginPath: "/opt/homebrew/bin:/usr/bin")
    }

    func testJSPlugin() throws {
        // The manifest asks for nothing; the record granted AI. (A manifest asking
        // for more than was granted is a LaunchGate confirmation, tested below.)
        let m = testManifest()
        let r = try LaunchPlanner.plan(inputs(m, files: ["main.js": Data("module.exports={}".utf8)]), isExecutable: { _ in true }).get()
        XCTAssertEqual(r.launch.executable, "/App/QDuo.app/Contents/Helpers/QDuoPluginHost")
        XCTAssertEqual(r.launch.arguments, [])
        XCTAssertEqual(r.launch.environment, ["LANG": "en_US.UTF-8"])
        XCTAssertTrue(r.launch.disclaimResponsibility)
        XCTAssertEqual(r.source, "module.exports={}")
        XCTAssertTrue(r.isJSHost)
        XCTAssertEqual(r.grants, Permissions(ai: true), "grants come from the record, not the manifest")
        XCTAssertEqual(r.preferences, ["k": "v"])
    }

    func testJSSourceMissingOrNotUTF8() {
        let m = testManifest()
        XCTAssertEqual(LaunchPlanner.plan(inputs(m, files: [:]), isExecutable: { _ in true }).failure, .sourceUnavailable("main.js"))
        XCTAssertEqual(LaunchPlanner.plan(inputs(m, files: ["main.js": Data([0xFF, 0xFE])]), isExecutable: { _ in true }).failure,
                       .sourceUnavailable("main.js"))
    }

    func testProcessPlugin() throws {
        let m = testManifest(runtime: "process")
        let r = try LaunchPlanner.plan(inputs(m, files: [:]), isExecutable: { _ in true }).get()
        XCTAssertEqual(r.launch.executable, "/AppSupport/plugins/com.example.p/main.py")
        XCTAssertEqual(r.launch.workingDirectory, "/AppSupport/plugins/com.example.p")
        XCTAssertEqual(r.launch.environment["PATH"], "/opt/homebrew/bin:/usr/bin")
        XCTAssertEqual(r.launch.environment["QDUO_PLUGIN_DATA_DIR"], "/AppSupport/plugin-data/com.example.p")
        XCTAssertNil(r.launch.environment["SECRET"])
        XCTAssertNil(r.source)
        XCTAssertFalse(r.isJSHost)
    }

    /// The record says JS; the manifest on disk now says process plugin. The
    /// planner refuses by itself.
    func testManifestDriftNeedsConfirmation() {
        let approved = testManifest()
        let edited = testManifest(runtime: "process")
        var i = inputs(edited, files: [:])
        i.installed = installed(approved)
        XCTAssertEqual(LaunchPlanner.plan(i, isExecutable: { _ in true }).failure, .needsConfirmation([.runtimeChanged]))
    }

    func testRequiredToolMissing() {
        var doc = testManifest(runtime: "process")
        doc.runtime = .process(command: ["./main.py"], requires: ["claude"])
        var i = inputs(doc, files: [:])
        i.installed.runtime = doc.runtime            // approved with the requirement
        XCTAssertEqual(LaunchPlanner.plan(i, isExecutable: { _ in false }).failure, .toolMissing("claude"))
    }
}
