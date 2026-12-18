import Compression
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
    public init(data: Data, limits: Limits = Limits()) throws {
        let bytes = ByteReader(data)
        guard let end = ZipArchive.findEndRecord(bytes) else { throw ZipProblem.notAZip }
        if bytes.u16(end + 4) != 0 || bytes.u16(end + 6) != 0 { throw ZipProblem.multiDisk }
        let count = Int(bytes.u16(end + 10))
        let directorySize = UInt64(bytes.u32(end + 12))
        let directoryOffset = UInt64(bytes.u32(end + 16))
        // A zip64 archive marks these fields as "see the zip64 record", or has a
        // zip64 locator right before the end record.
        if count == 0xFFFF || directorySize == 0xFFFF_FFFF || directoryOffset == 0xFFFF_FFFF
            || (end >= 20 && bytes.u32(end - 20) == 0x0706_4b50) {
            throw ZipProblem.zip64
        }
        guard directoryOffset + directorySize <= UInt64(end) else { throw ZipProblem.truncated }

        var entries: [Entry] = []
        var seen = PathTable()
        var total: UInt64 = 0
        var at = Int(directoryOffset)
        for _ in 0..<count {
            guard at + 46 <= end, bytes.u32(at) == 0x0201_4b50 else { throw ZipProblem.truncated }
            let versionMadeBy = bytes.u16(at + 4)
            let flags = bytes.u16(at + 8)
            let method = bytes.u16(at + 10)
            let crc = bytes.u32(at + 16)
            let compressed = bytes.u32(at + 20)
            let uncompressed = bytes.u32(at + 24)
            let nameLength = Int(bytes.u16(at + 28))
            let skip = Int(bytes.u16(at + 30)) + Int(bytes.u16(at + 32))
            let external = bytes.u32(at + 38)
            let offset = bytes.u32(at + 42)
            guard at + 46 + nameLength + skip <= end else { throw ZipProblem.truncated }
            let name = String(decoding: bytes.slice(at + 46, nameLength), as: UTF8.self)
            at += 46 + nameLength + skip

            if ZipArchive.isMacNoise(name) { continue }
            if flags & 0x0041 != 0 { throw ZipProblem.encrypted(path: name) }
            if method != 0 && method != 8 { throw ZipProblem.unsupportedMethod(path: name, method: method) }
            if compressed == 0xFFFF_FFFF || uncompressed == 0xFFFF_FFFF || offset == 0xFFFF_FFFF { throw ZipProblem.zip64 }
            guard ZipArchive.isSafe(name) else { throw ZipProblem.unsafePath(path: name) }
            // Unix permission bits live in the high half of the external
            // attributes when the archive was made on Unix (macOS included).
            let unixMode: UInt16? = versionMadeBy >> 8 == 3 && external >> 16 != 0 ? UInt16(external >> 16) : nil
            let type = (unixMode ?? 0) & 0o170000
            if type == 0o120000 { throw ZipProblem.symlink(path: name) }
            let isDirectory = name.hasSuffix("/") || type == 0o040000
            try seen.add(name, isDirectory: isDirectory)

            if !isDirectory {
                total += UInt64(uncompressed)
                if total > limits.maxTotalBytes { throw ZipProblem.tooLarge(limit: limits.maxTotalBytes) }
            }
            entries.append(Entry(path: name, isDirectory: isDirectory, uncompressedSize: UInt64(uncompressed),
                                 compressedSize: UInt64(compressed), method: method, crc32: crc, unixMode: unixMode,
                                 localHeaderOffset: UInt64(offset)))
            if entries.count > limits.maxFiles { throw ZipProblem.tooManyFiles(limit: limits.maxFiles) }
        }
        self.entries = entries
    }

    /// The end-of-central-directory record: searched backwards, because a
    /// comment of up to 64 KB may follow it.
    private static func findEndRecord(_ bytes: ByteReader) -> Int? {
        guard bytes.count >= 22 else { return nil }
        let lowest = max(0, bytes.count - 22 - 0xFFFF)
        var i = bytes.count - 22
        while i >= lowest {
            if bytes.u32(i) == 0x0605_4b50 { return i }
            i -= 1
        }
        return nil
    }

    /// `__MACOSX/` (AppleDouble files) and `.DS_Store` are skipped, never extracted.
    static func isMacNoise(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        return parts.first == "__MACOSX" || parts.contains(".DS_Store")
    }

    /// Relative, `/`-separated, no `..`, no backslash, no NUL.
    static func isSafe(_ name: String) -> Bool {
        guard !name.isEmpty, !name.hasPrefix("/"), !name.contains("\\"), !name.contains("\0") else { return false }
        return !name.split(separator: "/").contains("..")
    }

    /// The entry's bytes, CRC-checked. `budget` is how many bytes may still be
    /// produced in total; extraction stops when it is exceeded.
    public func extract(_ entry: Entry, from data: Data, budget: inout UInt64) throws -> Data {
        if entry.uncompressedSize > budget { throw ZipProblem.tooLarge(limit: budget) }
        let bytes = ByteReader(data)
        let header = Int(entry.localHeaderOffset)
        guard header + 30 <= bytes.count else { throw ZipProblem.truncated }
        guard bytes.u32(header) == 0x0403_4b50 else { throw ZipProblem.corruptData(path: entry.path) }
        let nameLength = Int(bytes.u16(header + 26))
        let start = header + 30 + nameLength + Int(bytes.u16(header + 28))
        guard start + Int(entry.compressedSize) <= bytes.count else { throw ZipProblem.truncated }
        guard bytes.slice(header + 30, nameLength).elementsEqual(entry.path.utf8) else {
            throw ZipProblem.corruptData(path: entry.path)
        }
        let stored = bytes.slice(start, Int(entry.compressedSize))
        let output: Data
        if entry.method == 0 {
            output = Data(stored)
        } else {
            // Inflate at most one byte past the declared size: enough to notice a
            // stream that produces more than it claims, without inflating a bomb.
            guard let inflated = Inflate.raw(Data(stored), limit: Int(entry.uncompressedSize) + 1) else {
                throw ZipProblem.corruptData(path: entry.path)
            }
            output = inflated
        }
        guard UInt64(output.count) == entry.uncompressedSize else { throw ZipProblem.sizeMismatch(path: entry.path) }
        guard CRC32.checksum(output) == entry.crc32 else { throw ZipProblem.crcMismatch(path: entry.path) }
        budget -= UInt64(output.count)
        return output
    }

    /// The permission bits to give the extracted file: the executable bits are
    /// kept, setuid / setgid / sticky never.
    public static func extractedMode(for entry: Entry) -> UInt16 {
        entry.unixMode.map { $0 & 0o777 } ?? 0o644
    }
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
    public var issue: ValidationIssue {
        let (code, arguments): (IssueCode, [String])
        switch self {
        case .unsafePath(let p): (code, arguments) = (.archiveUnsafePath, [p])
        case .symlink(let p): (code, arguments) = (.archiveSymlink, [p])
        case .encrypted: (code, arguments) = (.archiveUnsupported, ["encryption"])
        case .zip64: (code, arguments) = (.archiveUnsupported, ["zip64"])
        case .multiDisk: (code, arguments) = (.archiveUnsupported, ["multi-disk archives"])
        case .unsupportedMethod(_, let m): (code, arguments) = (.archiveUnsupported, ["compression method \(m)"])
        case .caseCollision(let p, let o): (code, arguments) = (.archiveCaseCollision, [p, o])
        case .tooLarge(let limit): (code, arguments) = (.archiveTooLarge, [String(limit)])
        case .tooManyFiles(let limit): (code, arguments) = (.archiveTooManyFiles, [String(limit)])
        case .notAZip: (code, arguments) = (.archiveInvalid, ["not a zip file"])
        case .truncated: (code, arguments) = (.archiveInvalid, ["the file is cut short"])
        case .crcMismatch(let p): (code, arguments) = (.archiveInvalid, ["checksum mismatch in \(p)"])
        case .sizeMismatch(let p): (code, arguments) = (.archiveInvalid, ["size mismatch in \(p)"])
        case .corruptData(let p): (code, arguments) = (.archiveInvalid, ["damaged data in \(p)"])
        }
        return ValidationIssue(.error, "", code, arguments)
    }
}

/// CRC-32 (IEEE), as zip uses it.
public enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { n in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    public static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data { crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        return ~crc
    }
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
    public static func archive(_ files: [File]) -> Data {
        var out = Data()
        var central = Data()
        let dosDate: UInt16 = (0 << 9) | (1 << 5) | 1      // 1980-01-01
        for file in files.sorted(by: { $0.path < $1.path }) {
            let name = Data(file.path.utf8)
            let crc = CRC32.checksum(file.data)
            var stored = file.data
            var method: UInt16 = 0
            if let deflated = try? (file.data as NSData).compressed(using: .zlib) as Data, deflated.count < file.data.count {
                stored = deflated
                method = 8
            }
            let offset = UInt32(out.count)
            let flags: UInt16 = 0x0800                       // names are UTF-8
            out += le32(0x0403_4b50) + le16(20) + le16(flags) + le16(method) + le16(0) + le16(dosDate)
            out += le32(crc) + le32(UInt32(stored.count)) + le32(UInt32(file.data.count))
            out += le16(UInt16(name.count)) + le16(0) + name + stored
            let external = UInt32(0o100000 | (file.mode & 0o777)) << 16
            central += le32(0x0201_4b50) + le16(0x031E) + le16(20) + le16(flags) + le16(method) + le16(0) + le16(dosDate)
            central += le32(crc) + le32(UInt32(stored.count)) + le32(UInt32(file.data.count))
            central += le16(UInt16(name.count)) + le16(0) + le16(0) + le16(0) + le16(0) + le32(external) + le32(offset) + name
        }
        let directoryOffset = UInt32(out.count)
        let count = UInt16(files.count)
        out += central
        out += le32(0x0605_4b50) + le16(0) + le16(0) + le16(count) + le16(count)
        out += le32(UInt32(central.count)) + le32(directoryOffset) + le16(0)
        return out
    }

    private static func le16(_ v: UInt16) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
    private static func le32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
}

/// Little-endian reads at offsets from the start of the data, whatever its
/// `startIndex`. Callers check bounds first.
struct ByteReader {
    let data: Data
    init(_ data: Data) { self.data = data }
    var count: Int { data.count }
    func u8(_ i: Int) -> UInt8 { data[data.startIndex + i] }
    func u16(_ i: Int) -> UInt16 { UInt16(u8(i)) | UInt16(u8(i + 1)) << 8 }
    func u32(_ i: Int) -> UInt32 { UInt32(u16(i)) | UInt32(u16(i + 2)) << 16 }
    func slice(_ i: Int, _ length: Int) -> Data { data[(data.startIndex + i) ..< (data.startIndex + i + length)] }
}

/// Every path seen so far, compared without regard to case (APFS would merge
/// them), plus the folders the paths imply, so a file and a folder of the same
/// name are caught too.
struct PathTable {
    private var exact: [String: String] = [:]          // lowercased → as written (files and folders)
    private var files: [String: String] = [:]          // lowercased → as written (files only)
    private var impliedFolders: [String: String] = [:] // lowercased folder → a path inside it

    mutating func add(_ name: String, isDirectory: Bool) throws {
        let path = name.hasSuffix("/") ? String(name.dropLast()) : name
        let lower = path.lowercased()
        if let other = exact[lower] { throw ZipProblem.caseCollision(path: path, other: other) }
        if !isDirectory, let inside = impliedFolders[lower] { throw ZipProblem.caseCollision(path: path, other: inside) }
        let parts = lower.split(separator: "/")
        for depth in 1..<max(parts.count, 1) {
            let folder = parts[0..<depth].joined(separator: "/")
            if let file = files[folder] { throw ZipProblem.caseCollision(path: path, other: file) }
            if impliedFolders[folder] == nil { impliedFolders[folder] = path }
        }
        exact[lower] = path
        if !isDirectory { files[lower] = path }
    }
}

/// Raw DEFLATE (what zip stores) with a cap on the output.
enum Inflate {
    /// Nil when the stream is damaged. Stops once `limit` bytes are produced
    /// (the caller compares the length with what was declared).
    static func raw(_ input: Data, limit: Int) -> Data? {
        // Even an empty file deflates to two bytes; no bytes at all is damage.
        guard !input.isEmpty else { return nil }
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { return nil }
        defer { compression_stream_destroy(stream) }
        let chunk = 64 * 1024
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        defer { buffer.deallocate() }
        var output = Data()
        return input.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Data? in
            stream.pointee.src_ptr = raw.baseAddress!.assumingMemoryBound(to: UInt8.self)
            stream.pointee.src_size = input.count
            var status: compression_status
            // OK with a full buffer or unread input means "call again"; OK
            // otherwise means the stream ended early.
            repeat {
                stream.pointee.dst_ptr = buffer
                stream.pointee.dst_size = chunk
                status = compression_stream_process(stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                output.append(buffer, count: chunk - stream.pointee.dst_size)
                if output.count >= limit { return output }
            } while status == COMPRESSION_STATUS_OK && (stream.pointee.dst_size == 0 || stream.pointee.src_size > 0)
            return status == COMPRESSION_STATUS_END ? output : nil
        }
    }
}
