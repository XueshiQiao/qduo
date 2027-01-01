import XCTest

/// The appointment in a message, and the file the calendar app is given.
final class EventDraftTests: XCTestCase {

    private var calendar: Calendar { .current }

    private func parts(_ text: String) -> (title: String, hour: Int, minute: Int, day: DateComponents, minutes: Int, isAllDay: Bool)? {
        guard let event = EventDraft(text) else { return nil }
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: event.start)
        return (event.title, c.hour!, c.minute!, DateComponents(year: c.year, month: c.month, day: c.day), Int(event.end.timeIntervalSince(event.start) / 60), event.isAllDay)
    }

    private func day(in days: Int) -> DateComponents {
        calendar.dateComponents([.year, .month, .day], from: calendar.date(byAdding: .day, value: days, to: Date())!)
    }

    func testADayAndAnHour() throws {
        let tomorrow = try XCTUnwrap(parts("明天下午三点和设计开会"))
        XCTAssertEqual(tomorrow.title, "和设计开会")
        XCTAssertEqual([tomorrow.hour, tomorrow.minute, tomorrow.minutes], [15, 0, 60])
        XCTAssertEqual(tomorrow.day, day(in: 1))
        let checkup = try XCTUnwrap(parts("体检预约：2031-02-18 08:00，空腹，带身份证"))
        XCTAssertEqual(checkup.title, "体检预约")
        XCTAssertEqual(checkup.day, DateComponents(year: 2031, month: 2, day: 18))
        XCTAssertEqual(checkup.hour, 8)
        let dinner = try XCTUnwrap(parts("Dinner with the Parkers, Saturday at 7pm"))
        XCTAssertEqual(dinner.title, "Dinner with the Parkers")
        XCTAssertEqual(dinner.hour, 19)
    }

    func testTheDayAndTheHourApart() throws {
        let meeting = try XCTUnwrap(parts("1月8日（周五）下午3点，三楼会议室开项目启动会"))
        XCTAssertEqual(meeting.title, "三楼会议室开项目启动会")
        XCTAssertEqual([meeting.day.month, meeting.day.day, meeting.hour], [1, 8, 15])
        let parents = try XCTUnwrap(parts("家长会定在15号晚上7点，地点在多功能厅"))
        XCTAssertEqual(parents.title, "家长会")
        XCTAssertEqual([parents.day.day, parents.hour], [15, 19])
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(EventDraft("家长会定在15号晚上7点")).start, calendar.startOfDay(for: Date()))
    }

    func testFromOneHourToAnother() throws {
        let review = try XCTUnwrap(parts("明天上午10:30-11:00 过一遍首页改版"))
        XCTAssertEqual([review.hour, review.minute, review.minutes], [10, 30, 30])
    }

    func testOnlyADayAndOnlyAnHour() throws {
        XCTAssertTrue(try XCTUnwrap(parts("2031-03-12 牙医复诊")).isAllDay)
        let evening = try XCTUnwrap(EventDraft("20:00 读书会"))
        XCTAssertFalse(evening.isAllDay)
        XCTAssertGreaterThan(evening.start, Date(), "an hour that has passed is tomorrow's")
        XCTAssertNil(EventDraft("好的，我看一下"))
        XCTAssertNil(EventDraft("霸王别姬"))
    }

    func testTheFile() throws {
        var event = try XCTUnwrap(EventDraft("体检预约：2031-02-18 08:00，空腹；带身份证\n三楼"))
        event.title = String(repeating: "长", count: 60)
        let file = event.calendarFile(id: "x")
        XCTAssertTrue(file.hasPrefix("BEGIN:VCALENDAR\r\nVERSION:2.0\r\n"))
        XCTAssertTrue(file.hasSuffix("END:VEVENT\r\nEND:VCALENDAR\r\n"))
        XCTAssertTrue(file.contains("空腹\\;带身份证\\n三楼") || file.replacingOccurrences(of: "\r\n ", with: "").contains("空腹；带身份证\\n三楼"))
        for line in file.components(separatedBy: "\r\n") { XCTAssertLessThanOrEqual(line.utf8.count, 75) }
        let utc = DateFormatter()
        utc.locale = Locale(identifier: "en_US_POSIX"); utc.timeZone = TimeZone(identifier: "UTC"); utc.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        XCTAssertTrue(file.contains("DTSTART:" + utc.string(from: event.start)))
        XCTAssertTrue(try XCTUnwrap(EventDraft("2031-03-12 牙医复诊")).calendarFile().contains("DTSTART;VALUE=DATE:20310312\r\nDTEND;VALUE=DATE:20310313"))
        let written = try event.write()
        XCTAssertEqual(written.pathExtension, "ics")
        try FileManager.default.removeItem(at: written)
    }

    func testTheQRCodeCanBeReadBack() throws {
        let address = "https://example.com/a?id=3&name=%E4%B8%AD"
        let picture = try XCTUnwrap(QRCode.image(of: address))
        let detector = try XCTUnwrap(CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
        let image = CIImage(cgImage: try XCTUnwrap(picture.cgImage(forProposedRect: nil, context: nil, hints: nil)))
        XCTAssertEqual(detector.features(in: image).compactMap { ($0 as? CIQRCodeFeature)?.messageString }, [address])
        XCTAssertNil(QRCode.image(of: String(repeating: "a", count: 4000)))
    }
}
