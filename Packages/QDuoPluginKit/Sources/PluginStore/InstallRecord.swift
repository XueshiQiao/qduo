import CryptoKit
import Foundation
import PluginModel

/// What QDuo remembers about each installed plugin (docs/plugin-system.html,
/// section 12, "防止跳过安装确认").
public struct InstalledPlugin: Equatable, Sendable {
    public enum Mode: String, Equatable, Sendable { case installed, development }
    public enum Source: Equatable, Sendable {
        case folder(path: String)
        case archive(fileName: String)
        case development(path: String)
    }

    public var id: PluginID
    public var version: SemanticVersion
    /// `.installed` / `.development`; a mode written by a newer build is kept as
    /// `rawMode` and such a plugin is not loaded by this build.
    public var mode: Mode?
    public var rawMode: String
    /// The folder QDuo loads it from: inside the plugins directory, or the
    /// development folder.
    public var location: String
    public var source: Source
    /// The runtime the user approved (a change of runtime or command needs new
    /// consent, docs section 13).
    public var runtime: PluginManifest.Runtime
    public var isProcessPlugin: Bool { runtime.isProcess }
    /// What the user agreed to. Every run-time check uses this, never the manifest.
    public var granted: Permissions
    /// Relative path → SHA-256 (lowercase hex). JS plugins: EVERY file in the
    /// package (the folder must stay exactly what the user approved); process
    /// plugins: the manifest and conditions.js only (they may rewrite their own
    /// files, e.g. __pycache__). Empty in development mode.
    public var pinnedFiles: [String: String]
    /// Seconds since 1970.
    public var installedAt: Double
    /// Keys a newer build wrote on this entry, kept and written back unchanged.
    public var unknownFields: [String: JSONValue] = [:]

    public init(id: PluginID, version: SemanticVersion, mode: Mode, location: String, source: Source,
                runtime: PluginManifest.Runtime, granted: Permissions, pinnedFiles: [String: String], installedAt: Double) {
        self.id = id; self.version = version; self.mode = mode; self.rawMode = mode.rawValue
        self.location = location; self.source = source
        self.runtime = runtime; self.granted = granted; self.pinnedFiles = pinnedFiles
        self.installedAt = installedAt
    }
}

extension InstalledPlugin {
    static let knownKeys: Set<String> = ["version", "mode", "location", "source", "runtime", "granted",
                                         "pinnedFiles", "installedAt"]

    var json: JSONValue {
        var o = unknownFields
        o["version"] = .string(version.description)
        o["mode"] = .string(rawMode)
        o["location"] = .string(location)
        switch source {
        case .folder(let path): o["source"] = ["kind": "folder", "path": .string(path)]
        case .archive(let name): o["source"] = ["kind": "archive", "fileName": .string(name)]
        case .development(let path): o["source"] = ["kind": "development", "path": .string(path)]
        }
        switch runtime {
        case .js(let main): o["runtime"] = ["kind": "js", "main": .string(main)]
        case .process(let command, let requires):
            o["runtime"] = ["kind": "process", "command": .array(command.map(JSONValue.string)),
                            "requires": .array(requires.map(JSONValue.string))]
        }
        o["granted"] = granted.json
        o["pinnedFiles"] = .object(pinnedFiles.mapValues(JSONValue.string))
        o["installedAt"] = .number(installedAt)
        return .object(o)
    }

    /// Nil when any field this build needs is missing or malformed.
    static func parse(_ value: JSONValue, id: PluginID) -> InstalledPlugin? {
        guard case .object(let o) = value,
              let version = o["version"]?.stringValue.flatMap(SemanticVersion.init),
              let rawMode = o["mode"]?.stringValue,
              let location = o["location"]?.stringValue,
              let source = parseSource(o["source"]),
              let runtime = parseRuntime(o["runtime"]),
              case .object(let pinned)? = o["pinnedFiles"],
              let installedAt = o["installedAt"]?.numberValue else { return nil }
        let (granted, issues) = Permissions.read(o["granted"], path: "granted", ownURLSchemes: [])
        var hashes: [String: String] = [:]
        for (path, hash) in pinned {
            guard case .string(let h) = hash else { return nil }
            hashes[path] = h
        }
        guard !issues.hasErrors else { return nil }
        var entry = InstalledPlugin(id: id, version: version, mode: .installed, location: location, source: source,
                                    runtime: runtime, granted: granted, pinnedFiles: hashes, installedAt: installedAt)
        entry.mode = Mode(rawValue: rawMode)
        entry.rawMode = rawMode
        entry.unknownFields = o.filter { !knownKeys.contains($0.key) }
        return entry
    }

    private static func parseSource(_ value: JSONValue?) -> Source? {
        guard case .object(let o)? = value else { return nil }
        switch (o["kind"], o["path"]?.stringValue, o["fileName"]?.stringValue) {
        case ("folder"?, let path?, _): return .folder(path: path)
        case ("archive"?, _, let name?): return .archive(fileName: name)
        case ("development"?, let path?, _): return .development(path: path)
        default: return nil
        }
    }

    private static func parseRuntime(_ value: JSONValue?) -> PluginManifest.Runtime? {
        guard case .object(let o)? = value else { return nil }
        switch o["kind"] {
        case "js"?:
            return o["main"]?.stringValue.map { .js(main: $0) }
        case "process"?:
            guard let command = strings(o["command"]), !command.isEmpty else { return nil }
            return strings(o["requires"] ?? []).map { .process(command: command, requires: $0) }
        default:
            return nil
        }
    }

    private static func strings(_ value: JSONValue?) -> [String]? {
        guard case .array(let items)? = value else { return nil }
        let out = items.compactMap(\.stringValue)
        return out.count == items.count ? out : nil
    }
}

public struct InstallRecord: Equatable, Sendable {
    /// Incremented on every save; the keychain holds the latest value, so an old
    /// (once valid) record put back on disk is detected.
    public var sequence: UInt64
    public var plugins: [PluginID: InstalledPlugin]
    /// Top-level keys a newer build wrote, kept and written back unchanged.
    public var unknownFields: [String: JSONValue] = [:]
    /// Entries this build cannot read at all (a newer format), kept as they were.
    public var unreadableEntries: [String: JSONValue] = [:]

    public init(sequence: UInt64 = 0, plugins: [PluginID: InstalledPlugin] = [:]) {
        self.sequence = sequence; self.plugins = plugins
    }

    /// The document written to disk, without the HMAC, including everything
    /// unknown that was read.
    public var json: JSONValue {
        var plugins = unreadableEntries
        for (id, entry) in self.plugins { plugins[id.rawValue] = entry.json }
        var o = unknownFields
        o["sequence"] = .number(Double(sequence))
        o["plugins"] = .object(plugins)
        return .object(o)
    }

    /// Nil only when the document is not a record at all: not an object, no
    /// whole non-negative `sequence`, no `plugins` object, or a key in `plugins`
    /// that is not a plugin id. An entry this build cannot read is kept aside.
    public static func parse(_ json: JSONValue) -> InstallRecord? {
        guard case .object(var o) = json, let n = o.removeValue(forKey: "sequence")?.intValue, n >= 0,
              case .object(let entries)? = o.removeValue(forKey: "plugins") else { return nil }
        var record = InstallRecord(sequence: UInt64(n))
        record.unknownFields = o
        for (key, value) in entries {
            guard case .success(let id) = PluginID.parse(key) else { return nil }
            if let entry = InstalledPlugin.parse(value, id: id) {
                record.plugins[id] = entry
            } else {
                record.unreadableEntries[key] = value
            }
        }
        return record
    }
}

/// HMAC-SHA256 over the canonical serialization (`JSONValue.serialized()`) of the
/// record JSON EXACTLY AS STORED in the file — not over this build's re-encoding,
/// which could drop or reorder what a newer build wrote. The sequence number is
/// part of it.
public struct RecordSigner: Sendable {
    private let key: SymmetricKey

    public init(key: Data) { self.key = SymmetricKey(data: key) }

    public func signature(of recordJSON: JSONValue) -> String {
        HMAC<SHA256>.authenticationCode(for: recordJSON.serialized(), using: key).map { String(format: "%02x", $0) }.joined()
    }

    /// Constant-time comparison.
    public func verify(_ recordJSON: JSONValue, signature: String) -> Bool {
        guard let mac = RecordSigner.bytes(hex: signature) else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: recordJSON.serialized(), using: key)
    }

    /// 32 bytes from `SystemRandomNumberGenerator` (it cannot fail, so there is no
    /// error branch to leave uncovered).
    public static func newKey() -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    /// Lowercase or uppercase hex, an even number of digits; nil otherwise.
    static func bytes(hex: String) -> Data? {
        let digits = Array(hex.utf8)
        guard digits.count % 2 == 0 else { return nil }
        var out = Data(capacity: digits.count / 2)
        var i = 0
        while i < digits.count {
            guard let byte = UInt8(String(decoding: digits[i ..< i + 2], as: UTF8.self), radix: 16) else { return nil }
            out.append(byte)
            i += 2
        }
        return out
    }
}

/// Loads and saves `installed.json` (docs section 12). The file is
/// `{"record": <InstallRecord.json>, "hmac": "<lowercase hex>"}`; in the record,
/// each plugin is keyed by its id and its permissions are under `"granted"` in
/// the manifest's form.
public final class InstallRecordStore {
    /// `installed.json`, or `installed-legacy.json` for builds without the shared
    /// keychain access group.
    public static func fileName(sharedAccessGroup: Bool) -> String {
        sharedAccessGroup ? "installed.json" : "installed-legacy.json"
    }

    private let fs: FileSystem
    private let keys: RecordKeyStore
    private let now: () -> Date
    /// The record file's absolute path.
    public let path: String

    public init(fileSystem: FileSystem, keys: RecordKeyStore, directory: String, now: @escaping () -> Date) {
        self.fs = fileSystem
        self.keys = keys
        self.now = now
        self.path = (directory as NSString).appendingPathComponent(
            InstallRecordStore.fileName(sharedAccessGroup: keys.hasSharedAccessGroup))
    }

    /// What `load` found, with the keychain's sequence, for `save` and the repair.
    private enum Read {
        case result(LoadResult)
        case verified(InstallRecord, keychainSequence: UInt64)
    }

    private func read() -> Read {
        guard fs.itemType(at: path) != nil else { return .result(.empty) }
        let key: Data
        let keychainSequence: UInt64
        do {
            guard let k = try keys.loadKey() else {
                return .result(.keyUnavailable("the record exists but its key is not in the keychain"))
            }
            key = k
            keychainSequence = try keys.loadSequence() ?? 0
        } catch {
            return .result(.keyUnavailable("\(error)"))
        }
        guard let data = try? fs.contents(of: path), case .object(let file)? = try? JSONValue.parse(data),
              let recordJSON = file["record"], case .string(let mac)? = file["hmac"],
              let record = InstallRecord.parse(recordJSON) else { return .result(.tampered(.notARecord)) }
        guard RecordSigner(key: key).verify(recordJSON, signature: mac) else { return .result(.tampered(.signatureMismatch)) }
        // Equal, or the file exactly one ahead (a crash between the two writes).
        guard record.sequence == keychainSequence || record.sequence == keychainSequence + 1 else {
            return .result(.tampered(.sequenceMismatch(file: record.sequence, keychain: keychainSequence)))
        }
        return .verified(record, keychainSequence: keychainSequence)
    }

    public enum LoadResult: Equatable, Sendable {
        /// No record file: nothing installed. (A key is created on the first save.)
        case empty
        case loaded(InstallRecord)
        /// The signature or the sequence did not match, or the file is not a
        /// record. No plugin may load until the user re-confirms each one. Loading
        /// changes nothing on disk; the app calls `backUpTamperedRecord` when it
        /// shows the user what happened.
        case tampered(TamperReason)
        /// The keychain could not be read. Nothing loads; the settings page says
        /// why. No new key is generated (that would wipe the record).
        case keyUnavailable(String)
    }

    public enum TamperReason: Equatable, Sendable {
        case notARecord
        case signatureMismatch
        /// File and keychain disagree by more than the one save a crash can lose.
        case sequenceMismatch(file: UInt64, keychain: UInt64)
    }

    /// Reads and checks; never writes. One case is repaired in memory: the file's
    /// sequence is exactly one above the keychain's and the signature is good —
    /// QDuo crashed between writing the file and the keychain — which is accepted
    /// (`save` then brings the keychain up to date). An older file can never
    /// pass this way, so putting an old record back is still detected.
    public func load() -> LoadResult {
        switch read() {
        case .result(let r): return r
        case .verified(let record, _): return .loaded(record)
        }
    }

    /// Called by the APP at launch (never by the CLI): when `load` accepted the
    /// crash window (file one ahead of the keychain), writes the file's sequence
    /// to the keychain at once, closing the gap in which the pre-crash file could
    /// be put back and pass. True when something was repaired.
    @discardableResult
    public func repairSequenceIfNeeded() throws -> Bool {
        guard case .verified(let record, let keychainSequence) = read(), record.sequence != keychainSequence else { return false }
        try keys.storeSequence(record.sequence)
        return true
    }

    /// Copies the current file aside (`installed.json.<time>.bak`) and returns its
    /// path. Called by the app, never by `load`.
    public func backUpTamperedRecord() throws -> String {
        let data = try fs.contents(of: path)
        let stamp = Int(now().timeIntervalSince1970)
        var backup = "\(path).\(stamp).bak"
        var n = 1
        while fs.itemType(at: backup) != nil {
            n += 1
            backup = "\(path).\(stamp)-\(n).bak"
        }
        try fs.write(data, to: backup)
        return backup
    }

    /// Increments the sequence, signs, writes atomically, then stores the new
    /// sequence in the keychain. Creates the key only when no record file exists.
    /// Throws `.staleRecord` when `record.sequence` is not the sequence on disk
    /// (someone saved in between).
    public func save(_ record: InstallRecord) throws -> InstallRecord {
        let key: Data
        let onDisk: UInt64
        switch read() {
        case .result(.empty):
            // No record file: the only time a new key may be made.
            if let existing = try keys.loadKey() {
                key = existing
            } else {
                key = RecordSigner.newKey()
                try keys.storeKey(key)
            }
            onDisk = 0
        case .verified(let current, _):
            key = try keys.loadKey()!
            onDisk = current.sequence
        case .result(.keyUnavailable(let why)):
            throw StoreError.keychain(why)
        case .result(.tampered), .result(.loaded):
            throw StoreError.io("the record on disk could not be verified; it must be started over")
        }
        guard record.sequence == onDisk else { throw StoreError.staleRecord }
        var next = record
        next.sequence = onDisk + 1
        try write(next, key: key)
        return next
    }

    /// The file first, then the keychain: a crash in between leaves the file one
    /// ahead, which `load` accepts.
    private func write(_ record: InstallRecord, key: Data) throws {
        let json = record.json
        let file: JSONValue = ["record": json, "hmac": .string(RecordSigner(key: key).signature(of: json))]
        try fs.write(file.serialized(), to: path)
        try keys.storeSequence(record.sequence)
    }

    /// After the user confirmed in the settings page that the record should be
    /// started over (the key was lost): backs up the old file, makes a new key,
    /// saves an empty record.
    public func startOver() throws -> InstallRecord {
        if fs.itemType(at: path) != nil { _ = try backUpTamperedRecord() }
        let key = RecordSigner.newKey()
        try keys.storeKey(key)
        let fresh = InstallRecord(sequence: 1)
        try write(fresh, key: key)
        return fresh
    }
}
