import XCTest
import Conditions

/// "Open with the default app": what a path in a text is, and what may be done with it.
final class FileOpenerTests: XCTestCase {

    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("opener-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func make(_ name: String, _ body: String = "x") throws -> String {
        let file = folder.appendingPathComponent(name)
        try Data(body.utf8).write(to: file)
        return file.path
    }

    func testAFileHasTheAppMacOSOpensItWith() throws {
        let path = try make("notes.txt")
        guard case .file(let opener?) = SelectedFile(path) else { return XCTFail("no app for a text file") }
        XCTAssertEqual(opener.appPath, NSWorkspace.shared.urlForApplication(toOpen: URL(fileURLWithPath: path))?.path)
        XCTAssertEqual(opener.title, String(format: L("openFile.with"), opener.appName))
        XCTAssertFalse(opener.appName.hasSuffix(".app"))
        XCTAssertNotNil(AppIconStore.picture(named: AppIconStore.prefix + opener.appPath), "its icon is there when the popup asks")
    }

    func testALineNumberAfterThePathIsNotPartOfIt() throws {
        let path = try make("main.txt")
        for ending in [":12", ":12:5", ":12:5:"] {
            guard case .file(let opener?) = SelectedFile(path + ending), case .file(let plain?) = SelectedFile(path) else { return XCTFail(ending) }
            XCTAssertEqual(opener.appPath, plain.appPath)
            XCTAssertEqual(PathResolver.resolve(path + ending)?.place, .init(line: 12, column: ending == ":12" ? nil : 5))
        }
        XCTAssertNil(PathResolver.resolve(path)?.place)
        let odd = try make("a:12")
        XCTAssertNil(PathResolver.resolve(odd)?.place, "a file that is called so")
    }

    func testAnEditorIsToldTheLine() throws {
        let file = URL(fileURLWithPath: "/tmp/my code/main.swift"), place = PathResolver.Place(line: 12, column: 5)
        XCTAssertEqual(FileOpener.address(of: file, at: place, in: "com.microsoft.VSCode")?.absoluteString, "vscode://file/tmp/my%20code/main.swift:12:5")
        XCTAssertEqual(FileOpener.address(of: file, at: .init(line: 3, column: nil), in: "com.macromates.TextMate")?.absoluteString, "txmt://open?url=file:///tmp/my%20code/main.swift&line=3")
        XCTAssertNil(FileOpener.address(of: file, at: place, in: "com.apple.TextEdit"))
        guard case .file(let editor?) = SelectedFile(try make("notes.txt") + ":12"), editor.appName == "TextEdit" else { return }
        XCTAssertNil(editor.line, "TextEdit cannot be told, so the button does not promise it")
    }

    func testWhatWouldRunIsNotOpened() throws {
        XCTAssertEqual(SelectedFile(try make("job.command", "#!/bin/sh\n")), .file(nil))
    }

    func testTheRest() throws {
        XCTAssertEqual(SelectedFile(folder.path), .folder)
        XCTAssertEqual(SelectedFile(folder.path + "/nothing.txt"), .missing)
        XCTAssertEqual(SelectedFile("/home/me/app.log"), .missing)
        XCTAssertEqual(SelectedFile("好的，我看一下"), .unknown)
        guard case .file(let calculator?) = SelectedFile("/System/Applications/Calculator.app") else { return XCTFail("an app is not a folder") }
        XCTAssertTrue(calculator.isItself)
    }

    func testOnlyOnesOwnNameAndPictureAreKept() throws {
        let file = SelectedFile(try make("notes.txt"))
        guard case .file(let opener?) = file else { return XCTFail("no app") }
        var named = PopBarActionConfig(title: "看看", iconSymbol: "x", kind: .openFile)
        named.iconImage = "mine.png"
        var group = PopBarActionConfig(title: "工具", iconSymbol: "x", kind: .group)
        group.children = [PopBarActionConfig(title: L("catalog.openFile"), iconSymbol: "x", kind: .openFile), named]
        let dressed = file.dressing([group])[0].children
        XCTAssertEqual(dressed.map(\.title), [opener.title, "看看"])
        XCTAssertEqual(dressed.map(\.iconImage), [AppIconStore.prefix + opener.appPath, "mine.png"])
    }

    func testWhatIsRecommendedForAPath() throws {
        let clock = { ProcessInfo.processInfo.systemUptime }
        let evaluator = ConditionEvaluator(now: clock, regex: TimedRegexMatcher(now: clock, onFirstTimeout: { _ in }))
        let all = [PopBarActionConfig.Kind.openFile, .quickLook, .revealInFinder].map { PopBarActionConfig(title: $0.rawValue, iconSymbol: "x", kind: $0) }
        func kinds(_ text: String) -> [PopBarActionConfig.Kind] {
            SuggestRing.candidates(in: [], offered: all, manifests: [:], languages: ["zh-Hans"], file: SelectedFile(text),
                                   facts: AppSelectionFacts(text: text, appBundleID: nil, linkHint: false), evaluator: evaluator,
                                   deadline: clock() + 1).filter { $0.verdict == .fits }.map(\.action.kind)
        }
        XCTAssertEqual(kinds(try make("a.txt")), [.openFile, .quickLook, .revealInFinder])
        XCTAssertEqual(kinds(folder.path), [.quickLook, .revealInFinder])
        XCTAssertEqual(kinds(try make("b.command")), [.quickLook, .revealInFinder])
        XCTAssertEqual(kinds("/api/v1/users"), [])
        // Among words, and what is found out about the file is about that one.
        func among(_ text: String) -> [PopBarActionConfig.Kind] {
            let facts = AppSelectionFacts(text: text, appBundleID: nil, linkHint: false)
            return SuggestRing.candidates(in: [], offered: all, manifests: [:], languages: ["zh-Hans"],
                                          file: SelectedFile(facts.part(.kind(.path))?.part.text ?? text), facts: facts, evaluator: evaluator,
                                          deadline: clock() + 1).filter { $0.verdict == .fits }.map(\.action.kind)
        }
        XCTAssertEqual(among("看看 \(try make("a.txt")) 这个"), [.openFile, .quickLook, .revealInFinder])
        XCTAssertEqual(among("\(try make("a.txt")) 打不开"), [.openFile, .quickLook, .revealInFinder], "it begins with the path")
        XCTAssertEqual(among("cd \(folder.path) && ls"), [.quickLook, .revealInFinder])
        XCTAssertEqual(among("/api/v1/users 报错"), [])
    }

    /// Told from the list of mounts; nothing here is asked whether it exists.
    func testWhichPathsAreOnThisMac() {
        let volumes = Volumes()
        XCTAssertFalse(volumes.isOnNetwork("/etc/hosts"))
        XCTAssertFalse(volumes.mayKeepWaiting(NSHomeDirectory() + "/a.txt"))
        XCTAssertTrue(volumes.mayKeepWaiting("/home/me/app.log"))
        XCTAssertTrue(volumes.mayKeepWaiting("/net/server/a"))
        XCTAssertFalse(volumes.mayKeepWaiting("/homestead/a"))
    }

    func testOneOfANameAndWhySaysSo() {
        let model = DefaultActions.ai("提取网址", "x", "p")
        var plugin = PopBarActionConfig(title: "提取网址", iconSymbol: "x", kind: .plugin)
        plugin.pluginAction = "url"
        let found = SuggestRanker.suggestion(from: [SuggestCandidate(action: model, verdict: .fits, isSpecific: true, reason: "a"),
                                                    SuggestCandidate(action: plugin, verdict: .fits, isSpecific: true, reason: "b")],
                                             in: .init(textClass: "url"))
        XCTAssertEqual(found.actions.map(\.kind), [.plugin])
        XCTAssertEqual(found.actions.first?.suggestReason, "b")
    }
}
