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
        unimplemented()
    }
}
