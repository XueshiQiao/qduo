import AppKit
import ImageIO

/// An image the user dropped on the drop circle.
struct DroppedImage {
    enum Source: String {
        /// The app handed over a file that already exists (WeChat).
        case file
        /// The app handed over the image's bytes (Chrome).
        case data
        /// The app wrote a file only after the drop (a file promise).
        case promise
    }

    let source: Source
    /// Set for `.file` and `.promise`.
    let fileURL: URL?
    /// Set for `.data`.
    let data: Data?
    /// The image's format, as ImageIO reads it (`public.jpeg`, …).
    let typeIdentifier: String
    let pixelWidth: Int
    let pixelHeight: Int
    let byteCount: Int

    /// The pixels, for text recognition. Decodes the whole image: call off the
    /// main thread. Nil if the file has gone or no longer decodes.
    func cgImage() -> CGImage? {
        let src: CGImageSource?
        if let data { src = CGImageSourceCreateWithData(data as CFData, nil) }
        else if let fileURL { src = CGImageSourceCreateWithURL(fileURL as CFURL, nil) }
        else { src = nil }
        guard let src else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    /// For the log: never the path or the bytes.
    var summary: String {
        "\(source.rawValue), \(typeIdentifier), \(pixelWidth)x\(pixelHeight)px, \(byteCount) bytes"
    }
}

/// Picks the best image out of a dropped pasteboard.
///
/// ```
/// if an item is a file URL to an image that decodes: that file (the original)
/// else if an item carries image bytes that decode: those bytes, preferring the
///     app's own encoding (JPEG/PNG/WebP…) over a TIFF made from it
/// else: nil — the caller then tries a file promise; a bare URL is not
///     downloaded (not needed by any app measured so far)
/// ```
///
/// Every read is a round trip to the pasteboard server, and lazily provided
/// data to the app that owns it: call off the main thread.
enum DroppedImageReader {

    static func read(_ pb: NSPasteboard) -> DroppedImage? {
        let items = pb.pasteboardItems ?? []
        for item in items {
            guard let s = item.string(forType: .fileURL), let url = URL(string: s),
                  ImageDragClassifier.isImageFile(url) else { continue }
            if let image = fromFile(url, source: .file) { return image }
        }
        for item in items {
            let imageTypes = item.types.map(\.rawValue).filter(ImageDragClassifier.isImageType)
            for type in imageTypes.sorted(by: { isTIFF($1) && !isTIFF($0) }) {
                if let data = item.data(forType: .init(type)), let image = fromData(data) { return image }
            }
        }
        return nil
    }

    static func fromFile(_ url: URL, source: DroppedImage.Source) -> DroppedImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let (type, w, h) = describe(src) else { return nil }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return DroppedImage(source: source, fileURL: url, data: nil, typeIdentifier: type,
                            pixelWidth: w, pixelHeight: h, byteCount: size)
    }

    static func fromData(_ data: Data) -> DroppedImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil), let (type, w, h) = describe(src) else { return nil }
        return DroppedImage(source: .data, fileURL: nil, data: data, typeIdentifier: type,
                            pixelWidth: w, pixelHeight: h, byteCount: data.count)
    }

    /// Format and pixel size, or nil when ImageIO cannot read an image out of it.
    private static func describe(_ src: CGImageSource) -> (String, Int, Int)? {
        guard CGImageSourceGetCount(src) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else { return nil }
        return (CGImageSourceGetType(src) as String? ?? "?", w, h)
    }

    private static func isTIFF(_ id: String) -> Bool { id == "public.tiff" || id.contains("TIFF") }
}
