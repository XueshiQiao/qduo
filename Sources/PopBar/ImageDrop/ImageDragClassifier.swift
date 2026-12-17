import Foundation
import UniformTypeIdentifiers

/// Decides, from what a drag put on the drag pasteboard, whether the user is
/// dragging an image — the only kind of drag that shows the drop circle.
/// Dragging text, a link, a window, a folder or a non-image file shows nothing.
///
/// What apps were measured to put there (`docs/image-input.md`):
/// - Chrome: the image's own bytes (`public.jpeg` / `public.png` /
///   `org.webmproject.webp`), plus its URL, an `<img>` and a file promise;
/// - WeChat: a `public.file-url` to the original file in its temp folder;
/// - a clipboard manager: both bytes and a file URL.
enum ImageDragClassifier {

    struct Decision: Equatable {
        let isImage: Bool
        /// Short reason for the log. Never a path or a URL.
        let reason: String
    }

    static let fileURLType = "public.file-url"
    static let promiseContentType = "com.apple.pasteboard.promised-file-content-type"

    /// - Parameters:
    ///   - types: every type identifier on the pasteboard.
    ///   - strings: the string value of one type across all the pasteboard's
    ///     items (only asked for file URLs and the promise's content type).
    static func classify(types: [String], strings: (String) -> [String]) -> Decision {
        // Files first: when files are dragged, they ARE the drag. A Finder drag
        // of a PDF must not count because some image-ish type rides along.
        if types.contains(fileURLType) {
            let urls = strings(fileURLType).compactMap(URL.init(string:))
            if let image = urls.first(where: isImageFile) {
                return Decision(isImage: true, reason: "image file (.\(image.pathExtension.lowercased()))")
            }
            return Decision(isImage: false, reason: "\(urls.count) file(s), none of them an image")
        }
        if let type = types.first(where: isImageType) {
            return Decision(isImage: true, reason: "image data (\(type))")
        }
        if types.contains(promiseContentType) {
            if let kind = strings(promiseContentType).first(where: { UTType($0)?.conforms(to: .image) == true }) {
                return Decision(isImage: true, reason: "promised image file (\(kind))")
            }
            return Decision(isImage: false, reason: "promised file(s) that are not images")
        }
        return Decision(isImage: false, reason: "no image among \(types.count) types")
    }

    /// Pre-UTI names some apps still use for image bytes.
    static let legacyImageTypes: Set<String> = ["NeXT TIFF v4.0 pasteboard type", "Apple PNG pasteboard type"]

    static func isImageType(_ id: String) -> Bool {
        if legacyImageTypes.contains(id) { return true }
        return UTType(id)?.conforms(to: .image) ?? false
    }

    static func isImageFile(_ url: URL) -> Bool {
        guard url.isFileURL, !url.hasDirectoryPath else { return false }
        return UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) ?? false
    }
}
