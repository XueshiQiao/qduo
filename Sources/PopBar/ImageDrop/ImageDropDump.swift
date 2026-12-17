import AppKit
import ImageIO

/// Development aid for the image-drop experiment: writes EVERYTHING a drag or a
/// drop hands over into the log, and saves every type's raw bytes to disk, so
/// a failure can be read off the log instead of guessed at.
///
/// ```
/// for every item, for every type on the pasteboard:
///     read its data (timed) and save it as a file in the dump folder
///     log: type, byte count, read time, and what it is —
///         an image (format, pixel size), a property list (in full, up to a
///         limit), text (in full, up to a limit), or the first bytes in hex
/// for every file URL on it: try each way of opening the file and log each
///     attempt's result or error (domain, code, POSIX reason)
/// ```
///
/// The log and the dump folder are local files of the Debug build; they DO
/// contain paths and text. Mask names, accounts and paths before reading them
/// into a conversation. Runs only while the experiment is on, always off the
/// main thread (every read is a round trip to the pasteboard server and to the
/// app that owns the data).
enum ImageDropDump {

    private static let log = FileLog("PopBar.ImageDrop.Dump")
    /// Longest text / property list written to the log in full.
    private static let textLimit = 4000

    static let folder: URL = FileLog.url.deletingLastPathComponent()
        .appendingPathComponent("image-drop-dumps", isDirectory: true)

    /// - Parameter label: names this dump in the log and the folder (`drag12`, `drop3`).
    static func dump(_ pb: NSPasteboard, label: String) {
        let started = Date()
        let stamp = Self.stamp.string(from: Date())
        let dir = folder.appendingPathComponent("\(stamp)-\(label)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let items = pb.pasteboardItems ?? []
        log.info("[\(label)] ===== pasteboard '\(pb.name.rawValue)' changeCount=\(pb.changeCount), \(items.count) item(s), raw data saved to \(dir.path)")
        log.info("[\(label)] all types: \((pb.types ?? []).map(\.rawValue).joined(separator: " | "))")
        for (i, item) in items.enumerated() {
            log.info("[\(label)] item[\(i)]: \(item.types.count) type(s)")
            for (j, type) in item.types.enumerated() {
                let t = Date()
                let data = item.data(forType: type)
                let ms = elapsed(t)
                guard let data else {
                    log.info("[\(label)]   [\(i).\(j)] \(type.rawValue): NO DATA (the app declined or it is a promise) after \(ms)")
                    continue
                }
                let file = dir.appendingPathComponent("item\(i)-\(j)-\(safe(type.rawValue)).bin")
                let saved = (try? data.write(to: file)) != nil
                log.info("[\(label)]   [\(i).\(j)] \(type.rawValue): \(data.count) bytes, read in \(ms)\(saved ? "" : ", NOT saved") — \(describe(data))")
            }
        }
        let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        log.info("[\(label)] readObjects(NSURL, file URLs only) → \(urls.count)")
        for (k, url) in urls.enumerated() { probeAccess(url, label: "\(label)] [url\(k)") }
        let images = pb.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage] ?? []
        log.info("[\(label)] readObjects(NSImage) → \(images.count)\(images.first.map { ", first: \(describe($0))" } ?? "")")
        log.info("[\(label)] ===== dump done in \(elapsed(started))")
    }

    /// Every way of getting at one file, each logged with its result.
    static func probeAccess(_ url: URL, label: String) {
        let fm = FileManager.default
        log.info("[\(label)] file URL: \(url.path)")
        var isDir: ObjCBool = false
        log.info("[\(label)]   fileExists: \(fm.fileExists(atPath: url.path, isDirectory: &isDir)) dir=\(isDir.boolValue), isReadableFile: \(fm.isReadableFile(atPath: url.path))")
        do {
            let a = try fm.attributesOfItem(atPath: url.path)
            log.info("[\(label)]   attributes: size=\(a[.size] ?? "?") owner=\(a[.ownerAccountName] ?? "?") perms=\(a[.posixPermissions].map { String(format: "%o", ($0 as? Int) ?? 0) } ?? "?")")
        } catch { log.info("[\(label)]   attributes: FAILED \(describe(error))") }
        do {
            let h = try FileHandle(forReadingFrom: url)
            let head = try h.read(upToCount: 16) ?? Data()
            try? h.close()
            log.info("[\(label)]   FileHandle open+read: OK, first bytes \(hex(head))")
        } catch { log.info("[\(label)]   FileHandle open+read: FAILED \(describe(error))") }

        let scoped = url.startAccessingSecurityScopedResource()
        let scopedRead = Result { try Data(contentsOf: url, options: .mappedIfSafe) }
        if scoped { url.stopAccessingSecurityScopedResource() }
        log.info("[\(label)]   startAccessingSecurityScopedResource → \(scoped); then Data(contentsOf:): \(outcome(scopedRead))")

        do {
            let bookmark = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
            var stale = false
            let resolved = try URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale)
            let started = resolved.startAccessingSecurityScopedResource()
            let read = Result { try Data(contentsOf: resolved, options: .mappedIfSafe) }
            if started { resolved.stopAccessingSecurityScopedResource() }
            log.info("[\(label)]   security-scoped bookmark: \(bookmark.count) bytes, resolved (stale \(stale)), startAccessing → \(started); read: \(outcome(read))")
        } catch { log.info("[\(label)]   security-scoped bookmark: FAILED \(describe(error))") }

        var coordError: NSError?
        var coordRead: Result<Data, Error> = .failure(NSError(domain: "not-run", code: 0))
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordError) { u in
            coordRead = Result { try Data(contentsOf: u, options: .mappedIfSafe) }
        }
        log.info("[\(label)]   NSFileCoordinator read: \(coordError.map { "coordination FAILED \(describe($0))" } ?? outcome(coordRead))")

        let src = CGImageSourceCreateWithURL(url as CFURL, nil)
        log.info("[\(label)]   CGImageSourceCreateWithURL: \(src.map { "status \(CGImageSourceGetStatus($0).rawValue), count \(CGImageSourceGetCount($0))" } ?? "nil")")
        log.info("[\(label)]   NSImage(contentsOf:): \(NSImage(contentsOf: url).map(describe) ?? "nil")")
    }

    // MARK: - Describing

    static func describe(_ data: Data) -> String {
        if let src = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(src) > 0,
           let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let w = p[kCGImagePropertyPixelWidth], let h = p[kCGImagePropertyPixelHeight] {
            return "IMAGE \(CGImageSourceGetType(src) as String? ?? "?") \(w)x\(h)px"
        }
        if data.starts(with: Array("bplist".utf8)) || data.starts(with: Array("<?xml".utf8)),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) {
            return "property list: " + clip("\(plist)")
        }
        if let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16), !text.isEmpty,
           text.unicodeScalars.allSatisfy({ $0.properties.isWhitespace || $0.properties.generalCategory != .control }) {
            return "text: \"" + clip(text) + "\""
        }
        return "binary, first bytes \(hex(data.prefix(32)))"
    }

    private static func describe(_ image: NSImage) -> String {
        let reps = image.representations.map { "\(type(of: $0)) \($0.pixelsWide)x\($0.pixelsHigh)px" }
        return "size \(Int(image.size.width))x\(Int(image.size.height))pt, reps [\(reps.joined(separator: ", "))]"
    }

    private static func describe(_ error: Error) -> String {
        let e = error as NSError
        var s = "\(e.domain) \(e.code)"
        if let u = e.userInfo[NSUnderlyingErrorKey] as? NSError {
            s += " ← \(u.domain) \(u.code)"
            if u.domain == NSPOSIXErrorDomain { s += " (\(String(cString: strerror(Int32(u.code)))))" }
        }
        return s + ": \(e.localizedDescription)"
    }

    private static func outcome(_ r: Result<Data, Error>) -> String {
        switch r {
        case .success(let d): return "OK \(d.count) bytes — \(describe(d))"
        case .failure(let e): return "FAILED \(describe(e))"
        }
    }

    private static func clip(_ s: String) -> String {
        let flat = s.replacingOccurrences(of: "\n", with: "⏎")
        return flat.count <= textLimit ? flat : String(flat.prefix(textLimit)) + "…(\(flat.count) chars)"
    }

    private static func hex<D: DataProtocol>(_ d: D) -> String { d.map { String(format: "%02x", $0) }.joined(separator: " ") }

    private static func safe(_ type: String) -> String {
        String(type.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" ? $0 : "_" }.prefix(80))
    }

    private static func elapsed(_ since: Date) -> String { String(format: "%.1fms", Date().timeIntervalSince(since) * 1000) }

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return f
    }()
}
