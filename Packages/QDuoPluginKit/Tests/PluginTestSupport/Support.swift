import Foundation
import PluginModel
import PluginStore
import PluginSupervisor
import PluginJSRuntime
import PluginCLI

/// A clock and scheduler the test moves by hand.
public final class ManualClock: MonotonicClock, Scheduler {
    public init() {}
    public var now: TimeInterval = 1_000

    public final class Job: Cancellable {
        public let at: TimeInterval
        public let order: Int
        public let work: () -> Void
        public var cancelled = false
        public init(at: TimeInterval, order: Int, work: @escaping () -> Void) { self.at = at; self.order = order; self.work = work }
        public func cancel() { cancelled = true }
    }
    private var jobs: [Job] = []
    private var counter = 0

    @discardableResult
    public func schedule(after delay: TimeInterval, _ work: @escaping () -> Void) -> Cancellable {
        counter += 1
        let job = Job(at: now + delay, order: counter, work: work)
        jobs.append(job)
        return job
    }

    /// Moves time forward, running every job that falls due, in time order.
    public func advance(by seconds: TimeInterval) {
        let target = now + seconds
        while let next = jobs.filter({ !$0.cancelled && $0.at <= target }).min(by: { ($0.at, $0.order) < ($1.at, $1.order) }) {
            jobs.removeAll { $0 === next }
            now = max(now, next.at)
            next.work()
        }
        now = target
    }

    public var pendingJobCount: Int { jobs.filter { !$0.cancelled }.count }
}


/// An in-memory file system with symlinks, permissions and quarantine attributes.
public final class MemoryFileSystem: FileSystem {
    public init() {}
    public enum Node {
        case file(Data, mode: UInt16)
        case directory
        case symlink(String)
    }
    public var nodes: [String: Node] = ["/": .directory]
    public var quarantines: [String: Data] = [:]
    /// Paths whose next write fails (disk full).
    public var failWrites: Set<String> = []
    public var failMovesInto: Set<String> = []

    // Building
    public func addFile(_ path: String, _ text: String, mode: UInt16 = 0o644) { addFile(path, Data(text.utf8), mode: mode) }
    public func addFile(_ path: String, _ data: Data, mode: UInt16 = 0o644) {
        ensureParents(path)
        nodes[path] = .file(data, mode: mode)
    }
    public func addSymlink(_ path: String, to target: String) { ensureParents(path); nodes[path] = .symlink(target) }
    public func addDirectory(_ path: String) { ensureParents(path); nodes[path] = .directory }
    private func ensureParents(_ path: String) {
        var parts = path.split(separator: "/").map(String.init)
        parts.removeLast()
        var current = ""
        for p in parts { current += "/" + p; if nodes[current] == nil { nodes[current] = .directory } }
    }
    public func text(_ path: String) -> String? {
        if case .file(let d, _) = nodes[path] { return String(decoding: d, as: UTF8.self) }
        return nil
    }

    // FileSystem
    public var sizeQueries: [String] = []
    public func size(of path: String) throws -> UInt64 {
        sizeQueries.append(path)
        if case .file(let d, _) = nodes[resolvingSymlinks(path)] { return UInt64(d.count) }
        throw StoreError.io("no file at \(path)")
    }
    public var readPaths: [String] = []
    public func contents(of path: String) throws -> Data {
        readPaths.append(path)
        switch nodes[resolvingSymlinks(path)] {
        case .file(let d, _): return d
        default: throw StoreError.io("no file at \(path)")
        }
    }
    public func write(_ data: Data, to path: String) throws {
        if failWrites.contains(path) { throw StoreError.io("disk full") }
        guard case .directory = nodes[(path as NSString).deletingLastPathComponent] else { throw StoreError.io("no parent for \(path)") }
        nodes[path] = .file(data, mode: 0o644)
    }
    public func entries(in directory: String) throws -> [FileEntry] {
        guard case .directory = nodes[directory] else { throw StoreError.io("not a directory: \(directory)") }
        let prefix = directory == "/" ? "/" : directory + "/"
        return nodes.keys.filter { $0.hasPrefix(prefix) && $0 != directory }.sorted().map { path in
            let rel = String(path.dropFirst(prefix.count))
            switch nodes[path]! {
            case .file(let d, _): return FileEntry(relativePath: rel, type: .file, size: UInt64(d.count))
            case .directory: return FileEntry(relativePath: rel, type: .directory, size: 0)
            case .symlink: return FileEntry(relativePath: rel, type: .symlink, size: 0)
            }
        }
    }
    public func itemType(at path: String) -> ItemType? {
        switch nodes[path] {
        case .file: return .file
        case .directory: return .directory
        case .symlink: return .symlink
        case nil: return nil
        }
    }
    public func createDirectory(_ path: String) throws { addDirectory(path) }
    public func removeItem(_ path: String) throws {
        guard nodes[path] != nil else { throw StoreError.io("nothing at \(path)") }
        for key in nodes.keys where key == path || key.hasPrefix(path + "/") { nodes[key] = nil; quarantines[key] = nil }
    }
    public func moveItem(from: String, to: String) throws {
        guard nodes[from] != nil else { throw StoreError.io("nothing at \(from)") }
        guard nodes[to] == nil else { throw StoreError.io("exists: \(to)") }
        if failMovesInto.remove(to) != nil { throw StoreError.io("rename failed") }   // fails once
        for key in nodes.keys where key == from || key.hasPrefix(from + "/") {
            let newKey = to + key.dropFirst(from.count)
            nodes[newKey] = nodes[key]; nodes[key] = nil
            if let q = quarantines[key] { quarantines[newKey] = q; quarantines[key] = nil }
        }
    }
    public func copyItem(from: String, to: String) throws {
        guard nodes[from] != nil else { throw StoreError.io("nothing at \(from)") }
        for key in nodes.keys where key == from || key.hasPrefix(from + "/") {
            let newKey = to + key.dropFirst(from.count)
            nodes[newKey] = nodes[key]
            if let q = quarantines[key] { quarantines[newKey] = q }   // as copyfile(3) does
        }
        ensureParents(to)
    }
    public func resolvingSymlinks(_ path: String) -> String {
        var parts: [String] = []
        for comp in path.split(separator: "/").map(String.init) {
            if comp == "." { continue }
            if comp == ".." { _ = parts.popLast(); continue }
            parts.append(comp)
            let current = "/" + parts.joined(separator: "/")
            if case .symlink(let target) = nodes[current] {
                let resolved = target.hasPrefix("/") ? target : (("/" + parts.dropLast().joined(separator: "/")) as NSString).appendingPathComponent(target)
                parts = resolvingSymlinks(resolved).split(separator: "/").map(String.init)
            }
        }
        return "/" + parts.joined(separator: "/")
    }
    public func isExecutable(_ path: String) -> Bool {
        if case .file(_, let mode) = nodes[resolvingSymlinks(path)] { return mode & 0o111 != 0 }
        return false
    }
    public func setPermissions(_ path: String, posix: UInt16) throws {
        guard case .file(let d, _) = nodes[path] else { throw StoreError.io("no file") }
        nodes[path] = .file(d, mode: posix)
    }
    public func mode(_ path: String) -> UInt16? { if case .file(_, let m) = nodes[path] { return m }; return nil }
    public func quarantine(of path: String) -> Data? { quarantines[path] }
    public func setQuarantine(_ value: Data, on path: String) throws { quarantines[path] = value }
}

public final class MemoryKeyStore: RecordKeyStore {
    public init() {}
    public var key: Data?
    public var sequence: UInt64?
    public var failReads = false
    public var hasSharedAccessGroup = true
    public func loadKey() throws -> Data? { if failReads { throw StoreError.keychain("errSecInteractionNotAllowed") }; return key }
    public func storeKey(_ key: Data) throws { self.key = key }
    public func loadSequence() throws -> UInt64? { if failReads { throw StoreError.keychain("read failed") }; return sequence }
    public func storeSequence(_ value: UInt64) throws { sequence = value }
}



/// A deterministic run loop for `plugin run` tests: queued work runs in order;
/// when nothing is due, virtual time jumps to the next job.
public final class ManualRunLoop: RunLoopDriver {
    public init() {}
    public private(set) var now: TimeInterval = 0
    final class Job: Cancellable {
        let at: TimeInterval; let order: Int; let work: () -> Void; var cancelled = false
        init(at: TimeInterval, order: Int, work: @escaping () -> Void) { self.at = at; self.order = order; self.work = work }
        func cancel() { cancelled = true }
    }
    private var jobs: [Job] = []
    private var counter = 0
    @discardableResult
    public func schedule(after delay: TimeInterval, _ work: @escaping () -> Void) -> Cancellable {
        counter += 1
        let j = Job(at: now + max(0, delay), order: counter, work: work)
        jobs.append(j)
        return j
    }
    public func async(_ work: @escaping () -> Void) { schedule(after: 0, work) }
    @discardableResult
    public func async(after seconds: TimeInterval, _ work: @escaping () -> Void) -> Cancellable { schedule(after: seconds, work) }
    public func run(until done: () -> Bool, timeout: TimeInterval) -> Bool {
        let end = now + timeout
        while !done() {
            guard let next = jobs.filter({ !$0.cancelled }).min(by: { ($0.at, $0.order) < ($1.at, $1.order) }),
                  next.at <= end else { now = end; return false }
            jobs.removeAll { $0 === next }
            now = max(now, next.at)
            next.work()
        }
        return true
    }
}

public final class FakeWatchdog: Watchdog {
    public init() {}
    public private(set) var armed: TimeInterval?
    public private(set) var pets = 0
    public private(set) var disarmed = false
    public func arm(timeout: TimeInterval) { armed = timeout }
    public func pet() { pets += 1 }
    public func disarm() { disarmed = true }
}
