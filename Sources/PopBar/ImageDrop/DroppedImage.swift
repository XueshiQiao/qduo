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

    /// - Parameter note: receives one line per step (what was tried, how it
    ///   went, how long it took) for the development log. Never a path or bytes.
    static func read(_ pb: NSPasteboard, note: (String) -> Void = { _ in }) -> DroppedImage? {
        // File URLs through `readObjects`, not as strings: a dropped file URL may
        // carry the system's permission to open that one file, and only this call
        // takes it up. WeChat's files live in its own container, which macOS keeps
        // other apps out of: opened by path, every WeChat drop failed with
        // "Operation not permitted". Whether this call fixes it is still to be
        // confirmed with a real drag (docs/image-input.md).
        var t = Date()
        let urls = fileURLs(pb)
        note("file URLs via readObjects: \(urls.count) (\(elapsed(t)))")
        for (i, url) in urls.enumerated() {
            let ext = url.pathExtension.lowercased()
            guard ImageDragClassifier.isImageFile(url) else {
                note("  file[\(i)] .\(ext.isEmpty ? "?" : ext): not an image type — skipped")
                continue
            }
            t = Date()
            if let image = fromFile(url, source: .file) {
                note("  file[\(i)] .\(ext): decoded in \(elapsed(t)) — \(image.summary)")
                return image
            }
            note("  file[\(i)] .\(ext): unusable — \(whyUnreadable(url))")
        }
        let items = pb.pasteboardItems ?? []
        note("items: \(items.count)")
        for (i, item) in items.enumerated() {
            let imageTypes = item.types.map(\.rawValue).filter(ImageDragClassifier.isImageType)
            note("  item[\(i)] \(item.types.count) types, image types: \(imageTypes.isEmpty ? "none" : imageTypes.joined(separator: ", "))")
            for type in imageTypes.sorted(by: { isTIFF($1) && !isTIFF($0) }) {
                t = Date()
                guard let data = item.data(forType: .init(type)) else {
                    note("    \(type): the app handed over no data (\(elapsed(t)))")
                    continue
                }
                if let image = fromData(data) {
                    note("    \(type): \(data.count) bytes read and decoded in \(elapsed(t)) — \(image.summary)")
                    return image
                }
                note("    \(type): \(data.count) bytes that ImageIO cannot decode (\(elapsed(t)))")
            }
        }
        note("no usable image on the pasteboard")
        return nil
    }

    private static func elapsed(_ since: Date) -> String {
        String(format: "%.1fms", Date().timeIntervalSince(since) * 1000)
    }

    static func fileURLs(_ pb: NSPasteboard) -> [URL] {
        pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    /// Why nothing usable came out of a drop, for the log: per file, whether it
    /// exists and why opening it failed — never the path.
    static func diagnose(_ pb: NSPasteboard) -> String {
        let urls = fileURLs(pb)
        let types = (pb.types ?? []).count
        guard !urls.isEmpty else { return "\(types) types, no file URL, no decodable image bytes" }
        let files = urls.prefix(5).map { url -> String in
            let ext = url.pathExtension.lowercased()
            return ".\(ext.isEmpty ? "?" : ext): \(whyUnreadable(url))"
        }
        return "\(types) types, \(urls.count) file(s): " + files.joined(separator: "; ")
    }

    /// "missing", "opens, but ImageIO cannot decode it", or the open error as
    /// domain/code and the POSIX reason (e.g. "Operation not permitted").
    static func whyUnreadable(_ url: URL) -> String {
        guard FileManager.default.fileExists(atPath: url.path) else { return "missing" }
        do {
            let handle = try FileHandle(forReadingFrom: url)
            try? handle.close()
            return "opens, but ImageIO cannot decode it"
        } catch let error as NSError {
            var reason = "open failed: \(error.domain) \(error.code)"
            if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError, underlying.domain == NSPOSIXErrorDomain {
                reason += " (POSIX \(underlying.code) \(String(cString: strerror(Int32(underlying.code)))))"
            }
            return reason
        }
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
