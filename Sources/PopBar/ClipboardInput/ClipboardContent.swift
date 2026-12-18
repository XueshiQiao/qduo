import AppKit
import UniformTypeIdentifiers

/// What the clipboard holds, as the clipboard-input experiment sees it.
enum ClipboardContent {
    /// Nothing QDuo can work on (empty, or only types it does not read).
    case empty
    /// Marked as a password by the app that copied it (nspasteboard.org
    /// `ConcealedType`). Never read further, never shown, never logged.
    case concealed
    case text(String)
    /// A single web address and nothing else.
    case link(URL)
    /// A file copied in Finder (or any app that copies files) that is not an
    /// image. `count` is how many files were copied; only the first is used.
    case file(URL, count: Int)
    case image(DroppedImage)

    var kindName: String {
        switch self {
        case .empty: return "empty"
        case .concealed: return "concealed"
        case .text: return "text"
        case .link: return "link"
        case .file: return "file"
        case .image: return "image"
        }
    }
}

/// Decides what the clipboard holds.
///
/// ```
/// if the copying app marked it as a password: concealed (nothing else is read)
/// if it carries file URLs:
///     if the first file is an image (by its extension):
///         the image — from the file, or from the image bytes copied with it
///         when the file cannot be opened (WeChat: its files are off limits to
///         other apps, its Copy also puts the original as TIFF bytes)
///     else: that file
/// if it carries text that is not just one web address: that text
///     (Excel, Numbers, Keynote copy a picture of the cells as well — the text
///     is what the user meant)
/// if it carries image bytes: that image
///     (Safari's Copy Image adds the image's address as text: the image wins)
/// if the text is one web address: that link
/// else: empty
/// ```
///
/// Every read is a round trip to the pasteboard server, and lazily provided data
/// to the app that copied it: call off the main thread.
enum ClipboardReader {

    static let concealedType = "org.nspasteboard.ConcealedType"

    /// - Parameter note: one line per step for the development log. Never the
    ///   text, a path or bytes.
    static func read(_ pb: NSPasteboard, note: (String) -> Void = { _ in }) -> ClipboardContent {
        let types = (pb.types ?? []).map(\.rawValue)
        note("types (\(types.count)): \(types.joined(separator: ", "))")
        if types.contains(concealedType) {
            note("marked as a password (\(concealedType)) → not read")
            return .concealed
        }

        let files = DroppedImageReader.fileURLs(pb)
        if let first = files.first {
            let ext = first.pathExtension.lowercased()
            if ImageDragClassifier.isImageFile(first) {
                note("\(files.count) file URL(s), the first is an image (.\(ext)) → reading it, or the image bytes copied with it")
                if let image = DroppedImageReader.read(pb, note: note) { return .image(image) }
                note("no image could be read → treating it as a file")
            } else {
                note("\(files.count) file URL(s), the first is not an image (.\(ext.isEmpty ? "?" : ext)) → file")
            }
            return .file(first, count: files.count)
        }

        let text = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let link = text.isEmpty ? nil : singleLink(text)
        note("text: \(text.count) chars\(text.isEmpty ? "" : link == nil ? ", not a single link" : ", a single link")")
        if !text.isEmpty, link == nil { return .text(text) }

        if types.contains(where: ImageDragClassifier.isImageType) {
            note("image bytes on the clipboard → reading them")
            if let image = DroppedImageReader.read(pb, note: note) { return .image(image) }
            note("the image bytes did not decode")
        }
        if let link { return .link(link) }
        return .empty
    }

    /// `text` as a web address, when it is exactly one http(s) address with
    /// nothing around it.
    static func singleLink(_ text: String) -> URL? {
        guard !text.contains(where: { $0.isWhitespace }),
              let url = URL(string: text),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }
}
