import XCTest
import PluginModel
@testable import PluginSupervisor

final class ProcessPluginEnvironmentTests: XCTestCase {

    func testOnlyListedVariablesPass() {
        let base = ["HOME": "/Users/u", "USER": "u", "LANG": "zh_CN.UTF-8", "LC_ALL": "zh_CN.UTF-8", "LC_CTYPE": "UTF-8",
                    "https_proxy": "http://proxy.example:8080", "OPENAI_API_KEY": "sk-should-not-pass",
                    "QDUO_SECRET": "x", "DYLD_INSERT_LIBRARIES": "/evil.dylib", "PATH": "/usr/bin"]
        let env = ProcessPluginEnvironment.build(base: base, path: "/opt/homebrew/bin:/usr/bin",
                                                 plugin: PluginID(unchecked: "com.example.p"),
                                                 dataDirectory: "/AppSupport/plugin-data/com.example.p", apiVersion: 1)
        XCTAssertEqual(env["HOME"], "/Users/u")
        XCTAssertEqual(env["LC_ALL"], "zh_CN.UTF-8")
        XCTAssertEqual(env["LC_CTYPE"], "UTF-8")
        XCTAssertEqual(env["https_proxy"], "http://proxy.example:8080")
        XCTAssertEqual(env["PATH"], "/opt/homebrew/bin:/usr/bin")
        XCTAssertEqual(env["QDUO_PLUGIN_ID"], "com.example.p")
        XCTAssertEqual(env["QDUO_PLUGIN_DATA_DIR"], "/AppSupport/plugin-data/com.example.p")
        XCTAssertEqual(env["QDUO_API_VERSION"], "1")
        XCTAssertNil(env["OPENAI_API_KEY"])
        XCTAssertNil(env["QDUO_SECRET"])
        XCTAssertNil(env["DYLD_INSERT_LIBRARIES"])
    }

    func testMissingVariablesAreLeftOut() {
        let env = ProcessPluginEnvironment.build(base: [:], path: "/usr/bin", plugin: PluginID(unchecked: "a.b"),
                                                 dataDirectory: "/d", apiVersion: 1)
        XCTAssertEqual(Set(env.keys), ["PATH", "QDUO_PLUGIN_ID", "QDUO_PLUGIN_DATA_DIR", "QDUO_API_VERSION"])
    }
}

final class LoginShellPathTests: XCTestCase {

    func testParsesBetweenMarkers() {
        let output = """
        Welcome to zsh! (from .zshrc)
        __QDUO_PATH_BEGIN__
        /Users/u/.nvm/versions/node/v24/bin:/opt/homebrew/bin:/usr/bin
        __QDUO_PATH_END__
        bye
        """
        XCTAssertEqual(LoginShellPath.parse(output), "/Users/u/.nvm/versions/node/v24/bin:/opt/homebrew/bin:/usr/bin")
    }

    func testRejectsBrokenOutput() {
        XCTAssertNil(LoginShellPath.parse("/usr/bin"))
        XCTAssertNil(LoginShellPath.parse("__QDUO_PATH_BEGIN__\n/usr/bin"))                       // no end
        XCTAssertNil(LoginShellPath.parse("__QDUO_PATH_BEGIN__\n\n__QDUO_PATH_END__"))            // empty
        XCTAssertNil(LoginShellPath.parse("__QDUO_PATH_BEGIN__\n/a\n/b\n__QDUO_PATH_END__"))      // two lines
        XCTAssertNil(LoginShellPath.parse("__QDUO_PATH_END__\n/a\n__QDUO_PATH_BEGIN__"))          // wrong order
    }

    func testCarriageReturnsAndSpacesAreTrimmed() {
        XCTAssertEqual(LoginShellPath.parse("__QDUO_PATH_BEGIN__\r\n /usr/bin \r\n__QDUO_PATH_END__\r\n"), "/usr/bin")
    }

    func testArguments() {
        XCTAssertEqual(LoginShellPath.arguments.first, "-ilc")
        XCTAssertTrue(LoginShellPath.arguments[1].contains("printenv PATH"))
    }

    func testFind() {
        let exists: Set<String> = ["/opt/homebrew/bin/claude", "/usr/bin/python3"]
        XCTAssertEqual(LoginShellPath.find("claude", on: "/usr/bin:/opt/homebrew/bin", isExecutable: exists.contains), "/opt/homebrew/bin/claude")
        XCTAssertEqual(LoginShellPath.find("python3", on: "/usr/bin:/opt/homebrew/bin", isExecutable: exists.contains), "/usr/bin/python3")
        XCTAssertNil(LoginShellPath.find("node", on: "/usr/bin", isExecutable: exists.contains))
        XCTAssertNil(LoginShellPath.find("../bin/sh", on: "/usr/bin", isExecutable: { _ in true }), "a tool name is a name, not a path")
        XCTAssertNil(LoginShellPath.find("claude", on: "", isExecutable: exists.contains))
    }
}

final class OrphanSweepTests: XCTestCase {

    func testOnlyMatchingStartTimesAreStrays() {
        var s = OrphanSweep()
        s.add(.init(pid: 100, startTime: 1000.5))
        s.add(.init(pid: 200, startTime: 2000.25))
        s.add(.init(pid: 300, startTime: 3000))
        let live: [Int32: Double] = [100: 1000.5, 200: 9999]       // 200 was reused by someone else; 300 is gone
        XCTAssertEqual(s.strays(actualStartTime: { live[$0] }), [100])
    }

    func testAddReplacesTheSamePidAndRemoveForgets() {
        var s = OrphanSweep()
        s.add(.init(pid: 1, startTime: 1))
        s.add(.init(pid: 1, startTime: 2))
        XCTAssertEqual(s.entries, [.init(pid: 1, startTime: 2)])
        s.remove(pid: 1)
        s.remove(pid: 42)
        XCTAssertEqual(s.entries, [])
    }

    func testJSONRoundTrip() {
        let s = OrphanSweep(entries: [.init(pid: 7, startTime: 123.456789)])
        XCTAssertEqual(OrphanSweep.parse(s.json), s)
        XCTAssertEqual(OrphanSweep.parse("garbage"), OrphanSweep())
        XCTAssertEqual(OrphanSweep.parse([["pid": "x"]]), OrphanSweep())
    }
}
