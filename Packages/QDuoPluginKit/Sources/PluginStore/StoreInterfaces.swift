import Foundation

/// The file-system operations the store needs. SystemAdapters implements it with
/// FileManager; tests use an in-memory fake. All paths are absolute.
public protocol FileSystem: AnyObject {
    func contents(of path: String) throws -> Data
    /// The size in bytes without reading the file (an archive is checked against
    /// the package limit before it is read into memory).
    func size(of path: String) throws -> UInt64
    /// Atomic write (temporary file + rename in the same directory).
    func write(_ data: Data, to path: String) throws
    func entries(in directory: String) throws -> [FileEntry]
    func itemType(at path: String) -> ItemType?
    func createDirectory(_ path: String) throws
    func removeItem(_ path: String) throws
    /// rename(2): atomic on the same volume; fails if `to` exists.
    func moveItem(from: String, to: String) throws
    /// Copies files with their permission bits and their quarantine attribute.
    func copyItem(from: String, to: String) throws
    /// The path with every symbolic link resolved.
    func resolvingSymlinks(_ path: String) -> String
    func isExecutable(_ path: String) -> Bool
    func setPermissions(_ path: String, posix: UInt16) throws
    /// The `com.apple.quarantine` extended attribute, if any.
    func quarantine(of path: String) -> Data?
    func setQuarantine(_ value: Data, on path: String) throws
}

public enum ItemType: Equatable, Sendable { case file, directory, symlink }

/// One item found while walking a folder.
public struct FileEntry: Equatable, Sendable {
    /// Relative to the folder walked, `/`-separated.
    public var relativePath: String
    public var type: ItemType
    public var size: UInt64
    public init(relativePath: String, type: ItemType, size: UInt64) {
        self.relativePath = relativePath; self.type = type; self.size = size
    }
}

/// Where the install record's HMAC key and sequence number live: QDuo's
/// data-protection keychain, readable only by QDuo-signed code (docs section 12).
public protocol RecordKeyStore: AnyObject {
    /// Nil when there is no key yet. Throws when the keychain cannot be read.
    func loadKey() throws -> Data?
    func storeKey(_ key: Data) throws
    func loadSequence() throws -> UInt64?
    func storeSequence(_ value: UInt64) throws
    /// Whether this build has the shared keychain access group. Builds without it
    /// use a separate record file (docs section 12).
    var hasSharedAccessGroup: Bool { get }
}

public enum StoreError: Error, Equatable, Sendable {
    case io(String)
    case keychain(String)
    /// `save` was given a record older than the one on disk (another QDuo or
    /// the CLI saved in between): read again and redo the change.
    case staleRecord
}
