import XCTest

/// The compile-cache experiment's pure logic: reading the cache folder and the verdicts.
final class OCRCacheModelTests: XCTestCase {

    private var root: URL!
    private let build = "26A434"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ocr-cache-test-\(UUID().uuidString)")
            .appendingPathComponent(OCRCacheModel.cacheFolderName)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
    }

    /// Lay out one model the way macOS 27 does: <build>/<model>/<x>.bundle/H17S.bundle/{H17S.e5, main/main_ane/model.anehash}
    private func addModel(_ model: String, e5Bytes: Int = 9136, anehash: String = "abc", emptyE5: Bool = false) throws {
        let bundle = root.appendingPathComponent(build).appendingPathComponent(model)
            .appendingPathComponent("B\(model).bundle/H17S.bundle")
        let ane = bundle.appendingPathComponent("main/main_ane")
        try FileManager.default.createDirectory(at: ane, withIntermediateDirectories: true)
        try Data(count: emptyE5 ? 0 : e5Bytes).write(to: bundle.appendingPathComponent("H17S.e5"))
        try Data(anehash.utf8).write(to: ane.appendingPathComponent("model.anehash"))
    }

    private func inspect(_ baseline: [String]?) -> OCRCacheModel.Snapshot {
        OCRCacheModel.inspect(cacheRoot: root, osBuild: build, baseline: baseline)
    }

    func testNoBuildDirectory() {
        let s = inspect(["A"])
        XCTAssertEqual(s.state, .noBuildDirectory)
        XCTAssertTrue(s.cacheRootExists)
        XCTAssertFalse(s.buildDirExists)
        XCTAssertEqual(s.missing, ["A"])
    }

    func testCacheRootMissingEntirely() throws {
        try FileManager.default.removeItem(at: root)
        let s = inspect(["A"])
        XCTAssertEqual(s.state, .noBuildDirectory)
        XCTAssertFalse(s.cacheRootExists)
    }

    func testCompleteAgainstBaseline() throws {
        try addModel("A"); try addModel("B"); try addModel("C", e5Bytes: 55640)
        let s = inspect(["A", "B", "C"])
        XCTAssertEqual(s.state, .complete)
        XCTAssertEqual(s.models, 3)
        XCTAssertEqual(s.bundles, 3)
        XCTAssertEqual(s.bytes, 9136 + 9136 + 55640 + 9)
        XCTAssertEqual(s.contentModels, ["A", "B", "C"])
        XCTAssertNotNil(s.entries.first?.anehashDigest)
        XCTAssertNotNil(s.entries.first?.compiledAt)
    }

    func testMissingModel() throws {
        try addModel("A"); try addModel("B")
        let s = inspect(["A", "B", "C"])
        XCTAssertEqual(s.state, .missingModels)
        XCTAssertEqual(s.missing, ["C"])
    }

    func testModelFolderWithoutFilesCountsAsMissing() throws {
        try addModel("A")
        try FileManager.default.createDirectory(at: root.appendingPathComponent(build).appendingPathComponent("B/x.bundle"),
                                                withIntermediateDirectories: true)
        let s = inspect(["A", "B"])
        XCTAssertEqual(s.state, .missingModels)
        XCTAssertEqual(s.missing, ["B"])
        XCTAssertEqual(s.contentModels, ["A"])
    }

    func testEmptyFile() throws {
        try addModel("A"); try addModel("B", emptyE5: true)
        XCTAssertEqual(inspect(["A", "B"]).state, .emptyFiles)
        XCTAssertEqual(inspect(nil).state, .emptyFiles)
    }

    func testNoBaselineYet() throws {
        try addModel("A")
        XCTAssertEqual(inspect(nil).state, .noBaseline)
        XCTAssertEqual(inspect([]).state, .noBaseline)
    }

    func testBuildDirectoryWithNothingInIt() throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent(build), withIntermediateDirectories: true)
        XCTAssertEqual(inspect(nil).state, .missingModels)
    }

    func testExtraModelStillComplete() throws {
        try addModel("A"); try addModel("B")
        let s = inspect(["A"])
        XCTAssertEqual(s.state, .complete)
        XCTAssertEqual(s.extra, ["B"])
    }

    func testSignatureChangesWithContent() throws {
        try addModel("A")
        let first = inspect(["A"]).signature
        try addModel("B")
        XCTAssertNotEqual(first, inspect(["A"]).signature)
    }

    func testAnehashDigestFollowsContent() throws {
        try addModel("A", anehash: "one")
        let d1 = inspect(nil).entries[0].anehashDigest
        try addModel("A", anehash: "two")
        XCTAssertNotEqual(d1, inspect(nil).entries[0].anehashDigest)
    }

    // MARK: - Probe

    func testTextMatches() {
        XCTAssertTrue(OCRCacheModel.textMatches("你好世界 今天天气不错\nHello World 12345"))
        XCTAssertTrue(OCRCacheModel.textMatches("你好世界今天天气不错 hello world 12345"))
        XCTAssertFalse(OCRCacheModel.textMatches("Hello World 12345"))
        XCTAssertFalse(OCRCacheModel.textMatches("你好世界 今天天气不错\nHello 1737 12345"))
        XCTAssertFalse(OCRCacheModel.textMatches(""))
    }

    func testClassify() {
        XCTAssertEqual(OCRCacheModel.classify(recognizeMs: 62, text: "你好世界 今天天气不错\nHello World 12345", error: nil), .warm)
        XCTAssertEqual(OCRCacheModel.classify(recognizeMs: 999, text: "你好世界 今天天气不错\nHello World 12345", error: nil), .warm)
        XCTAssertEqual(OCRCacheModel.classify(recognizeMs: 1000, text: "你好世界 今天天气不错\nHello World 12345", error: nil), .cold)
        XCTAssertEqual(OCRCacheModel.classify(recognizeMs: 24301, text: "你好世界 今天天气不错\nHello World 12345", error: nil), .cold)
        XCTAssertEqual(OCRCacheModel.classify(recognizeMs: 8, text: "", error: nil), .abnormal)
        XCTAssertEqual(OCRCacheModel.classify(recognizeMs: 40, text: "Hello World 12345", error: nil), .abnormal)
        XCTAssertEqual(OCRCacheModel.classify(recognizeMs: 2, text: "你好世界 今天天气不错\nHello World 12345", error: "E5RT Code: 13"), .abnormal)
    }

    // MARK: - Verdict

    private let seen = OCRCacheModel.History(neverWarm: false, buildChanged: false, osChanged: false)

    func testVerdicts() {
        typealias M = OCRCacheModel
        XCTAssertEqual(M.verdict(first: .warm, second: nil, history: seen), .normal)
        XCTAssertEqual(M.verdict(first: .warm, second: nil, history: .init(neverWarm: true, buildChanged: false, osChanged: false)), .normal)
        XCTAssertEqual(M.verdict(first: .cold, second: .warm, history: seen), .invalidatedFixed)
        XCTAssertEqual(M.verdict(first: .abnormal, second: .warm, history: seen), .invalidatedFixed)
        XCTAssertEqual(M.verdict(first: .cold, second: .cold, history: seen), .invalidatedNotFixed)
        XCTAssertEqual(M.verdict(first: .abnormal, second: .abnormal, history: seen), .invalidatedNotFixed)
        XCTAssertEqual(M.verdict(first: .cold, second: nil, history: seen), .invalidatedNotFixed)
        XCTAssertEqual(M.verdict(first: .cold, second: .warm, history: .init(neverWarm: true, buildChanged: false, osChanged: false)), .coldFirstEver)
        XCTAssertEqual(M.verdict(first: .cold, second: .warm, history: .init(neverWarm: false, buildChanged: true, osChanged: true)), .coldAfterOSUpdate)
        XCTAssertEqual(M.verdict(first: .cold, second: .warm, history: .init(neverWarm: false, buildChanged: true, osChanged: false)), .coldAfterNewBuild)
        // A new build that fails to repair is still "not fixed", whatever the history.
        XCTAssertEqual(M.verdict(first: .cold, second: .abnormal, history: .init(neverWarm: false, buildChanged: true, osChanged: false)), .invalidatedNotFixed)
    }

    func testFileCheckAccuracy() {
        typealias M = OCRCacheModel
        XCTAssertEqual(M.accuracy(before: .complete, first: .warm), .correct)
        XCTAssertEqual(M.accuracy(before: .complete, first: .cold), .missed)
        XCTAssertEqual(M.accuracy(before: .complete, first: .abnormal), .missed)
        XCTAssertEqual(M.accuracy(before: .noBuildDirectory, first: .cold), .correct)
        XCTAssertEqual(M.accuracy(before: .missingModels, first: .warm), .falseAlarm)
        XCTAssertEqual(M.accuracy(before: .emptyFiles, first: .abnormal), .correct)
        XCTAssertEqual(M.accuracy(before: .noBaseline, first: .warm), .unknown)
    }
}
