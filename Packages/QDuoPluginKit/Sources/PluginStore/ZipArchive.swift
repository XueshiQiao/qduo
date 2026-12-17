import Foundation
import PluginModel

/// A minimal, defensive zip reader for `.qduoplugin` files (docs/plugin-system.html,
/// section 13). Foundation has no zip API, and an external tool would mean a
/// process to wait on and less control over what gets written.
///
/// Supported: stored and deflate entries, data descriptors (Finder's archives),
/// the `__MACOSX/` and `.DS_Store` noise (skipped). Refused: encryption, zip64,
/// multi-disk archives, symbolic links, unsafe paths, names that differ only by
/// case. Sizes come from the central directory; every entry's CRC-32 is checked
/// after extraction; the total is counted from the bytes actually produced.
public struct ZipArchive: Sendable {
    public struct Entry: Equatable, Sendable {
        /// `/`-separated, as stored (after the checks).
        public var path: String
        public var isDirectory: Bool
        public var uncompressedSize: UInt64
        public var compressedSize: UInt64
        /// 0 = stored, 8 = deflate.
        public var method: UInt16
        public var crc32: UInt32
        /// Unix permission bits from the external attributes, if recorded.
        public var unixMode: UInt16?
        public var localHeaderOffset: UInt64
    }

    public let entries: [Entry]

    public struct Limits: Sendable {
        public var maxTotalBytes: UInt64 = PluginLimits.maxPackageBytes
        public var maxFiles: Int = PluginLimits.maxPackageFiles
        public init() {}
    }

    /// Reads the central directory and checks every entry's name and kind.
    /// Throws the FIRST problem found (an archive is accepted or refused whole).
    public init(data: Data, limits: Limits = Limits()) throws { unimplemented() }

    /// The entry's bytes, CRC-checked. `budget` is how many bytes may still be
    /// produced in total; extraction stops when it is exceeded.
    public func extract(_ entry: Entry, from data: Data, budget: inout UInt64) throws -> Data { unimplemented() }

    /// The permission bits to give the extracted file: the executable bits are
    /// kept, setuid / setgid / sticky never.
    public static func extractedMode(for entry: Entry) -> UInt16 { unimplemented() }
}

public enum ZipProblem: Error, Equatable, Sendable {
    case notAZip
    case truncated
    case encrypted(path: String)
    case zip64
    case multiDisk
    case unsupportedMethod(path: String, method: UInt16)
    case unsafePath(path: String)
    case symlink(path: String)
    case caseCollision(path: String, other: String)
    case tooLarge(limit: UInt64)
    case tooManyFiles(limit: Int)
    case crcMismatch(path: String)
    case sizeMismatch(path: String)
    case corruptData(path: String)

    /// The manifest-style issue for `plugin validate` and the install dialog.
    public var issue: ValidationIssue { unimplemented() }
}

/// CRC-32 (IEEE), as zip uses it.
public enum CRC32 {
    public static func checksum(_ data: Data) -> UInt32 { unimplemented() }
}

/// Writes `.qduoplugin` files for `plugin pack`: deflate (stored when deflate does
/// not help), Unix permission bits recorded, entries sorted by path so the same
/// folder always packs to the same bytes (timestamps fixed at 1980-01-01).
public enum ZipWriter {
    public struct File: Equatable, Sendable {
        public var path: String
        public var data: Data
        public var mode: UInt16
        public init(path: String, data: Data, mode: UInt16) { self.path = path; self.data = data; self.mode = mode }
    }
    public static func archive(_ files: [File]) -> Data { unimplemented() }
}
