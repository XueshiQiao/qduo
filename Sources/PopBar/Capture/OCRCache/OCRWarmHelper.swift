import Foundation

/// Repairs Vision's compile cache from a FRESH process.
///
/// Measured 2026-11-27 on macOS 27.0.1: when the compile cache folder
/// (`~/Library/Caches/<bundle id>/com.apple.e5rt.e5bundlecache`) disappears under a
/// running process, that process does NOT recompile. Every recognition fails within
/// ~5–20 ms with `e5rtError("e5rt_execution_stream_operation_create_precompiled_compute_operation_with_options call failed", 13)`,
/// for as long as you wait. A new process of the same executable does recompile
/// (about 25–28 s), and the broken process works again about 2 s after the new one
/// starts. Putting the folder back has the same effect.
///
/// So the repair is: run this same executable as a child with `--ocr-warm-helper`.
/// It branches off in `main.swift` before NSApplication exists (no menu bar icon, no
/// hotkeys), recognizes the built-in probe image once, prints one JSON line and exits.
/// Same executable = same bundle id = same cache folder.
enum OCRWarmHelper {

    static let argument = "--ocr-warm-helper"

    static func shouldRun(_ args: [String]) -> Bool { args.contains(argument) }

    /// The child's whole job. Exit code 0 = the probe text came back right.
    static func run() -> Int32 {
        let pass = TextRecognizer.recognizeProbeNow()
        let object: [String: Any] = ["recognizeMs": pass.ms, "text": pass.text, "error": pass.error as Any? ?? NSNull(),
                                     "pid": Int(ProcessInfo.processInfo.processIdentifier)]
        if let data = try? JSONSerialization.data(withJSONObject: object), let line = String(data: data, encoding: .utf8) {
            print(line)
        }
        fflush(stdout)
        return OCRCacheModel.textMatches(pass.text) && pass.error == nil ? 0 : 1
    }

    /// What one repair run did.
    struct Result {
        let launched: Bool
        let exitCode: Int32?
        let timedOut: Bool
        let durationMs: Int
        let childPid: Int?
        let childRecognizeMs: Int?
        let childText: String?
        let childError: String?
        let launchError: String?

        var json: [String: Any] {
            ["launched": launched, "exitCode": exitCode.map { Int($0) } as Any? ?? NSNull(), "timedOut": timedOut,
             "durationMs": durationMs, "childPid": childPid as Any? ?? NSNull(),
             "childRecognizeMs": childRecognizeMs as Any? ?? NSNull(), "childText": childText as Any? ?? NSNull(),
             "childTextOK": childText.map(OCRCacheModel.textMatches) as Any? ?? NSNull(),
             "childError": childError as Any? ?? NSNull(), "launchError": launchError as Any? ?? NSNull()]
        }
    }

    private static let lock = NSLock()

    /// Launch the child and wait for it (at most `timeout`; then it is killed by its PID).
    /// Blocking — call off the main thread. Only one child at a time; a second caller
    /// waits for the first one's child to finish and then runs its own (which is then fast).
    static func repair(timeout: TimeInterval = 180) -> Result {
        lock.lock(); defer { lock.unlock() }
        let start = Date()
        func ms() -> Int { Int(Date().timeIntervalSince(start) * 1000) }
        guard let exe = Bundle.main.executableURL else {
            return Result(launched: false, exitCode: nil, timedOut: false, durationMs: 0, childPid: nil,
                          childRecognizeMs: nil, childText: nil, childError: nil, launchError: "no executable URL")
        }
        let process = Process()
        process.executableURL = exe
        process.arguments = [argument]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do {
            try process.run()
        } catch {
            return Result(launched: false, exitCode: nil, timedOut: false, durationMs: ms(), childPid: nil,
                          childRecognizeMs: nil, childText: nil, childError: nil, launchError: String(describing: error))
        }
        let pid = Int(process.processIdentifier)
        var timedOut = false
        if done.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            kill(pid_t(pid), SIGKILL)
            _ = done.wait(timeout: .now() + 5)
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let parsed = String(data: data, encoding: .utf8)?
            .split(separator: "\n").last
            .flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        return Result(launched: true, exitCode: timedOut ? nil : process.terminationStatus, timedOut: timedOut,
                      durationMs: ms(), childPid: pid, childRecognizeMs: parsed?["recognizeMs"] as? Int,
                      childText: parsed?["text"] as? String, childError: parsed?["error"] as? String, launchError: nil)
    }
}
