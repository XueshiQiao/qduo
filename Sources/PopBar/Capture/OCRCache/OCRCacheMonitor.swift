#if DEBUG
import AppKit
import IOKit.ps
import Darwin

/// The Vision compile-cache experiment (docs/ocr-cache-monitor-plan.md). Debug builds only,
/// and only when launched with `--ocr-cache-monitor`.
///
/// Keeps Vision's compiled text-recognition models warm and records, as raw events in
/// `OCREventLog`, every check it makes, so a day of data shows how often the compile
/// cache is lost, who notices first, and whether the warm-up repairs it.
///
/// Schedule (all on the main thread):
///   - a full ROUND when monitoring starts (app launch / Screenshot Text turned on), after
///     every wake from sleep, and whenever the last round started 30 min ago;
///   - a FILE CHECK every 5 min; if it finds the cache incomplete, a round right away.
/// A round = file check → probe recognition → file check → (if the probe was not warm)
/// a second probe to confirm the repair. Launch with `--ocr-monitor-fast` to shorten the
/// intervals to 20 s / 60 s for testing.
final class OCRCacheMonitor {

    static let shared = OCRCacheMonitor()

    /// Off unless a Debug build is launched with `--ocr-cache-monitor` (or the faster
    /// `--ocr-monitor-fast`). The 48-hour run ended on 2026-11-29; the code stays for
    /// the next experiment. Release builds do not contain this file at all.
    static let isEnabled: Bool = CommandLine.arguments.contains("--ocr-cache-monitor")
        || CommandLine.arguments.contains("--ocr-monitor-fast")

    private static let log = FileLog("OCR.Cache")
    private let events = OCREventLog.shared

    let fast = CommandLine.arguments.contains("--ocr-monitor-fast")
    var fileCheckInterval: TimeInterval { fast ? 20 : 300 }
    var roundInterval: TimeInterval { fast ? 60 : 1800 }
    var tickInterval: TimeInterval { fast ? 5 : 30 }

    // Main-thread state.
    private var sessionStarted = false
    private var running = false
    private var everRan = false
    private var timer: DispatchSourceTimer?
    private var lastTick: Date?
    private var lastFileCheck: Date?
    private var lastFileState: OCRCacheModel.FileState?
    private var lastRoundStart: Date?
    private var roundInProgress: Int?
    private var roundCounter = 0
    /// The file-check signature that already raised an alarm; the same state does not alarm twice.
    private var alarmedSignature: String?
    private var lastSleep: Date?
    private var lastWake: Date?
    private let processStart = Date()
    private var state = PersistedState()

    /// Read from the OCR queue (user recognitions), so behind a lock.
    private let summaryLock = NSLock()
    private var lastRoundSummary: (id: Int, end: Date, verdict: String)?
    private var activeRound: Int?

    // MARK: - Persisted state

    /// What must survive a restart: which models a warm cache has, and which executable /
    /// macOS build last came back warm (to tell a first compile from an invalidation).
    struct PersistedState: Codable {
        var baselines: [String: [String]] = [:]
        var lastWarmBinary: String?
        var lastWarmOSBuild: String?
        var lastWarmAt: Date?
    }

    private var stateURL: URL { events.directory.appendingPathComponent("ocr-cache-monitor-state.json") }

    private func loadState() {
        guard let data = try? Data(contentsOf: stateURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let s = try? decoder.decode(PersistedState.self, from: data) { state = s }
    }

    private func saveState() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(state) { try? data.write(to: stateURL, options: .atomic) }
    }

    // MARK: - Environment

    static let osBuild: String = sysctlString("kern.osversion") ?? "unknown"
    static let osVersion: String = {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }()

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }

    private static let bootTime: Date? = {
        var tv = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &tv, &size, nil, 0) == 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(tv.tv_sec))
    }()

    /// Identifies the executable on disk: changes with every build, even at the same version.
    static let binaryID: String = {
        guard let path = Bundle.main.executablePath,
              let attrs = try? FileManager.default.attributesOfItem(atPath: path) else { return "unknown" }
        let mtime = (attrs[.modificationDate] as? Date).map { Int($0.timeIntervalSince1970) } ?? 0
        let size = attrs[.size] as? Int ?? 0
        return "\(mtime)-\(size)"
    }()

    static var appVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?" }
    static var appBuild: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?" }

    var cacheRoot: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Brand.bundleID, isDirectory: true)
            .appendingPathComponent(OCRCacheModel.cacheFolderName, isDirectory: true)
    }

    private func inspect() -> OCRCacheModel.Snapshot {
        OCRCacheModel.inspect(cacheRoot: cacheRoot, osBuild: Self.osBuild, baseline: state.baselines[Self.osBuild])
    }

    private static func minutes(_ from: Date?, _ to: Date = Date()) -> Any {
        guard let from else { return NSNull() }
        return (to.timeIntervalSince(from) / 60 * 10).rounded() / 10
    }

    /// The context attached to every round and file check.
    private func env() -> [String: Any] {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let values = try? home.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        func gb(_ v: Int64?) -> Any { v.map { (Double($0) / 1e9 * 10).rounded() / 10 } ?? NSNull() }
        let info = ProcessInfo.processInfo
        return [
            "appUptimeMin": Self.minutes(processStart),
            "sinceWakeMin": Self.minutes(lastWake),
            "sinceSleepMin": Self.minutes(lastSleep),
            "sinceLastRoundMin": Self.minutes(lastRoundStart),
            "freeDiskGB": gb(values?.volumeAvailableCapacity.map(Int64.init)),
            "freeDiskImportantGB": gb(values?.volumeAvailableCapacityForImportantUsage),
            "onAC": Self.onACPower() as Any? ?? NSNull(),
            "lowPower": info.isLowPowerModeEnabled,
            "thermal": ["nominal", "fair", "serious", "critical"][min(info.thermalState.rawValue, 3)],
        ]
    }

    private static func onACPower() -> Bool? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() as String? else { return nil }
        return type == kIOPMACPowerKey
    }

    // MARK: - Start / stop

    /// Start monitoring (idempotent). Main thread only.
    func start() {
        guard Self.isEnabled else { return }
        dispatchPrecondition(condition: .onQueue(.main))
        beginSessionIfNeeded()
        guard !running else { return }
        running = true
        let trigger = everRan ? "enabled" : "launch"
        everRan = true
        events.write("monitor_start", ["trigger": trigger, "fast": fast,
                                       "fileCheckIntervalSec": fileCheckInterval, "roundIntervalSec": roundInterval])
        let schedule = "文件检查每 \(Int(fileCheckInterval)) 秒，完整的一轮每 \(Int(roundInterval)) 秒\(fast ? "（快速测试模式）" : "")"
        Self.log.info("监测开始（\(trigger == "launch" ? "App 启动" : "打开 Screenshot Text")）：\(schedule)")
        startTimer()
        runRound(trigger: trigger)
    }

    /// Stop monitoring (Screenshot Text turned off). Main thread only.
    func stop() {
        guard Self.isEnabled, running else { return }
        running = false
        timer?.cancel()
        timer = nil
        events.write("monitor_stop", [:])
        Self.log.info("监测停止（关闭了 Screenshot Text）")
    }

    private func startTimer() {
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + tickInterval, repeating: tickInterval, leeway: .seconds(2))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    private func tick() {
        guard running else { return }
        let now = Date()
        if let previous = lastTick, now.timeIntervalSince(previous) > tickInterval * 3 {
            let slept = lastSleep.map { $0 > previous } ?? false
            events.write("tick_gap", ["gapSec": Int(now.timeIntervalSince(previous)), "expectedSec": Int(tickInterval),
                                      "sleptInBetween": slept])
        }
        lastTick = now
        guard roundInProgress == nil else { return }
        if lastRoundStart.map({ now.timeIntervalSince($0) >= roundInterval }) ?? true {
            runRound(trigger: "timer")
        } else if lastFileCheck.map({ now.timeIntervalSince($0) >= fileCheckInterval }) ?? true {
            fileCheck()
        }
    }

    // MARK: - Session (process) bookkeeping

    private func beginSessionIfNeeded() {
        guard !sessionStarted else { return }
        sessionStarted = true
        loadState()
        events.write("session_start", [
            "appVersion": Self.appVersion, "appBuild": Self.appBuild, "bundleID": Brand.bundleID,
            "flavor": Brand.bundleID == Brand.baseID ? "release" : "debug",
            "binaryID": Self.binaryID, "osVersion": Self.osVersion, "osBuild": Self.osBuild,
            "bootTime": Self.bootTime.map(OCREventLog.iso) ?? NSNull(),
            "args": Array(CommandLine.arguments.dropFirst()),
            "cacheRoot": cacheRoot.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"),
            "persistedState": OCREventLog.json(state),
        ])
        reportPreviousSessions()

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.lastSleep = Date()
            self?.events.write("system_sleep", [:])
            Self.log.info("电脑进入睡眠")
        }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.lastWake = Date()
            self.events.write("system_wake", ["sleptMin": Self.minutes(self.lastSleep)])
            Self.log.info("电脑从睡眠中唤醒（睡了 \(Self.minutes(self.lastSleep)) 分钟）")
            if self.running { self.runRound(trigger: "wake") }
        }
        for (name, type) in [(NSWorkspace.screensDidSleepNotification, "screens_sleep"),
                             (NSWorkspace.screensDidWakeNotification, "screens_wake"),
                             (NSWorkspace.sessionDidResignActiveNotification, "user_session_inactive"),
                             (NSWorkspace.sessionDidBecomeActiveNotification, "user_session_active")] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.events.write(type, [:]) }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            self?.events.write("session_end", ["reason": "quit", "roundInProgress": self?.roundInProgress as Any? ?? NSNull()])
        }
    }

    /// For every earlier process whose last line is not a `session_end` and that has not
    /// been reported yet: say how it most likely ended (crash report found / still running /
    /// killed or force-quit), and whether it died in the middle of a round.
    private func reportPreviousSessions() {
        let recent = events.recentEvents()
        let reported = Set(recent.filter { $0["type"] as? String == "previous_session" }.compactMap { $0["about"] as? String })
        var bySession: [String: [[String: Any]]] = [:]
        var order: [String] = []
        for e in recent {
            guard let s = e["session"] as? String, s != events.session else { continue }
            if bySession[s] == nil { order.append(s) }
            bySession[s, default: []].append(e)
        }
        for s in order where !reported.contains(s) {
            guard let lines = bySession[s], let last = lines.last,
                  lines.contains(where: { $0["type"] as? String == "session_start" }) else { continue }
            let ended = lines.contains { $0["type"] as? String == "session_end" }
            if ended { continue }
            let pid = last["pid"] as? Int ?? -1
            let alive = pid > 0 && Self.isSameApp(pid: pid)
            let started = Set(lines.filter { $0["type"] as? String == "round_start" }.compactMap { $0["round"] as? Int })
            let finished = Set(lines.filter { $0["type"] as? String == "round_end" }.compactMap { $0["round"] as? Int })
            let open = started.subtracting(finished).sorted()
            let lastT = last["t"] as? Double ?? 0
            let crashes = alive ? [] : Self.crashReports(pid: pid, after: Date(timeIntervalSince1970: lastT - 1))
            let cause = alive ? "stillRunning" : (crashes.isEmpty ? "killedOrForceQuit" : "crashed")
            events.write("previous_session", [
                "about": s, "aboutPid": pid, "lastSeq": last["seq"] ?? NSNull(), "lastType": last["type"] ?? NSNull(),
                "lastTime": last["time"] ?? NSNull(), "openRounds": open, "crashReports": crashes, "cause": cause,
            ])
            let what = ["stillRunning": "还在运行（两个进程同时在跑）", "crashed": "崩溃了（有崩溃报告）",
                        "killedOrForceQuit": "没有正常退出（没有崩溃报告，多半是被 kill 或强制退出）"][cause] ?? cause
            Self.log.warn("上一个进程 \(s)（pid \(pid)）\(what)；最后一条记录在 \(last["time"] ?? "?")\(open.isEmpty ? "" : "，第 \(open) 轮没做完")")
        }
    }

    private static func isSameApp(pid: Int) -> Bool {
        guard kill(pid_t(pid), 0) == 0 else { return false }
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(Int32(pid), &buffer, UInt32(buffer.count)) > 0 else { return false }
        return String(cString: buffer) == Bundle.main.executablePath
    }

    /// Crash reports (`.ips`) of this app for `pid`, written after `after`.
    private static func crashReports(pid: Int, after: Date) -> [String] {
        let dir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs/DiagnosticReports")
        let name = ProcessInfo.processInfo.processName
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files.filter { url in
            guard url.lastPathComponent.hasPrefix(name), url.pathExtension == "ips",
                  let m = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  m >= after, let text = try? String(contentsOf: url, encoding: .utf8) else { return false }
            return text.contains("\"pid\" : \(pid),") || text.contains("\"pid\":\(pid),")
        }.map(\.lastPathComponent).sorted()
    }

    // MARK: - File check

    private func fileCheck() {
        let now = Date()
        let snap = inspect()
        let since = lastFileCheck.map { Int(now.timeIntervalSince($0)) }
        lastFileCheck = now
        events.write("file_check", ["state": snap.state.rawValue, "snapshot": OCREventLog.json(snap),
                                    "sinceLastFileCheckSec": since as Any? ?? NSNull(), "env": env()])
        if snap.state != lastFileState {
            let previous = lastFileState.map(Self.stateName) ?? "无"
            Self.log.info("文件检查：\(Self.describe(snap))（上次：\(previous)）")
        }
        lastFileState = snap.state
        if snap.state == .complete { alarmedSignature = nil }
        if snap.state.claimsUsable == false, snap.signature != alarmedSignature, running {
            alarmedSignature = snap.signature
            Self.log.warn("文件检查发现编译缓存不完整：\(Self.describe(snap)) → 马上补一轮")
            runRound(trigger: "fileCheckAlarm")
        }
    }

    static func stateName(_ s: OCRCacheModel.FileState) -> String {
        switch s {
        case .complete: return "完整"
        case .missingModels: return "缺了模型"
        case .noBuildDirectory: return "目录不存在"
        case .emptyFiles: return "有空文件"
        case .noBaseline: return "还没有基准"
        }
    }

    static func describe(_ s: OCRCacheModel.Snapshot) -> String {
        var text = "\(stateName(s.state))（\(s.models) 个模型，\(s.bytes / 1024) KB）"
        if !s.missing.isEmpty { text += "，缺 \(s.missing.map { String($0.prefix(8)) })" }
        return text
    }

    // MARK: - Round

    /// Ask for a round from outside (a user recognition just needed a repair). Main thread.
    func requestRound(trigger: String) {
        guard Self.isEnabled, running else { return }
        runRound(trigger: trigger)
    }

    private func runRound(trigger: String) {
        dispatchPrecondition(condition: .onQueue(.main))
        if let busy = roundInProgress {
            events.write("round_skipped", ["trigger": trigger, "busyRound": busy])
            Self.log.info("第 \(busy) 轮还没做完，这次（\(trigger)）不再发起新的一轮")
            return
        }
        roundCounter += 1
        let id = roundCounter
        let started = Date()
        roundInProgress = id
        summaryLock.lock(); activeRound = id; summaryLock.unlock()
        let history = OCRCacheModel.History(
            neverWarm: state.lastWarmAt == nil,
            buildChanged: state.lastWarmBinary != nil && state.lastWarmBinary != Self.binaryID,
            osChanged: state.lastWarmOSBuild != nil && state.lastWarmOSBuild != Self.osBuild)
        let before = inspect()
        let envAtStart = env()
        lastRoundStart = started
        lastFileCheck = started
        lastFileState = before.state
        events.write("round_start", ["round": id, "trigger": trigger, "before": OCREventLog.json(before),
                                     "history": OCREventLog.json(history),
                                     "baseline": state.baselines[Self.osBuild] as Any? ?? NSNull(), "env": envAtStart])

        TextRecognizer.probe(label: "probe1") { [weak self] p1 in
            guard let self else { return }
            let r1 = OCRCacheModel.classify(recognizeMs: p1.recognizeMs, text: p1.text, error: p1.error)
            let after = self.inspect()
            if r1 == .warm {
                self.finishRound(id: id, trigger: trigger, started: started, history: history, before: before,
                                 p1: p1, r1: r1, after: after, repair: nil, p2: nil, r2: nil, after2: nil, env: envAtStart)
                return
            }
            // Cold = this process just recompiled by itself; abnormal = it cannot, and only a
            // fresh process can repair it (see `OCRWarmHelper`). Either way, probe once more.
            let probeAgain = { (repair: OCRWarmHelper.Result?) in
                TextRecognizer.probe(label: "probe2") { p2 in
                    let r2 = OCRCacheModel.classify(recognizeMs: p2.recognizeMs, text: p2.text, error: p2.error)
                    self.finishRound(id: id, trigger: trigger, started: started, history: history, before: before,
                                     p1: p1, r1: r1, after: after, repair: repair, p2: p2, r2: r2, after2: self.inspect(),
                                     env: envAtStart)
                }
            }
            if r1 == .abnormal {
                Self.log.warn("第 \(id) 轮探测异常\(p1.error.map { "（\($0)）" } ?? "")→ 启动一个新进程来修复编译缓存")
                DispatchQueue.global(qos: .userInitiated).async {
                    let repair = OCRWarmHelper.repair()
                    DispatchQueue.main.async { probeAgain(repair) }
                }
            } else {
                probeAgain(nil)
            }
        }
    }

    private func probeJSON(_ p: TextRecognizer.ProbeRun, _ r: OCRCacheModel.ProbeResult) -> [String: Any] {
        ["waitMs": p.waitMs, "recognizeMs": p.recognizeMs, "text": p.text,
         "textOK": OCRCacheModel.textMatches(p.text), "error": p.error as Any? ?? NSNull(), "result": r.rawValue]
    }

    private func finishRound(id: Int, trigger: String, started: Date, history: OCRCacheModel.History,
                             before: OCRCacheModel.Snapshot,
                             p1: TextRecognizer.ProbeRun, r1: OCRCacheModel.ProbeResult, after: OCRCacheModel.Snapshot,
                             repair: OCRWarmHelper.Result?, p2: TextRecognizer.ProbeRun?, r2: OCRCacheModel.ProbeResult?, after2: OCRCacheModel.Snapshot?,
                             env envAtStart: [String: Any]) {
        let verdict = OCRCacheModel.verdict(first: r1, second: r2, history: history)
        let accuracy = OCRCacheModel.accuracy(before: before.state, first: r1)
        let finalWarm = (r2 ?? r1) == .warm
        let finalSnap = after2 ?? after
        let baselineBefore = state.baselines[Self.osBuild]
        if finalWarm {
            state.baselines[Self.osBuild] = finalSnap.contentModels
            state.lastWarmBinary = Self.binaryID
            state.lastWarmOSBuild = Self.osBuild
            state.lastWarmAt = Date()
            saveState()
        }
        var fields: [String: Any] = [
            "round": id, "trigger": trigger, "verdict": verdict.rawValue, "fileCheckAccuracy": accuracy.rawValue,
            "beforeState": before.state.rawValue, "probe1": probeJSON(p1, r1), "after": OCREventLog.json(after),
            "durationMs": Int(Date().timeIntervalSince(started) * 1000), "history": OCREventLog.json(history),
            "baselineBefore": baselineBefore as Any? ?? NSNull(), "baselineAfter": state.baselines[Self.osBuild] as Any? ?? NSNull(),
            "env": envAtStart,
        ]
        if let p2, let r2 { fields["probe2"] = probeJSON(p2, r2) }
        if let repair { fields["repair"] = repair.json }
        fields["repairedBy"] = r1 == .warm ? NSNull() : (repair != nil ? "freshProcess" : "thisProcess")
        if let after2 { fields["after2"] = OCREventLog.json(after2) }
        events.write("round_end", fields)
        lastFileState = finalSnap.state

        let triggerName = ["launch": "App 启动", "enabled": "打开 Screenshot Text", "wake": "睡眠唤醒",
                           "timer": "定时", "fileCheckAlarm": "文件检查报警", "userFailure": "用户识别失败"][trigger] ?? trigger
        let verdictName = ["normal": "正常", "coldFirstEver": "首次编译", "coldAfterOSUpdate": "macOS 更新后首次编译",
                           "coldAfterNewBuild": "新构建后首次编译", "invalidatedFixed": "失效，已修复",
                           "invalidatedNotFixed": "失效，没修复"][verdict.rawValue] ?? verdict.rawValue
        func probeText(_ p: TextRecognizer.ProbeRun, _ r: OCRCacheModel.ProbeResult) -> String {
            let name = ["warm": "热", "cold": "冷", "abnormal": "异常"][r.rawValue] ?? r.rawValue
            return "探测 \(name) \(p.recognizeMs)ms" + (p.waitMs > 50 ? "（排队 \(p.waitMs)ms）" : "")
                + (r == .abnormal ? "，认出「\(p.text)」\(p.error.map { "，报错 \($0)" } ?? "")" : "")
        }
        var line = "第 \(id) 轮（\(triggerName)）\(verdictName)：文件检查 \(Self.describe(before)) → \(probeText(p1, r1)) → 文件检查 \(Self.describe(after))"
        if let repair {
            line += " → 新进程修复 \(repair.durationMs)ms（退出码 \(repair.exitCode.map(String.init) ?? "无")\(repair.timedOut ? "，超时" : "")，它自己识别用了 \(repair.childRecognizeMs.map(String.init) ?? "?")ms）"
        }
        if let p2, let r2 { line += " → 再\(probeText(p2, r2))" }
        if accuracy == .missed { line += "；文件检查漏报" } else if accuracy == .falseAlarm { line += "；文件检查误报" }
        switch verdict {
        case .normal, .coldFirstEver, .coldAfterNewBuild, .coldAfterOSUpdate: Self.log.info(line)
        case .invalidatedFixed: Self.log.warn(line)
        case .invalidatedNotFixed: Self.log.error(line)
        }

        roundInProgress = nil
        summaryLock.lock()
        activeRound = nil
        lastRoundSummary = (id, Date(), verdict.rawValue)
        summaryLock.unlock()
    }

    // MARK: - User recognitions and stalls (called from the OCR queue)

    struct UserRecognition {
        let width: Int, height: Int, chars: Int
        let waitMs: Int, recognizeMs: Int
        let firstMs: Int, firstEmpty: Bool, firstError: String?
        let retryMs: Int?, retryEmpty: Bool?, retryError: String?
        /// The fresh-process repair run before the retry, if the first pass failed with an e5rt error.
        let repair: [String: Any]?
    }

    func recordUserRecognition(_ u: UserRecognition) {
        guard Self.isEnabled, sessionStarted else { return }
        summaryLock.lock()
        let last = lastRoundSummary
        let active = activeRound
        summaryLock.unlock()
        events.write("user_ocr", [
            "width": u.width, "height": u.height, "chars": u.chars, "waitMs": u.waitMs, "recognizeMs": u.recognizeMs,
            "firstMs": u.firstMs, "firstEmpty": u.firstEmpty, "firstError": u.firstError as Any? ?? NSNull(),
            "retryMs": u.retryMs as Any? ?? NSNull(), "retryEmpty": u.retryEmpty as Any? ?? NSNull(),
            "retryError": u.retryError as Any? ?? NSNull(), "repair": u.repair as Any? ?? NSNull(),
            "lastRound": last?.id as Any? ?? NSNull(), "lastRoundVerdict": last?.verdict as Any? ?? NSNull(),
            "sinceLastRoundMin": Self.minutes(last?.end), "roundRunningWhenQueued": active as Any? ?? NSNull(),
        ])
    }

    func recordStall(kind: String, watch: Int, elapsedSec: Int, ended: Bool) {
        guard Self.isEnabled, sessionStarted else { return }
        summaryLock.lock(); let active = activeRound; summaryLock.unlock()
        events.write(ended ? "stall_end" : "stall", ["kind": kind, "watch": watch, "elapsedSec": elapsedSec,
                                                     "round": active as Any? ?? NSNull()])
        if ended {
            Self.log.warn("识别（\(kind)）卡了之后终于返回了，一共 \(elapsedSec) 秒")
        } else {
            Self.log.warn("识别（\(kind)）已经 \(elapsedSec) 秒没有返回")
        }
    }
}

/// Notices a recognition that does not return. Started on the OCR queue right before
/// Vision is called; checks from the main thread at 10 s, 30 s, 60 s, 2 min and 5 min.
/// A recognition cannot be cancelled once it hangs, so this only records it.
final class OCRStallWatch {
    private static let counterLock = NSLock()
    private static var counter = 0

    private let lock = NSLock()
    private var done = false
    private var reportedStall = false
    private let id: Int
    private let kind: String
    private let started = Date()

    private init(kind: String, id: Int) { self.kind = kind; self.id = id }

    static func start(kind: String) -> OCRStallWatch {
        counterLock.lock(); counter += 1; let id = counter; counterLock.unlock()
        let watch = OCRStallWatch(kind: kind, id: id)
        guard OCRCacheMonitor.isEnabled else { return watch }
        for seconds in [10, 30, 60, 120, 300] {
            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(seconds)) { [weak watch] in
                guard let watch else { return }
                watch.lock.lock()
                let stillRunning = !watch.done
                if stillRunning { watch.reportedStall = true }
                watch.lock.unlock()
                if stillRunning {
                    OCRCacheMonitor.shared.recordStall(kind: watch.kind, watch: watch.id, elapsedSec: seconds, ended: false)
                }
            }
        }
        return watch
    }

    func finish() {
        lock.lock()
        done = true
        let stalled = reportedStall
        lock.unlock()
        if stalled {
            OCRCacheMonitor.shared.recordStall(kind: kind, watch: id,
                                               elapsedSec: Int(Date().timeIntervalSince(started)), ended: true)
        }
    }
}
#endif
