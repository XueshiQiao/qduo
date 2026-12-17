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
    public var json: JSONValue { unimplemented() }
    /// Nil only when the document is not a record at all.
    public static func parse(_ json: JSONValue) -> InstallRecord? { unimplemented() }
}

/// HMAC-SHA256 over the canonical serialization (`JSONValue.serialized()`) of the
/// record JSON EXACTLY AS STORED in the file — not over this build's re-encoding,
/// which could drop or reorder what a newer build wrote. The sequence number is
/// part of it.
public struct RecordSigner: Sendable {
    public init(key: Data) { unimplemented() }
    public func signature(of recordJSON: JSONValue) -> String { unimplemented() }
    /// Constant-time comparison.
    public func verify(_ recordJSON: JSONValue, signature: String) -> Bool { unimplemented() }
    /// 32 bytes from `SystemRandomNumberGenerator` (it cannot fail, so there is no
    /// error branch to leave uncovered).
    public static func newKey() -> Data { unimplemented() }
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

    public init(fileSystem: FileSystem, keys: RecordKeyStore, directory: String, now: @escaping () -> Date) {
        unimplemented()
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
    public func load() -> LoadResult { unimplemented() }

    /// Called by the APP at launch (never by the CLI): when `load` accepted the
    /// crash window (file one ahead of the keychain), writes the file's sequence
    /// to the keychain at once, closing the gap in which the pre-crash file could
    /// be put back and pass. True when something was repaired.
    @discardableResult
    public func repairSequenceIfNeeded() throws -> Bool { unimplemented() }

    /// Copies the current file aside (`installed.json.<time>.bak`) and returns its
    /// path. Called by the app, never by `load`.
    public func backUpTamperedRecord() throws -> String { unimplemented() }

    /// Increments the sequence, signs, writes atomically, then stores the new
    /// sequence in the keychain. Creates the key only when no record file exists.
    /// Throws `.staleRecord` when `record.sequence` is not the sequence on disk
    /// (someone saved in between).
    public func save(_ record: InstallRecord) throws -> InstallRecord { unimplemented() }

    /// After the user confirmed in the settings page that the record should be
    /// started over (the key was lost): backs up the old file, makes a new key,
    /// saves an empty record.
    public func startOver() throws -> InstallRecord { unimplemented() }
}
