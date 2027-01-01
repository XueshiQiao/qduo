import Foundation

/// An appointment as it is written in a message, made into a calendar file.
///
/// The file is opened in the calendar app, which shows it and asks which
/// calendar to put it in: nothing is added without that, and QDuo needs no
/// access to the calendars.
struct EventDraft: Equatable {
    var title: String
    var start: Date
    var end: Date
    /// A day without an hour.
    var isAllDay = false
    var notes: String

    private static let day = pattern(#"\d{4}[-/.年]|\d{1,2}\s*[月/]\s*\d{1,2}|\d\s*[号號日]|[周週曜]|星期|礼拜|禮拜|今[天日晚]|[明后後][天日]|明晚|本日|"#
        + #"\b(?:mon|tues?|wed(?:nes)?|thu(?:rs)?|fri|sat(?:ur)?|sun)(?:day)?\b|\b(?:jan|feb|mar|apr|may|june?|july?|aug|sept?|oct|nov|dec)[a-z]*\b|\b(?:today|tonight|tomorrow)\b"#)
    private static let clock = pattern(#"\d{1,2}\s*[:：]\s*\d{2}|[0-9一二三四五六七八九十两兩]{1,3}\s*[点點时時](?![间間候])|\b\d{1,2}\s*[ap]\.?m\b|"#
        + #"[上下中][午]|[早晚]上|傍晚|午[前後]|\b(?:noon|morning|afternoon|evening|tonight)\b"#)
    /// "15号" without its month, which the system does not read.
    private static let bareDay = pattern(#"(?<![月\d/-])(\d{1,2})\s*[号號日](?![线線])"#)

    private static func pattern(_ text: String) -> NSRegularExpression { try! NSRegularExpression(pattern: text, options: .caseInsensitive) }

    /// Nil: no day and no hour in it.
    ///
    ///     a day and an hour, together or apart ("1月8日（周五）下午3点") → that moment
    ///     only an hour → today, or tomorrow when it has passed
    ///     only a day   → the whole day
    init?(_ text: String, now: Date = Date(), calendar: Calendar = .current) {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) else { return nil }
        let whole = NSRange(text.startIndex..., in: text), ns = text as NSString
        let found = detector.matches(in: text, range: whole).filter { $0.date != nil }
        func says(_ expression: NSRegularExpression, _ match: NSTextCheckingResult) -> Bool {
            expression.firstMatch(in: text, range: match.range) != nil
        }
        let dated = found.first { says(Self.day, $0) }
        let timed = dated.flatMap { says(Self.clock, $0) ? $0 : nil } ?? found.first { says(Self.clock, $0) }
        var used = found.map(\.range)
        var date = dated?.date
        if date == nil, let bare = Self.bareDay.firstMatch(in: text, range: whole), let number = Int(ns.substring(with: bare.range(at: 1))), (1...31).contains(number) {
            date = calendar.nextDate(after: calendar.startOfDay(for: now).addingTimeInterval(-1), matching: DateComponents(day: number, hour: 0), matchingPolicy: .strict)
            used.append(bare.range)
        }
        guard date != nil || timed != nil else { return nil }
        if let time = timed?.date {
            let hour = calendar.dateComponents([.hour, .minute], from: time)
            if let date, dated !== timed {
                start = calendar.date(bySettingHour: hour.hour ?? 0, minute: hour.minute ?? 0, second: 0, of: date) ?? date
            } else {
                start = date == nil && time < now ? calendar.date(byAdding: .day, value: 1, to: time) ?? time : time
            }
            let length = timed?.duration ?? 0
            end = start.addingTimeInterval(length > 0 && length < 86_400 ? length : 3600)
        } else {
            start = calendar.startOfDay(for: date ?? now)
            end = calendar.date(byAdding: .day, value: 1, to: start) ?? start
            isAllDay = true
        }
        title = Self.title(of: text, without: used)
        notes = text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The first thing said that is not the time: "三楼会议室开项目启动会".
    private static func title(of text: String, without used: [NSRange]) -> String {
        let rest = NSMutableString(string: text)
        for range in used.sorted(by: { $0.location > $1.location }) { rest.replaceCharacters(in: range, with: "\n") }
        let pieces = (rest as String).components(separatedBy: CharacterSet(charactersIn: "\n,，。;；:：、!！")).map { piece in
            piece.trimmingCharacters(in: .whitespaces.union(.punctuationCharacters))
                .replacingOccurrences(of: #"(?:定在|改到|改在|安排在|[在于於]|\s(?:on|at|from|is|by))$|^(?:在|于|on |at |from )"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
        }
        let found = pieces.first { $0.filter(\.isLetter).count >= 2 } ?? text.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(found.prefix(80))
    }

    /// What the popup's history says of it.
    var summary: String {
        let format = DateFormatter()
        format.locale = LocalizationOverride.locale
        format.dateStyle = .medium
        format.timeStyle = isAllDay ? .none : .short
        return format.string(from: start) + "  " + title
    }

    // MARK: - The file

    func calendarFile(id: String = UUID().uuidString, now: Date = Date(), calendar: Calendar = .current) -> String {
        let moment = DateFormatter()
        moment.locale = Locale(identifier: "en_US_POSIX")
        moment.timeZone = TimeZone(identifier: "UTC")
        moment.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let day = DateFormatter()
        day.locale = moment.locale
        day.timeZone = calendar.timeZone
        day.dateFormat = "yyyyMMdd"
        func time(_ name: String, _ date: Date) -> String {
            isAllDay ? "\(name);VALUE=DATE:\(day.string(from: date))" : "\(name):\(moment.string(from: date))"
        }
        return ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//QDuo//EN", "BEGIN:VEVENT", "UID:\(id)", "DTSTAMP:\(moment.string(from: now))",
                time("DTSTART", start), time("DTEND", end), "SUMMARY:\(Self.escaped(title))", "DESCRIPTION:\(Self.escaped(notes))",
                "END:VEVENT", "END:VCALENDAR", ""].map(Self.folded).joined(separator: "\r\n")
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: ";", with: "\\;").replacingOccurrences(of: ",", with: "\\,")
            .replacingOccurrences(of: "\r\n", with: "\\n").replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\r", with: "\\n")
    }

    /// A line of a calendar file has at most 75 bytes; the next begins with a space.
    private static func folded(_ line: String) -> String {
        var out = "", length = 0
        for character in line {
            let size = String(character).utf8.count
            if length + size > 75 { out += "\r\n "; length = 1 }
            out.append(character)
            length += size
        }
        return out
    }

    /// Off the main thread. The files of earlier events go: the calendar has read them.
    func write() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("qduo-events", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for old in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let written = (try? old.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
            if old.pathExtension == "ics", written < Date().addingTimeInterval(-3600) { try? FileManager.default.removeItem(at: old) }
        }
        let file = folder.appendingPathComponent(UUID().uuidString + ".ics")
        try Data(calendarFile().utf8).write(to: file)
        return file
    }
}
