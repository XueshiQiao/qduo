import XCTest

/// Real recognition of generated images. Skipped in a virtual machine (GitHub's build
/// machines): there is no Neural Engine there, so its results say nothing about a Mac.
final class TextRecognitionTests: XCTestCase {

    override func setUpWithError() throws {
        var isVirtual: Int32 = 0
        var valueSize = MemoryLayout<Int32>.size
        sysctlbyname("kern.hv_vmm_present", &isVirtual, &valueSize, nil, 0)
        try XCTSkipIf(isVirtual == 1, "real recognition is only tested on a physical Mac")
    }

    private func assertReads(_ text: String, isVertical: Bool = false, font: String, sizes: [CGFloat] = [20, 30],
                             maxErrorRate: Double, file: StaticString = #filePath, line: UInt = #line) async throws {
        for fontSize in sizes {
            for isDark in [false, true] {
                let image = TextSampleImage.draw(text, isVertical: isVertical, fontName: font, fontSize: fontSize, isDark: isDark)
                let actual = try await LiveTextReader.read(image)
                let errorRate = TextErrorRate.measure(expected: text, actual: actual)
                XCTAssertLessThanOrEqual(errorRate, maxErrorRate, "\(Int(fontSize)) px, dark \(isDark), read: \(actual)", file: file, line: line)
            }
        }
    }

    // MARK: - Vertical text (what the old recognizer could not read)

    func testVerticalJapanese() async throws {
        try await assertReads("春はあけぼの\n夏は夜\n秋は夕暮れ", isVertical: true, font: "HiraMinProN-W3", maxErrorRate: 0.1)
    }

    func testVerticalJapaneseSentence() async throws {
        try await assertReads("吾輩は猫である。名前は\nまだ無い。どこで生れたか\nとんと見当がつかぬ。", isVertical: true,
                              font: "HiraMinProN-W3", maxErrorRate: 0.1)
    }

    func testVerticalSimplifiedChinese() async throws {
        try await assertReads("床前明月光\n疑是地上霜\n举头望明月\n低头思故乡", isVertical: true, font: "STSongti-SC-Regular", maxErrorRate: 0.1)
    }

    func testVerticalTraditionalChinese() async throws {
        try await assertReads("床前明月光\n疑是地上霜\n舉頭望明月\n低頭思故鄉", isVertical: true, font: "STSongti-TC-Regular", maxErrorRate: 0.1)
    }

    /// The case that was reported: a page with a vertical Japanese title in a picture on
    /// the left and horizontal Chinese text on the right. Every character must be read.
    ///
    /// Known problem: next to horizontal text, Live Text sometimes returns the columns in
    /// the wrong order (9 of 24 generated layouts, mostly those with two columns; 0 of 24
    /// without a neighbour). It gives no positions, so QDuo cannot put them right.
    func testVerticalJapaneseNextToHorizontalChinese() async throws {
        let image = TextSampleImage.draw([
            .init(text: "吾輩は猫で\n名前は無い", frame: CGRect(x: 120, y: 200, width: 160, height: 300), isVertical: true,
                  fontName: "HiraMinProN-W6", fontSize: 36),
            .init(text: "订单将于一月三日起陆续发货。\n建议您尽早下单。\n感谢您这一年来的持续支持！",
                  frame: CGRect(x: 480, y: 100, width: 400, height: 360), fontSize: 22),
        ])
        let actual = try await LiveTextReader.read(image).filter { !$0.isWhitespace }
        XCTAssertTrue(actual.contains("吾輩は猫で"), "read: \(actual)")
        XCTAssertTrue(actual.contains("名前は無い"), "read: \(actual)")
        XCTAssertTrue(actual.contains("订单将于一月三日起陆续发货"), "read: \(actual)")
        XCTAssertTrue(actual.contains("感谢您这一年来的持续支持"), "read: \(actual)")
        let options = XCTExpectedFailure.Options()
        options.isStrict = false
        XCTExpectFailure("Live Text may reverse vertical columns next to horizontal text", options: options) {
            XCTAssertTrue(actual.contains("吾輩は猫で名前は無い"), "read: \(actual)")
        }
    }

    /// Selecting only the vertical part gives the right order: right column first.
    func testVerticalColumnsAloneAreReadFromRightToLeft() async throws {
        for fontSize in [22, 36] as [CGFloat] {
            let image = TextSampleImage.draw("吾輩は猫で\n名前は無い", isVertical: true, fontName: "HiraMinProN-W6", fontSize: fontSize)
            let actual = try await LiveTextReader.read(image).filter { !$0.isWhitespace }
            XCTAssertEqual(actual, "吾輩は猫で名前は無い", "\(fontSize) px")
        }
    }

    // MARK: - Horizontal text must not get worse

    func testHorizontalSimplifiedChinese() async throws {
        try await assertReads("订单将于一月三日起陆续发货。\n由于重印版数量有限，建议您尽早下单。\n感谢您这一年来的持续支持！",
                              font: "PingFangSC-Regular", maxErrorRate: 0.05)
    }

    func testHorizontalTraditionalChinese() async throws {
        try await assertReads("訂單將於一月三日起陸續發貨。\n感謝您這一年來的持續支持！", font: "PingFangTC-Regular", maxErrorRate: 0.05)
    }

    func testHorizontalJapanese() async throws {
        try await assertReads("ご注文は一月三日より順次発送いたします。\n今年も大変お世話になりました。", font: "HiraginoSans-W3", maxErrorRate: 0.05)
    }

    func testHorizontalKorean() async throws {
        try await assertReads("주문은 일월 삼일부터 순차적으로 발송됩니다.\n올해도 감사합니다.", font: "AppleSDGothicNeo-Regular", maxErrorRate: 0.05)
    }

    func testHorizontalEnglish() async throws {
        try await assertReads("The quick brown fox jumps over the lazy dog.\nOrders ship from January 3 (while stocks last).",
                              font: "Helvetica", maxErrorRate: 0.03)
    }

    func testCode() async throws {
        try await assertReads("let client = HTTPClient(timeout: 30)\nif value != nil { return items[0] }", font: "Menlo-Regular", maxErrorRate: 0.05)
    }

    /// Chinese and English in ONE line: macOS 27 misreads the Chinese next to the English
    /// word, with Live Text and with Vision alike (about 22% wrong in our samples).
    func testChineseAndEnglishInOneLine() async throws {
        let text = "打开 Settings 页面，选择 Screenshot Text。"
        let actual = try await LiveTextReader.read(TextSampleImage.draw(text))
        XCTAssertTrue(actual.contains("Settings") && actual.contains("Screenshot Text"), "read: \(actual)")
        let options = XCTExpectedFailure.Options()
        options.isStrict = false
        XCTExpectFailure("macOS 27 misreads Chinese that shares a line with English", options: options) {
            XCTAssertLessThanOrEqual(TextErrorRate.measure(expected: text, actual: actual), 0.05, "read: \(actual)")
        }
    }

    // MARK: - Layout and odd images

    func testListKeepsOneLinePerItem() async throws {
        let actual = try await LiveTextReader.read(TextSampleImage.draw("1. 打开设置\n2. 选择截图识字\n3. 按下快捷键"))
        XCTAssertEqual(actual.split(separator: "\n").count, 3, "read: \(actual)")
    }

    /// Cells may each get their own line, but none may be lost or change places.
    func testTableKeepsEveryCellInOrder() async throws {
        let table = "名称          数量          价格\n苹果          12             30\n香蕉          8               16"
        let actual = try await LiveTextReader.read(TextSampleImage.draw(table))
        XCTAssertEqual(actual.filter { !$0.isWhitespace }, table.filter { !$0.isWhitespace })
    }

    func testImagesWithoutTextGiveNothing() async throws {
        for size in [CGSize(width: 4, height: 4), CGSize(width: 30, height: 12), CGSize(width: 3000, height: 2000)] {
            let actual = try await LiveTextReader.read(TextSampleImage.draw([], size: size))
            XCTAssertEqual(actual, "", "\(size)")
        }
    }

    // MARK: - The fallback still works

    func testVisionReadsHorizontalText() throws {
        let text = "订单将于一月三日起陆续发货。\n感谢您这一年来的持续支持！"
        XCTAssertLessThanOrEqual(TextErrorRate.measure(expected: text, actual: try VisionTextReader.read(TextSampleImage.draw(text))), 0.05)
        XCTAssertEqual(try VisionTextReader.read(TextSampleImage.draw([])), "")
    }
}

final class TextErrorRateTests: XCTestCase {
    func testMeasure() {
        XCTAssertEqual(TextErrorRate.measure(expected: "ab cd", actual: "abcd"), 0)
        XCTAssertEqual(TextErrorRate.measure(expected: "abcd", actual: "abxd"), 0.25)
        XCTAssertEqual(TextErrorRate.measure(expected: "abcd", actual: ""), 1)
        XCTAssertEqual(TextErrorRate.measure(expected: "", actual: ""), 0)
    }
}
