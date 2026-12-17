import AppKit
import ImageIO
import UniformTypeIdentifiers

/// What a pasteboard (the clipboard, the drag pasteboard, or a drop) offers as
/// an image, gathered while dumping it. The verdict line at the end of every
/// dump is built from this.
struct ImageVerdict: CustomStringConvertible {
    var imageData: [String] = []     // pixels carried directly (PNG/TIFF/JPEG…)
    var imageFiles: [String] = []    // a file URL that points at an image on disk
    var promises: [String] = []      // a file the app will write only after a drop
    var htmlImages: [String] = []    // an <img> inside copied/dragged HTML
    var imageURLs: [String] = []     // a URL that looks like an image
    var otherURLs: Int = 0
    var otherFiles: Int = 0

    var hasImage: Bool { !imageData.isEmpty || !imageFiles.isEmpty || !promises.isEmpty || !htmlImages.isEmpty || !imageURLs.isEmpty }

    /// The order a real implementation would prefer: an original file on disk,
    /// then pixels in memory, then a promised file (only on drop), then a URL
    /// that still has to be downloaded.
    var best: String {
        if !imageFiles.isEmpty { return "image file on disk" }
        if !imageData.isEmpty { return "image data in the pasteboard" }
        if !promises.isEmpty { return "file promise (needs a drop)" }
        if !htmlImages.isEmpty { return "<img> in HTML (needs a download)" }
        if !imageURLs.isEmpty { return "image URL (needs a download)" }
        return "NONE"
    }

    var description: String {
        "imageData=\(imageData.count) imageFiles=\(imageFiles.count) promises=\(promises.count) "
            + "htmlImg=\(htmlImages.count) imageURLs=\(imageURLs.count) otherURLs=\(otherURLs) otherFiles=\(otherFiles) "
            + "→ image available: \(hasImage ? "YES" : "NO"), best source: \(best)"
    }
}

enum Dumper {

    /// Logs every item and every type on `pb`, with the size of each type's
    /// data, how long reading it took, and what it contains (never the text
    /// itself). Images found are saved into the run's `files/` folder when
    /// `savePrefix` is given. Must not be called on the main thread: every
    /// read is a round trip to the pasteboard server and, for lazily provided
    /// data, to the app that owns it.
    @discardableResult
    static func dump(_ pb: NSPasteboard, tag: String, savePrefix: String?) -> ImageVerdict {
        let started = Date()
        let items = pb.pasteboardItems ?? []
        log(tag, "pasteboard '\(pb.name.rawValue)' changeCount=\(pb.changeCount) items=\(items.count) (listing items took \(ms(since: started)))")
        log(tag, "  all types: \((pb.types ?? []).map(\.rawValue).joined(separator: ", "))")
        let canNSImage = pb.canReadObject(forClasses: [NSImage.self], options: nil)
        let canImageFile = pb.canReadObject(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true,
            .urlReadingContentsConformToTypes: [UTType.image.identifier],
        ])
        let canPromise = pb.canReadObject(forClasses: [NSFilePromiseReceiver.self], options: nil)
        log(tag, "  AppKit says: canRead NSImage=\(canNSImage) imageFileURL=\(canImageFile) filePromise=\(canPromise)")

        var verdict = ImageVerdict()
        for (i, item) in items.enumerated() {
            log(tag, "  item[\(i)] has \(item.types.count) types")
            for type in item.types {
                let readStart = Date()
                let data = item.data(forType: type)
                let readTime = ms(since: readStart)
                let what = describe(type: type, data: data, verdict: &verdict,
                                    savePath: savePrefix.map { "\($0)-item\(i)" })
                log(tag, "    • \(type.rawValue) — \(data.map { "\($0.count) bytes" } ?? "NO DATA") (read \(readTime)) — \(what)")
            }
        }
        log(tag, "  VERDICT \(verdict)")
        log(tag, "  dump finished in \(ms(since: started))")
        return verdict
    }

    /// Cheap first look at a drag, from the type names alone (plus the file
    /// URLs, which are short): decides whether the small drop circle should
    /// appear. The full dump runs after the circle is already up.
    static func quickGuess(_ pb: NSPasteboard) -> (isImage: Bool, reason: String) {
        let types = (pb.types ?? []).map(\.rawValue)
        if let t = types.first(where: isImageType) { return (true, "image data type \(t)") }
        if types.contains("com.apple.pasteboard.promised-file-content-type") {
            let contentType = pb.string(forType: .init("com.apple.pasteboard.promised-file-content-type")) ?? ""
            if let ut = UTType(contentType) {
                return (ut.conforms(to: .image), "file promise of type \(contentType)")
            }
            return (true, "file promise, content type unreadable ('\(contentType.prefix(40))')")
        }
        if types.contains(where: { $0.lowercased().contains("promise") }) {
            return (true, "some promise type present")
        }
        if types.contains(NSPasteboard.PasteboardType.fileURL.rawValue) {
            for item in pb.pasteboardItems ?? [] {
                if let s = item.string(forType: .fileURL), let url = URL(string: s),
                   let ut = UTType(filenameExtension: url.pathExtension), ut.conforms(to: .image) {
                    return (true, "file URL to an image (.\(url.pathExtension))")
                }
            }
            return (false, "file URL(s), none is an image")
        }
        if types.contains(NSPasteboard.PasteboardType.html.rawValue),
           let html = pb.string(forType: .html), html.range(of: "<img", options: .caseInsensitive) != nil {
            return (true, "HTML containing <img>")
        }
        return (false, "no image-like type among \(types.count) types")
    }

    // MARK: - One type

    private static func describe(type: NSPasteboard.PasteboardType, data: Data?,
                                 verdict: inout ImageVerdict, savePath: String?) -> String {
        let id = type.rawValue
        guard let data else {
            if id.lowercased().contains("promise") { verdict.promises.append(id) }
            return "nothing handed over (lazy data the app declined, or a promise)"
        }
        if data.isEmpty { return "empty" }

        if isImageType(id) {
            if let info = imageInfo(data: data) {
                verdict.imageData.append("\(id) \(info)")
                let saved = savePath.flatMap { save(data, name: "\($0).\(fileExtension(for: id))") }
                return info + (saved.map { " — saved as files/\($0)" } ?? "")
            }
            return "image type, but ImageIO cannot decode it; first bytes \(hex(data))"
        }

        if id.lowercased().contains("promise") {
            verdict.promises.append(id)
            if let s = String(data: data, encoding: .utf8) {
                return id.contains("content-type") ? "promised content type '\(s.prefix(80))'" : "promise text, \(s.count) chars"
            }
            return "promise data, \(plistShape(data) ?? "binary " + hex(data))"
        }

        if let shape = plistShape(data) {
            for path in plistPaths(data) {
                let (desc, isImage) = fileInfo(URL(fileURLWithPath: path))
                if isImage { verdict.imageFiles.append(desc) } else { verdict.otherFiles += 1 }
                log("dump", "        path in property list: \(desc)")
            }
            return "property list \(shape)"
        }

        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else {
            return "binary, first bytes \(hex(data))"
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

        if id == NSPasteboard.PasteboardType.fileURL.rawValue || trimmed.hasPrefix("file://") {
            guard let url = URL(string: trimmed) else { return "file URL that does not parse (\(trimmed.count) chars)" }
            let (desc, isImage) = fileInfo(url)
            if isImage { verdict.imageFiles.append(desc) } else { verdict.otherFiles += 1 }
            return desc
        }

        if id == NSPasteboard.PasteboardType.html.rawValue || id == "Apple Web Archive pasteboard type"
            || trimmed.range(of: "<img", options: .caseInsensitive) != nil {
            let imgs = htmlImages(text)
            verdict.htmlImages.append(contentsOf: imgs)
            for (n, img) in imgs.prefix(20).enumerated() { log("dump", "        <img> #\(n): \(img)") }
            let anchors = text.components(separatedBy: "<a ").count - 1
            return "markup, \(text.count) chars, \(imgs.count) <img>, \(anchors) <a>"
        }

        if !trimmed.contains("\n"), !trimmed.contains(" "), let scheme = URL(string: trimmed)?.scheme?.lowercased(),
           ["http", "https", "data", "blob"].contains(scheme) {
            if looksLikeImageURL(trimmed) {
                verdict.imageURLs.append(Redact.url(trimmed))
                return "image-looking URL \(Redact.url(trimmed))"
            }
            verdict.otherURLs += 1
            return "URL \(Redact.url(trimmed))"
        }

        let lines = text.split(whereSeparator: \.isNewline).count
        return "text, \(text.count) chars, \(lines) lines (content not logged)"
    }

    // MARK: - Images

    static let legacyImageTypes: Set<String> = [
        "NeXT TIFF v4.0 pasteboard type", "Apple PNG pasteboard type", "com.apple.pict",
        "Apple PICT pasteboard type", "CorePasteboardFlavorType 0x50494354",
    ]

    static func isImageType(_ id: String) -> Bool {
        if legacyImageTypes.contains(id) { return true }
        guard let ut = UTType(id) else { return false }
        return ut.conforms(to: .image)
    }

    static func fileExtension(for id: String) -> String {
        if let ext = UTType(id)?.preferredFilenameExtension { return ext }
        return id.contains("PNG") ? "png" : id.contains("TIFF") ? "tiff" : "bin"
    }

    /// Format, pixel size, frame count, DPI, alpha, colour model, bit depth,
    /// colour profile and orientation — enough to tell an original image from a
    /// screen-resolution re-encode.
    static func imageInfo(data: Data) -> String? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap(describe)
    }

    static func imageInfo(url: URL) -> String? {
        CGImageSourceCreateWithURL(url as CFURL, nil).flatMap(describe)
    }

    private static func describe(_ src: CGImageSource) -> String? {
        let count = CGImageSourceGetCount(src)
        guard count > 0 else { return nil }
        let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]
        func v(_ k: CFString) -> String { p[k].map { "\($0)" } ?? "?" }
        return "image \(CGImageSourceGetType(src) as String? ?? "?") "
            + "\(v(kCGImagePropertyPixelWidth))x\(v(kCGImagePropertyPixelHeight))px frames=\(count) "
            + "dpi=\(v(kCGImagePropertyDPIWidth)) alpha=\(v(kCGImagePropertyHasAlpha)) "
            + "color=\(v(kCGImagePropertyColorModel)) depth=\(v(kCGImagePropertyDepth)) "
            + "profile='\(v(kCGImagePropertyProfileName))' orientation=\(v(kCGImagePropertyOrientation))"
    }

    static func looksLikeImageURL(_ s: String) -> Bool {
        if s.lowercased().hasPrefix("data:image/") { return true }
        guard let url = URL(string: s) else { return false }
        let ext = url.pathExtension.lowercased()
        return ["png", "jpg", "jpeg", "gif", "webp", "heic", "avif", "bmp", "tif", "tiff", "svg"].contains(ext)
    }

    // MARK: - Files

    static func fileInfo(_ url: URL) -> (String, isImage: Bool) {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        let exists = fm.fileExists(atPath: url.path, isDirectory: &isDir)
        let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue
        let ut = UTType(filenameExtension: url.pathExtension)
        let isImage = !isDir.boolValue && (ut?.conforms(to: .image) ?? false)
        var desc = "file \(Redact.path(url.path)) exists=\(exists) dir=\(isDir.boolValue) size=\(size.map(String.init) ?? "?") uti=\(ut?.identifier ?? "?")"
        if isImage, exists { desc += " " + (imageInfo(url: url) ?? "ImageIO cannot decode it") }
        return (desc, isImage)
    }

    static func save(_ data: Data, name: String) -> String? {
        let url = ProbeLog.shared.filesDir.appendingPathComponent(name)
        do { try data.write(to: url); return name } catch {
            log("dump", "        could not save \(name): \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - HTML

    private static let imgTag = try! NSRegularExpression(pattern: "<img\\b[^>]*>", options: .caseInsensitive)

    /// One redacted line per `<img>`: where it points, the size attributes, and
    /// whether alt text / srcset exist (their content is not logged).
    static func htmlImages(_ html: String) -> [String] {
        imgTag.matches(in: html, range: NSRange(html.startIndex..., in: html)).compactMap { m in
            guard let r = Range(m.range, in: html) else { return nil }
            let tag = String(html[r])
            let src = attribute("src", in: tag).map { Redact.url($0.replacingOccurrences(of: "&amp;", with: "&")) } ?? "<no src>"
            return "src=\(src) width=\(attribute("width", in: tag) ?? "-") height=\(attribute("height", in: tag) ?? "-") "
                + "alt=\(attribute("alt", in: tag).map { "<\($0.count) chars>" } ?? "-") srcset=\(attribute("srcset", in: tag) != nil)"
        }
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        let re = try! NSRegularExpression(pattern: "\\b\(name)\\s*=\\s*(\"([^\"]*)\"|'([^']*)'|([^\\s>]+))", options: .caseInsensitive)
        guard let m = re.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)) else { return nil }
        for g in 2...4 where m.range(at: g).location != NSNotFound {
            if let r = Range(m.range(at: g), in: tag) { return String(tag[r]) }
        }
        return nil
    }

    // MARK: - Property lists

    /// The shape of a property list: keys and value kinds, with strings shown
    /// only as their length unless they are a URL or path (then redacted).
    static func plistShape(_ data: Data) -> String? {
        guard data.starts(with: Array("bplist".utf8)) || data.starts(with: Array("<?xml".utf8)),
              let obj = try? PropertyListSerialization.propertyList(from: data, format: nil) else { return nil }
        return shape(obj, depth: 0)
    }

    private static func shape(_ o: Any, depth: Int) -> String {
        if depth > 4 { return "…" }
        switch o {
        case let s as String:
            if s.hasPrefix("/") { return "\"\(Redact.path(s))\"" }
            if URL(string: s)?.scheme != nil, !s.contains(" ") { return "\"\(Redact.url(s))\"" }
            return "str(\(s.count))"
        case is NSNumber: return "num"
        case let d as Data: return "data(\(d.count))"
        case is Date: return "date"
        case let a as [Any]:
            return "[" + a.prefix(6).map { shape($0, depth: depth + 1) }.joined(separator: ", ")
                + (a.count > 6 ? ", …(\(a.count) total)" : "") + "]"
        case let d as [String: Any]:
            return "{" + d.keys.sorted().prefix(16).map { "\($0): \(shape(d[$0]!, depth: depth + 1))" }.joined(separator: ", ")
                + (d.count > 16 ? ", …(\(d.count) keys)" : "") + "}"
        default: return "\(type(of: o))"
        }
    }

    /// Absolute paths anywhere in a property list (`NSFilenamesPboardType` is an
    /// array of them).
    private static func plistPaths(_ data: Data) -> [String] {
        guard let obj = try? PropertyListSerialization.propertyList(from: data, format: nil) else { return [] }
        var out: [String] = []
        func walk(_ o: Any) {
            switch o {
            case let s as String where s.hasPrefix("/"): out.append(s)
            case let a as [Any]: a.forEach(walk)
            case let d as [String: Any]: d.values.forEach(walk)
            default: break
            }
        }
        walk(obj)
        return out
    }

    static func hex(_ data: Data) -> String {
        data.prefix(8).map { String(format: "%02x", $0) }.joined(separator: " ")
    }
}
