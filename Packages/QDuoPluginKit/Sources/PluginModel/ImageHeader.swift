import Foundation

/// Width and height of a PNG or JPEG read from its header, without decoding the
/// image: icons (≤ 1024 px) and image results (≤ 4096 px, docs section 5) are
/// checked BEFORE anything decodes them, because a small file can declare an
/// enormous canvas.
public enum ImageHeader {
    public enum Format: Equatable, Sendable { case png, jpeg }

    /// Nil when the data is neither, or the header is cut short. JPEG: the first
    /// SOF0–SOF15 marker (except DHT/JPG/DAC), skipping other segments by length.
    public static func dimensions(of data: Data) -> (format: Format, width: Int, height: Int)? {
        let count = data.count
        func byte(_ i: Int) -> Int { Int(data[data.startIndex + i]) }
        func u16(_ i: Int) -> Int { byte(i) << 8 | byte(i + 1) }
        func u32(_ i: Int) -> Int { u16(i) << 16 | u16(i + 2) }

        let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        if data.starts(with: pngSignature) {
            // Signature, IHDR length, "IHDR", width, height.
            guard count >= 24, data[data.startIndex + 12 ..< data.startIndex + 16].elementsEqual("IHDR".utf8) else { return nil }
            return (.png, u32(16), u32(20))
        }

        guard count >= 4, byte(0) == 0xFF, byte(1) == 0xD8 else { return nil }
        var i = 2
        while i + 3 < count {
            guard byte(i) == 0xFF else { return nil }
            let marker = byte(i + 1)
            if marker == 0xFF { i += 1; continue }                    // fill byte
            if (0xD0...0xD7).contains(marker) || marker == 0x01 { i += 2; continue }   // no length
            if marker == 0xD9 || marker == 0xDA { return nil }        // end of image / scan data before a frame
            let length = u16(i + 2)
            guard length >= 2 else { return nil }
            let isFrame = (0xC0...0xCF).contains(marker) && marker != 0xC4 && marker != 0xC8 && marker != 0xCC
            if isFrame {
                // Length, precision, height, width.
                guard i + 9 <= count else { return nil }
                return (.jpeg, u16(i + 7), u16(i + 5))
            }
            i += 2 + length
        }
        return nil
    }
}
