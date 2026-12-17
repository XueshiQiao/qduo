import Foundation
import XCTest
import PluginModel
@testable import PluginStore
import PluginTestSupport

/// Writes zip files byte by byte, so tests can make the malicious ones real tools
/// refuse to produce. Stored (uncompressed) entries only.
struct TestZipBuilder {
    struct Item {
        var name: String
        var data: Data
        var unixMode: UInt16? = 0o100644
        var flags: UInt16 = 0
        var method: UInt16 = 0
        var crcOverride: UInt32?
        var versionMadeBy: UInt16 = 0x031E    // Unix, 3.0
        /// Deflate the data (method 8) with the system's raw deflate.
        var deflate = false
        /// Lie about the uncompressed size in the headers.
        var declaredSizeOverride: UInt32?
        /// A different name in the local header than in the central directory.
        var localNameOverride: String?
        /// Replace the stored bytes (to corrupt them).
        var storedBytesOverride: Data?
    }
    var items: [Item] = []
    var diskNumber: UInt16 = 0
    var zip64Marker = false

    mutating func add(_ name: String, _ text: String, mode: UInt16 = 0o100644) {
        items.append(Item(name: name, data: Data(text.utf8), unixMode: mode))
    }

    func build() -> Data {
        var out = Data()
        var central = Data()
        func le16(_ v: UInt16) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        func le32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        for item in items {
            let offset = UInt32(out.count)
            let crc = item.crcOverride ?? testCRC32(item.data)
            let name = Data(item.name.utf8)
            let localName = Data((item.localNameOverride ?? item.name).utf8)
            let method: UInt16 = item.deflate ? 8 : item.method
            var stored = item.deflate ? (try! (item.data as NSData).compressed(using: .zlib) as Data) : item.data
            if let o = item.storedBytesOverride { stored = o }
            let size = item.declaredSizeOverride ?? UInt32(item.data.count)
            out += le32(0x04034b50) + le16(20) + le16(item.flags) + le16(method) + le16(0) + le16(0)
            out += le32(crc) + le32(UInt32(stored.count)) + le32(size)
            out += le16(UInt16(localName.count)) + le16(0) + localName + stored
            let external = UInt32(item.unixMode ?? 0) << 16
            central += le32(0x02014b50) + le16(item.versionMadeBy) + le16(20) + le16(item.flags) + le16(method)
            central += le16(0) + le16(0) + le32(crc) + le32(UInt32(stored.count)) + le32(size)
            central += le16(UInt16(name.count)) + le16(0) + le16(0) + le16(0) + le16(0) + le32(external) + le32(offset) + name
        }
        let cdOffset = UInt32(out.count)
        out += central
        let count: UInt16 = zip64Marker ? 0xFFFF : UInt16(items.count)
        out += le32(0x06054b50) + le16(diskNumber) + le16(diskNumber) + le16(count) + le16(count)
        out += le32(UInt32(central.count)) + le32(zip64Marker ? 0xFFFF_FFFF : cdOffset) + le16(0)
        return out
    }
}

func testCRC32(_ data: Data) -> UInt32 {
    var crc: UInt32 = 0xFFFF_FFFF
    for byte in data {
        crc ^= UInt32(byte)
        for _ in 0..<8 { crc = (crc >> 1) ^ (0xEDB8_8320 & (0 &- (crc & 1))) }
    }
    return ~crc
}

func fixture(_ name: String) -> Data {
    let url = Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: nil)!
    return try! Data(contentsOf: url)
}

func fixtureURL(_ name: String) -> URL {
    Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: nil)!
}

/// A tiny valid PNG of the given size.
func makePNG(width: Int, height: Int) -> Data {
    var d = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52])
    d += withUnsafeBytes(of: UInt32(width).bigEndian) { Data($0) }
    d += withUnsafeBytes(of: UInt32(height).bigEndian) { Data($0) }
    d += Data([8, 6, 0, 0, 0, 0, 0, 0, 0])   // depth, colour, compression, filter, interlace, fake CRC
    return d
}

let testReader = ManifestReader(qduoVersion: SemanticVersion("26.12.40")!, ownURLSchemes: ["qduo"])

func manifestJSON(id: String = "com.example.p", version: String = "1.0.0", runtime: String = "js",
                  extra: [String: JSONValue] = [:]) -> String {
    var doc: [String: JSONValue] = ["id": .string(id), "name": "P", "version": .string(version),
                                    "runtime": .string(runtime), "apiVersion": 1,
                                    "actions": [["id": "go", "title": "Go"]]]
    if runtime == "js" { doc["main"] = "main.js" } else { doc["command"] = ["./main.py"] }
    for (k, v) in extra { doc[k] = v }
    return String(decoding: JSONValue.object(doc).serialized(), as: UTF8.self)
}
