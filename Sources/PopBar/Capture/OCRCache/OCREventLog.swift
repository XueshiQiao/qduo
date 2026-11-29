#if DEBUG
import Foundation

/// Debug builds only. The raw data of the Vision compile-cache experiment: one JSON object per line in
/// `~/Library/Logs/<AppName>/ocr-cache-monitor.jsonl`, read by `scripts/ocr-cache-report.py`.
///
/// Built to survive the process dying at any moment (crash, `kill`, another agent
/// rebuilding and relaunching the app):
/// - every event is ONE `write(2)` on a file opened with `O_APPEND`, then `fsync`,
///   so a line is either fully on disk or not there at all, and two processes
///   writing at once never interleave inside a line;
/// - the file is only ever appended to. When it passes 20 MB it is renamed with a
///   timestamp and a new one is started — nothing is ever deleted or rewritten;
/// - every line carries the process's session id, pid and a per-session sequence
///   number, so the report can tell where a process stopped and whether lines are missing.
final class OCREventLog {

    static let shared = OCREventLog()

    /// Short random id of this process run, on every line.
    let session = String(UUID().uuidString.prefix(8)).lowercased()
    let pid = Int(ProcessInfo.processInfo.processIdentifier)

    let directory: URL
    var fileURL: URL { directory.appendingPathComponent(Self.fileName) }

    static let fileName = "ocr-cache-monitor.jsonl"
    static let rotateBytes = 20 * 1024 * 1024

    private let lock = NSLock()
    private var seq = 0

    private init() {
        directory = FileLog.url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = .current
        return f
    }()

    static func iso(_ date: Date) -> String { isoFormatter.string(from: date) }

    /// Append one event. `fields` must be JSON-serializable (use `json(_:)` for Codable values).
    /// Safe to call from any thread. Returns the sequence number written.
    @discardableResult
    func write(_ type: String, _ fields: [String: Any] = [:], at date: Date = Date()) -> Int {
        lock.lock(); defer { lock.unlock() }
        seq += 1
        var object = fields
        object["type"] = type
        object["time"] = Self.iso(date)
        object["t"] = (date.timeIntervalSince1970 * 1000).rounded() / 1000
        object["session"] = session
        object["pid"] = pid
        object["seq"] = seq
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else {
            FileLog("OCR.Cache").error("could not encode event \(type)")
            return seq
        }
        data.append(0x0A)
        rotateIfNeeded()
        let fd = open(fileURL.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        guard fd >= 0 else {
            FileLog("OCR.Cache").error("could not open \(Self.fileName): errno \(errno)")
            return seq
        }
        let written = data.withUnsafeBytes { Foundation.write(fd, $0.baseAddress, data.count) }
        if written != data.count {
            FileLog("OCR.Cache").error("short write to \(Self.fileName): \(written) of \(data.count) bytes, errno \(errno)")
        }
        fsync(fd)
        close(fd)
        return seq
    }

    /// Renames a full file to `ocr-cache-monitor-<yyyyMMdd-HHmmss>.jsonl`. Never deletes.
    private func rotateIfNeeded() {
        let fm = FileManager.default
        guard let size = (try? fm.attributesOfItem(atPath: fileURL.path))?[.size] as? Int,
              size >= Self.rotateBytes else { return }
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        let target = directory.appendingPathComponent("ocr-cache-monitor-\(f.string(from: Date())).jsonl")
        try? fm.moveItem(at: fileURL, to: target)
    }

    /// A Codable value as a JSON object/array for `write`, dates as ISO strings.
    static func json<T: Encodable>(_ value: T) -> Any {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, enc in
            var c = enc.singleValueContainer()
            try c.encode(iso(date))
        }
        guard let data = try? encoder.encode(value),
              let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return NSNull() }
        return object
    }

    // MARK: - Reading back (for the previous-session check at launch)

    /// The parsed events of the last `maxBytes` of the current file (the first, probably cut, line dropped).
    func recentEvents(maxBytes: Int = 2 * 1024 * 1024) -> [[String: Any]] {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return [] }
        defer { try? handle.close() }
        let end = (try? handle.seekToEnd()) ?? 0
        let start = end > UInt64(maxBytes) ? end - UInt64(maxBytes) : 0
        try? handle.seek(toOffset: start)
        guard let data = try? handle.readToEnd() else { return [] }
        var lines = data.split(separator: 0x0A, omittingEmptySubsequences: true)
        if start > 0, !lines.isEmpty { lines.removeFirst() }
        return lines.compactMap { try? JSONSerialization.jsonObject(with: Data($0)) as? [String: Any] }
    }
}
#endif
