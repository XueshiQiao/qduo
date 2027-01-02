import XCTest
import JavaScriptCore

/// Tests for the date and number conversions added to `dev.xueshi.convert`.
final class ConvertPluginTests: CatalogTestCase {

    private func evalConvertJS(_ expression: String, text: String, locale: String = "zh-Hans") throws -> JSValue {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("plugins/builtin/dev.xueshi.convert/main.js"), encoding: .utf8)
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("var module = {}")
        context.evaluateScript(source)
        context.setObject(text, forKeyedSubscript: "testInputText" as NSString)
        context.setObject(locale, forKeyedSubscript: "testInputLocale" as NSString)
        let result = try XCTUnwrap(context.evaluateScript(expression))
        XCTAssertNil(context.exception, "JS exception for \(text): \(context.exception?.toString() ?? "")")
        return result
    }

    // MARK: - A06 Date Formats

    func testDateRecommended() {
        let validDates = [
            "2027-01-08",
            "2026-12-31",
            "2027/01/08",
            "2027.01.08",
            "2027-1-8",
            "2027年1月8日",
            "2027年01月08日",
            "2027年1月8号",
            "01/08/2027",
            "01/02/2027",
            "25/12/2027",
            "12/25/2027",
            "08.01.2027",
            "Jan 8, 2027",
            "January 8, 2027",
            "Jan. 8th, 2027",
            "Sept 30, 2027",
            "8 Jan 2027",
            "8th January 2027",
            "2024-02-29",
            "2000-02-29",
            "Feb 29, 2028",
        ]
        for text in validDates {
            XCTAssertTrue(recommended(text).contains("date"), "\(text): \(recommended(text))")
        }
    }

    func testDateNotRecommended() {
        let nonDates = [
            // Required negatives from specification
            "3/4",
            "24/7",
            "10-15",
            "2027",
            "1.2.3",
            "2027-13-40",
            "2027-01-08 15:00 开会",
            "明天下午三点开会",
            "1月8日（周五）下午3点，三楼会议室开项目启动会",
            // Additional invalid calendar dates and lookalikes
            "2027-02-29",
            "1900-02-29",
            "2027-02-30",
            "2027-04-31",
            "2027-00-10",
            "2027-01-00",
            "2027-01/08",
            "02/30/2027",
            "30/02/2027",
            "25/25/2027",
            "Feb 29, 2027",
            "Apr 31, 2027",
            "2027-01-08 10:30",
            "2027-07-01 10:30 ET",
            "2026-12-17 10:00:00 +0800 INFO ok",
            "26.12.44",
            "ORD-20261231-00087",
            "2027-01-08\n2027-01-09",
            "会议定在 2027-01-08 下午",
        ]
        for text in nonDates {
            XCTAssertFalse(recommended(text).contains("date"), "\(text): \(recommended(text))")
        }
    }

    func testDateConversionOutput() throws {
        // Fixed reference date: 2027-01-02 (Saturday)
        let ref = "new Date(2027, 0, 2)"
        let zhOut = try evalConvertJS("convertDate(testInputText, testInputLocale, \(ref))", text: "2027-01-08", locale: "zh-Hans").toString() ?? ""
        XCTAssertTrue(zhOut.contains("星期五"), zhOut)
        XCTAssertTrue(zhOut.contains("6 天后"), zhOut)
        XCTAssertTrue(zhOut.contains("第 1 周"), zhOut)
        XCTAssertTrue(zhOut.contains("2027-01-08"), zhOut)
        XCTAssertTrue(zhOut.contains("2027年1月8日"), zhOut)
        XCTAssertTrue(zhOut.contains("Jan 8, 2027"), zhOut)

        let enOut = try evalConvertJS("convertDate(testInputText, testInputLocale, \(ref))", text: "2027年1月8日", locale: "en").toString() ?? ""
        XCTAssertTrue(enOut.contains("Friday"), enOut)
        XCTAssertTrue(enOut.contains("In 6 days"), enOut)
        XCTAssertTrue(enOut.contains("Week 1"), enOut)
        XCTAssertTrue(enOut.contains("2027-01-08"), enOut)
        XCTAssertTrue(enOut.contains("2027年1月8日"), enOut)
        XCTAssertTrue(enOut.contains("Jan 8, 2027"), enOut)

        // Past date and today
        let todayOut = try evalConvertJS("convertDate(testInputText, testInputLocale, \(ref))", text: "Jan 2, 2027", locale: "zh-Hans").toString() ?? ""
        XCTAssertTrue(todayOut.contains("今天"), todayOut)
        XCTAssertTrue(todayOut.contains("2026 年第 53 周"), todayOut)

        let pastOut = try evalConvertJS("convertDate(testInputText, testInputLocale, \(ref))", text: "2026-12-31", locale: "zh-Hans").toString() ?? ""
        XCTAssertTrue(pastOut.contains("星期四"), pastOut)
        XCTAssertTrue(pastOut.contains("2 天前"), pastOut)
        XCTAssertTrue(pastOut.contains("第 53 周"), pastOut)

        // Ambiguous slash date lists both interpretations clearly
        let ambigZh = try evalConvertJS("convertDate(testInputText, testInputLocale, \(ref))", text: "01/02/2027", locale: "zh-Hans").toString() ?? ""
        XCTAssertTrue(ambigZh.contains("按 月/日/年（1 月 2 日）"), ambigZh)
        XCTAssertTrue(ambigZh.contains("按 日/月/年（2 月 1 日）"), ambigZh)
        XCTAssertTrue(ambigZh.contains("2027-01-02"), ambigZh)
        XCTAssertTrue(ambigZh.contains("2027-02-01"), ambigZh)

        let ambigEn = try evalConvertJS("convertDate(testInputText, testInputLocale, \(ref))", text: "01/02/2027", locale: "en").toString() ?? ""
        XCTAssertTrue(ambigEn.contains("As MM/DD/YYYY (Jan 2)"), ambigEn)
        XCTAssertTrue(ambigEn.contains("As DD/MM/YYYY (Feb 1)"), ambigEn)

        // Unambiguous slash dates list only one interpretation
        let dmyOut = try evalConvertJS("convertDate(testInputText, testInputLocale, \(ref))", text: "25/12/2027", locale: "zh-Hans").toString() ?? ""
        XCTAssertFalse(dmyOut.contains("按 月/日/年"), dmyOut)
        XCTAssertTrue(dmyOut.contains("2027-12-25"), dmyOut)

        let sameOut = try evalConvertJS("convertDate(testInputText, testInputLocale, \(ref))", text: "05/05/2027", locale: "zh-Hans").toString() ?? ""
        XCTAssertFalse(sameOut.contains("按 月/日/年"), sameOut)
        XCTAssertTrue(sameOut.contains("2027-05-05"), sameOut)
    }
}
