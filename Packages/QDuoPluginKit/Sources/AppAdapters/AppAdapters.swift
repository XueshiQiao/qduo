import Darwin
import Foundation
import Security
import PluginModel
import PluginProtocol
import PluginSupervisor
import PluginStore
import PluginJSRuntime
import PluginCLI
import Conditions
import HostAdapters

// Adapters the app and the command line need (docs/plugin-system.html, section
// 16): thin wrappers over system calls, no decisions. Excluded from the 100%
// line-coverage rule; covered by the integration tests.

/// posix_spawn with responsibility disclaimed, POSIX_SPAWN_CLOEXEC_DEFAULT (only
/// the three pipes are inherited), POSIX_SPAWN_SETPGROUP (own process group).
/// One reader thread per output pipe, one writer thread per input pipe; events are
/// delivered on `queue`; the process holds its `ProcessEvents` weakly. SIGPIPE is
/// ignored process-wide (set here as well, so the command line is covered too).
public final class PosixSpawnLauncher: ProcessLauncher {
    /// `int responsibility_spawnattrs_setdisclaim(posix_spawnattr_t *, int)`.
    private typealias Disclaim = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32
    private static let disclaim: Disclaim? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_spawnattrs_setdisclaim")
        .map { unsafeBitCast($0, to: Disclaim.self) }

    private let queue: DispatchQueue

    public init(queue: DispatchQueue) {
        self.queue = queue
        signal(SIGPIPE, SIG_IGN)
    }

    public func launch(_ spec: LaunchSpec, events: ProcessEvents) throws -> RunningProcess {
        if spec.disclaimResponsibility && PosixSpawnLauncher.disclaim == nil { throw LaunchError.disclaimUnavailable }
        var input: [Int32] = [0, 0], output: [Int32] = [0, 0], errors: [Int32] = [0, 0]
        guard pipe(&input) == 0, pipe(&output) == 0, pipe(&errors) == 0 else {
            throw LaunchError.spawnFailed(code: errno, message: String(cString: strerror(errno)))
        }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, input[0], 0)
        posix_spawn_file_actions_adddup2(&actions, output[1], 1)
        posix_spawn_file_actions_adddup2(&actions, errors[1], 2)
        posix_spawn_file_actions_addchdir_np(&actions, spec.workingDirectory)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        posix_spawnattr_setpgroup(&attributes, 0)
        var all = sigset_t(), none = sigset_t()
        sigfillset(&all)
        sigemptyset(&none)
        posix_spawnattr_setsigdefault(&attributes, &all)
        posix_spawnattr_setsigmask(&attributes, &none)
        if spec.disclaimResponsibility, let disclaim = PosixSpawnLauncher.disclaim {
            _ = disclaim(&attributes, 1)
        }

        let argv = ([spec.executable] + spec.arguments).map { strdup($0) } + [nil]
        let envp = spec.environment.sorted { $0.key < $1.key }.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var pid: pid_t = 0
        let status = posix_spawn(&pid, spec.executable, &actions, &attributes, argv, envp)
        for fd in [input[0], output[1], errors[1]] { close(fd) }
        guard status == 0 else {
            for fd in [input[1], output[0], errors[0]] { close(fd) }
            throw LaunchError.spawnFailed(code: status, message: String(cString: strerror(status)))
        }
        return SpawnedProcess(pid: pid, stdin: input[1], stdout: output[0], stderr: errors[0], events: events, queue: queue)
    }

    /// The start time of a live process (for `OrphanSweep`), via proc_pidinfo.
    public static func startTime(of pid: Int32) -> Double? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000
    }
}

/// A running child: reader threads for its output, a writer queue for its input,
/// and a waiter that reports the exit after the output has been read (bounded).
final class SpawnedProcess: RunningProcess {
    let pid: Int32
    private let stdinFD: Int32
    private weak var events: ProcessEvents?
    private let queue: DispatchQueue
    private let writer: DispatchQueue
    private let lock = NSLock()
    private var queued = 0
    private var inputClosed = false
    private let readers = DispatchGroup()

    init(pid: Int32, stdin: Int32, stdout: Int32, stderr: Int32, events: ProcessEvents, queue: DispatchQueue) {
        self.pid = pid
        self.stdinFD = stdin
        self.events = events
        self.queue = queue
        self.writer = DispatchQueue(label: "qduo.plugin.stdin.\(pid)")
        // The threads hold the queue and the sink, not this object: the exit is
        // reported even if nobody keeps the RunningProcess.
        read(stdout) { [weak events] data in
            queue.async { events?.processWroteStdout(data) }
        } atEnd: { [weak events] in
            queue.async { events?.processClosedStdout() }
        }
        read(stderr) { [weak events] data in
            queue.async { events?.processWroteStderr(data) }
        } atEnd: {}
        let readers = self.readers
        Thread.detachNewThread { [weak events] in
            var status: Int32 = 0
            while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
            // Let the last output arrive first; a grandchild holding the pipes
            // open must not hold the exit back for long.
            _ = readers.wait(timeout: .now() + 0.5)
            let exit: ExitStatus = (status & 0x7F) == 0 ? .exited(code: (status >> 8) & 0xFF) : .signaled(signal: status & 0x7F)
            queue.async { events?.processExited(exit) }
        }
    }

    private func read(_ fd: Int32, _ deliver: @escaping (Data) -> Void, atEnd: @escaping () -> Void) {
        readers.enter()
        let readers = self.readers
        Thread.detachNewThread {
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                let n = Darwin.read(fd, &buffer, buffer.count)
                if n > 0 { deliver(Data(buffer[0..<n])); continue }
                if n < 0 && errno == EINTR { continue }
                break
            }
            close(fd)
            atEnd()
            readers.leave()
        }
    }

    func enqueueWrite(_ data: Data) -> Bool {
        lock.lock()
        guard !inputClosed, queued + data.count <= PluginLimits.maxWriteQueueBytes else { lock.unlock(); return false }
        queued += data.count
        lock.unlock()
        writer.async { [self] in
            var offset = 0
            let ok = data.withUnsafeBytes { raw -> Bool in
                while offset < raw.count {
                    let n = write(stdinFD, raw.baseAddress! + offset, raw.count - offset)
                    if n > 0 { offset += n } else if n < 0 && errno == EINTR { continue } else { return false }
                }
                return true
            }
            lock.lock()
            queued -= data.count
            if !ok { inputClosed = true }
            lock.unlock()
        }
        return true
    }

    var queuedWriteBytes: Int {
        lock.lock(); defer { lock.unlock() }
        return queued
    }

    func closeStdin() {
        lock.lock()
        let already = inputClosed
        inputClosed = true
        lock.unlock()
        guard !already else { return }
        writer.async { [stdinFD] in close(stdinFD) }
    }

    func send(_ signal: ProcessSignal) {
        let number = signal == .terminate ? SIGTERM : SIGKILL
        if kill(-pid, number) != 0 { kill(pid, number) }
    }

    deinit {
        lock.lock(); let open = !inputClosed; lock.unlock()
        if open { writer.async { [stdinFD] in close(stdinFD) } }
    }
}

public final class RusageMemoryProbe: MemoryProbe {
    public init() {}
    public func footprint(of pid: Int32) -> UInt64? {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return status == 0 ? info.ri_phys_footprint : nil
    }
}

/// The supervisor's queue as its clock and scheduler.
public final class DispatchSupervisorClock: MonotonicClock, Scheduler {
    private let scheduler: DispatchQueueScheduler

    public init(queue: DispatchQueue) { scheduler = DispatchQueueScheduler(queue: queue) }

    public var now: TimeInterval { scheduler.now }

    @discardableResult
    public func schedule(after delay: TimeInterval, _ work: @escaping () -> Void) -> Cancellable {
        scheduler.async(after: delay, work)
    }
}

public final class LocalFileSystem: FileSystem {
    public init() {}

    private func fail(_ path: String, _ what: String = "") -> StoreError {
        StoreError.io("\(what.isEmpty ? "" : what + " ")\(path): \(String(cString: strerror(errno)))")
    }

    public func contents(of path: String) throws -> Data {
        do { return try Data(contentsOf: URL(fileURLWithPath: path)) } catch { throw StoreError.io("\(error)") }
    }

    public func size(of path: String) throws -> UInt64 {
        var info = stat()
        guard stat(path, &info) == 0 else { throw fail(path) }
        return UInt64(info.st_size)
    }

    public func write(_ data: Data, to path: String) throws {
        do { try data.write(to: URL(fileURLWithPath: path), options: .atomic) } catch { throw StoreError.io("\(error)") }
    }

    /// Every item under `directory`, recursively, without following symbolic
    /// links to folders (they are listed as links).
    public func entries(in directory: String) throws -> [FileEntry] {
        guard itemType(at: directory) == .directory else { throw StoreError.io("not a directory: \(directory)") }
        let root = URL(fileURLWithPath: directory)
        let keys: [URLResourceKey] = [.isSymbolicLinkKey, .isDirectoryKey, .fileSizeKey]
        var failure: Error?
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [],
                                                          errorHandler: { _, error in failure = error; return false }) else {
            throw StoreError.io("cannot list \(directory)")
        }
        var out: [FileEntry] = []
        let prefix = root.standardizedFileURL.path.count + 1
        for case let url as URL in walker {
            let values = try url.resourceValues(forKeys: Set(keys))
            let relative = String(url.standardizedFileURL.path.dropFirst(prefix))
            let type: ItemType = values.isSymbolicLink == true ? .symlink : values.isDirectory == true ? .directory : .file
            out.append(FileEntry(relativePath: relative, type: type, size: UInt64(values.fileSize ?? 0)))
        }
        if let failure { throw StoreError.io("\(failure)") }
        return out.sorted { $0.relativePath < $1.relativePath }
    }

    public func itemType(at path: String) -> ItemType? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        switch info.st_mode & S_IFMT {
        case S_IFLNK: return .symlink
        case S_IFDIR: return .directory
        default: return .file
        }
    }

    public func createDirectory(_ path: String) throws {
        do { try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true) } catch { throw StoreError.io("\(error)") }
    }

    public func removeItem(_ path: String) throws {
        do { try FileManager.default.removeItem(atPath: path) } catch { throw StoreError.io("\(error)") }
    }

    /// rename(2) that refuses to replace an existing item.
    public func moveItem(from: String, to: String) throws {
        guard renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 else { throw fail(to, "cannot move to") }
    }

    /// copyfile(3) through FileManager: permission bits and extended attributes
    /// (the quarantine) are kept; symbolic links are copied as links.
    public func copyItem(from: String, to: String) throws {
        do { try FileManager.default.copyItem(atPath: from, toPath: to) } catch { throw StoreError.io("\(error)") }
    }

    /// realpath(3) of the longest existing prefix, with the rest appended.
    public func resolvingSymlinks(_ path: String) -> String {
        if let resolved = realpath(path, nil) {
            defer { free(resolved) }
            return String(cString: resolved)
        }
        let parent = (path as NSString).deletingLastPathComponent
        guard parent != path, !parent.isEmpty else { return path }
        return (resolvingSymlinks(parent) as NSString).appendingPathComponent((path as NSString).lastPathComponent)
    }

    public func isExecutable(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG && access(path, X_OK) == 0
    }

    public func setPermissions(_ path: String, posix: UInt16) throws {
        guard chmod(path, mode_t(posix)) == 0 else { throw fail(path, "cannot chmod") }
    }

    public func quarantine(of path: String) -> Data? {
        let size = getxattr(path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW)
        guard size > 0 else { return nil }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { getxattr(path, "com.apple.quarantine", $0.baseAddress, size, 0, XATTR_NOFOLLOW) }
        return read == size ? data : nil
    }

    public func setQuarantine(_ value: Data, on path: String) throws {
        let status = value.withUnsafeBytes { setxattr(path, "com.apple.quarantine", $0.baseAddress, value.count, 0, XATTR_NOFOLLOW) }
        guard status == 0 else { throw fail(path, "cannot set the quarantine on") }
    }
}

/// The install record's key and sequence in the data-protection keychain, in
/// QDuo's access group (service `<baseID>.plugins`).
public final class KeychainRecordKeyStore: RecordKeyStore {
    private let service: String
    private let accessGroup: String?

    public init(service: String, accessGroup: String?) {
        self.service = service
        self.accessGroup = accessGroup
    }

    public var hasSharedAccessGroup: Bool { accessGroup != nil }

    private func query(_ account: String) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecUseDataProtectionKeychain as String: true]
        if let accessGroup { q[kSecAttrAccessGroup as String] = accessGroup }
        return q
    }

    private func load(_ account: String) throws -> Data? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw StoreError.keychain(KeychainRecordKeyStore.text(status)) }
        return result as? Data
    }

    private func store(_ account: String, _ data: Data) throws {
        let q = query(account)
        var status = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = q
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw StoreError.keychain(KeychainRecordKeyStore.text(status)) }
    }

    private static func text(_ status: OSStatus) -> String {
        (SecCopyErrorMessageString(status, nil) as String?) ?? "keychain error \(status)"
    }

    public func loadKey() throws -> Data? { try load("install-record-key") }
    public func storeKey(_ key: Data) throws { try store("install-record-key", key) }

    public func loadSequence() throws -> UInt64? {
        try load("install-record-sequence").flatMap { UInt64(String(decoding: $0, as: UTF8.self)) }
    }

    public func storeSequence(_ value: UInt64) throws { try store("install-record-sequence", Data(String(value).utf8)) }
}

/// Runs `$SHELL -ilc …` once with stdin on /dev/null and a timeout (section 7);
/// the parsing is `LoginShellPath.parse`. `completion` runs on a background queue.
public enum LoginShellRunner {
    public static func path(shell: String, completion: @escaping (String?) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: shell)
            process.arguments = LoginShellPath.arguments
            process.standardInput = FileHandle.nullDevice
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return completion(nil) }
            let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + LoginShellPath.timeout, execute: timer)
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            timer.cancel()
            completion(LoginShellPath.parse(String(decoding: data, as: UTF8.self)))
        }
    }
}

/// The CLI's run loop on the calling thread, with real time.
public final class ThreadRunLoop: RunLoopDriver {
    private final class Job: Cancellable {
        let at: TimeInterval
        let order: Int
        let work: () -> Void
        var cancelled = false
        init(at: TimeInterval, order: Int, work: @escaping () -> Void) { self.at = at; self.order = order; self.work = work }
        func cancel() { cancelled = true }
    }

    private let condition = NSCondition()
    private var jobs: [Job] = []
    private var counter = 0

    public init() {}

    public var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    @discardableResult
    public func schedule(after delay: TimeInterval, _ work: @escaping () -> Void) -> Cancellable {
        condition.lock()
        counter += 1
        let job = Job(at: now + max(0, delay), order: counter, work: work)
        jobs.append(job)
        condition.signal()
        condition.unlock()
        return job
    }

    public func async(_ work: @escaping () -> Void) { schedule(after: 0, work) }

    @discardableResult
    public func async(after seconds: TimeInterval, _ work: @escaping () -> Void) -> Cancellable { schedule(after: seconds, work) }

    public func run(until done: () -> Bool, timeout: TimeInterval) -> Bool {
        let end = now + timeout
        while !done() {
            condition.lock()
            jobs.removeAll { $0.cancelled }
            let next = jobs.min { ($0.at, $0.order) < ($1.at, $1.order) }
            if let next, next.at <= now {
                jobs.removeAll { $0 === next }
                condition.unlock()
                next.work()
                continue
            }
            if now >= end { condition.unlock(); return false }
            let wake = min(next?.at ?? end, end)
            condition.wait(until: Date(timeIntervalSinceNow: max(0, wake - now)))
            condition.unlock()
        }
        return true
    }
}

/// A thread that calls `exit` when not petted within the timeout.
public final class ProcessWatchdog: Watchdog {
    private let exitCode: Int32
    private let queue = DispatchQueue(label: "qduo.watchdog")
    private var timer: DispatchSourceTimer?
    private var timeout: TimeInterval = 0

    public init(exitCode: Int32) { self.exitCode = exitCode }

    public func arm(timeout: TimeInterval) {
        queue.sync {
            self.timeout = timeout
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.setEventHandler { [exitCode] in
                FileHandle.standardError.write(Data("the plugin did not answer in time; stopping\n".utf8))
                exit(exitCode)
            }
            t.schedule(deadline: .now() + timeout)
            timer?.cancel()
            timer = t
            t.resume()
        }
    }

    public func pet() { queue.sync { timer?.schedule(deadline: .now() + timeout) } }

    public func disarm() {
        queue.sync {
            timer?.cancel()
            timer = nil
        }
    }
}

/// The popup's condition evaluation (a background thread, never the main one)
/// waiting for `ConditionHostClient` with a semaphore until the deadline.
public final class BlockingConditionRunner: JSConditionRunner {
    private let client: ConditionHostClient
    private let plugin: PluginID
    private let clientQueue: DispatchQueue
    private let timeLimit: TimeInterval

    public init(client: ConditionHostClient, plugin: PluginID, clientQueue: DispatchQueue, timeLimit: TimeInterval) {
        self.client = client
        self.plugin = plugin
        self.clientQueue = clientQueue
        self.timeLimit = timeLimit
    }

    public func evaluate(functions: [String], selection: ConditionSelection, deadline: TimeInterval) -> [String: Tri] {
        let done = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var answer: [String: Tri]?
        clientQueue.async { [client, plugin, timeLimit] in
            client.evaluate(plugin, functions: functions, selection: selection, timeLimit: timeLimit, deadline: deadline) { result in
                lock.lock(); answer = result; lock.unlock()
                done.signal()
            }
        }
        let remaining = max(0, deadline - ProcessInfo.processInfo.systemUptime)
        if done.wait(timeout: .now() + remaining) == .timedOut {
            var out: [String: Tri] = [:]
            for name in functions { out[name] = .unknown(.timedOut) }
            return out
        }
        lock.lock(); defer { lock.unlock() }
        return answer!
    }
}

/// For the command line: starts processes with `PosixSpawnLauncher` and hands
/// their events to the CLI's run loop, the one thread `plugin run` uses for
/// everything.
public final class RunLoopLauncher: ProcessLauncher {
    private let loop: RunLoopDriver
    private let inner = PosixSpawnLauncher(queue: DispatchQueue(label: "qduo.cli.process-events"))

    public init(loop: RunLoopDriver) { self.loop = loop }

    public func launch(_ spec: LaunchSpec, events: ProcessEvents) throws -> RunningProcess {
        let forwarder = Forwarder(target: events, loop: loop)
        return Handle(process: try inner.launch(spec, events: forwarder), forwarder: forwarder)
    }

    private final class Forwarder: ProcessEvents {
        weak var target: ProcessEvents?
        let loop: RunLoopDriver
        init(target: ProcessEvents, loop: RunLoopDriver) { self.target = target; self.loop = loop }
        func processWroteStdout(_ data: Data) { loop.async { [weak target] in target?.processWroteStdout(data) } }
        func processWroteStderr(_ data: Data) { loop.async { [weak target] in target?.processWroteStderr(data) } }
        func processClosedStdout() { loop.async { [weak target] in target?.processClosedStdout() } }
        func processExited(_ status: ExitStatus) { loop.async { [weak target] in target?.processExited(status) } }
    }

    /// Keeps the forwarder alive as long as the process is used.
    private final class Handle: RunningProcess {
        let process: RunningProcess
        let forwarder: Forwarder
        init(process: RunningProcess, forwarder: Forwarder) { self.process = process; self.forwarder = forwarder }
        var pid: Int32 { process.pid }
        func enqueueWrite(_ data: Data) -> Bool { process.enqueueWrite(data) }
        var queuedWriteBytes: Int { process.queuedWriteBytes }
        func closeStdin() { process.closeStdin() }
        func send(_ signal: ProcessSignal) { process.send(signal) }
    }
}
