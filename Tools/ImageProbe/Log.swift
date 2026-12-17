import Foundation

/// Every line goes both to `probe.log` in the run folder and to the terminal.
/// Each line carries the wall-clock time, the seconds since the probe started,
/// and which thread wrote it (`M` = main thread, `B` = a background thread), so
/// the log also shows whether any slow call ran on the main thread.
final class ProbeLog {
    static var shared: ProbeLog!

    let dir: URL
    let filesDir: URL
    private let handle: FileHandle
    private let queue = DispatchQueue(label: "probe.log")
    private let start = Date()
    private let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    init(dir: URL) throws {
        self.dir = dir
        filesDir = dir.appendingPathComponent("files", isDirectory: true)
        try FileManager.default.createDirectory(at: filesDir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("probe.log")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        handle = try FileHandle(forWritingTo: file)
    }

    /// Every message passes through `Redact.scrub` once more on its way out, so
    /// a name, address or account that slipped past the per-field masking (an
    /// app's bundle ID, a window owner name) still never reaches the file.
    func log(_ tag: String, _ message: String) {
        let message = Redact.scrub(message)
        let now = Date()
        let thread = Thread.isMainThread ? "M" : "B"
        queue.async { [self] in
            let line = "\(clock.string(from: now)) +\(String(format: "%8.3f", now.timeIntervalSince(start)))s \(thread) [\(tag)] \(message)\n"
            let data = Data(line.utf8)
            handle.write(data)
            FileHandle.standardOutput.write(data)
        }
    }

    /// Wait until every queued line is written. Only called on the way out.
    func flush() { queue.sync {} }
}

func log(_ tag: String, _ message: String) { ProbeLog.shared.log(tag, message) }

func ms(since date: Date) -> String { String(format: "%.1fms", Date().timeIntervalSince(date) * 1000) }
