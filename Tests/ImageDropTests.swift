import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest

/// The image-drop experiment's two pure parts: deciding that a drag carries an
/// image (which shows the drop circle), and picking the best image out of a
/// drop. Type lists are the ones measured with Tools/ImageProbe
/// (docs/image-input.md).
final class ImageDragClassifierTests: XCTestCase {

    private func classify(_ types: [String], _ strings: [String: [String]] = [:]) -> ImageDragClassifier.Decision {
        ImageDragClassifier.classify(types: types) { strings[$0] ?? [] }
    }

    /// Chrome dragging an <img>: bytes, URL, HTML and a promise.
    func testChromeImageDragIsAnImage() {
        let types = ["org.chromium.chromium-initiated-drag", "public.url", "public.url-name", "WebURLsWithTitlesPboardType",
                     "public.jpeg", "com.apple.pasteboard.promised-file-url",
                     "com.apple.pasteboard.promised-file-content-type", "org.chromium.image-html"]
        let d = classify(types, ["com.apple.pasteboard.promised-file-content-type": ["public.jpeg"]])
        XCTAssertTrue(d.isImage)
        XCTAssertEqual(d.reason, "image data (public.jpeg)")
    }

    func testChromeWebPDragIsAnImage() {
        XCTAssertTrue(classify(["public.url", "org.webmproject.webp"]).isImage)
    }

    /// WeChat: a file URL to the original in its temp folder, plus Qt types.
    func testWeChatFileDragIsAnImage() {
        let types = ["public.file-url", "NSFilenamesPboardType", "com.trolltech.anymime.text--uri-list"]
        let d = classify(types, ["public.file-url": ["file:///tmp/RWTemp/abc.png"]])
        XCTAssertTrue(d.isImage)
        XCTAssertEqual(d.reason, "image file (.png)")
    }

    /// A clipboard manager: both a file and the bytes.
    func testFilePlusBytesIsAnImage() {
        XCTAssertTrue(classify(["public.file-url", "public.png"], ["public.file-url": ["file:///tmp/a.PNG"]]).isImage)
    }

    /// Chrome dragging a link: no image of any kind.
    func testLinkDragIsNotAnImage() {
        XCTAssertFalse(classify(["public.url", "public.url-name", "public.utf8-plain-text", "public.html"]).isImage)
    }

    /// Files decide a file drag: a PDF does not count because image bytes ride along.
    func testNonImageFileWinsOverImageBytes() {
        let d = classify(["public.file-url", "public.tiff"], ["public.file-url": ["file:///tmp/report.pdf"]])
        XCTAssertFalse(d.isImage)
    }

    func testFolderIsNotAnImage() {
        XCTAssertFalse(classify(["public.file-url"], ["public.file-url": ["file:///tmp/pictures.png/"]]).isImage)
    }

    func testNoFileURLsAtAllIsNotAnImage() {
        XCTAssertFalse(classify(["public.file-url"]).isImage)
    }

    func testPromiseOfAnImageIsAnImage() {
        let d = classify(["com.apple.pasteboard.promised-file-content-type", "com.apple.NSFilePromiseItemMetaData"],
                         ["com.apple.pasteboard.promised-file-content-type": ["public.heic"]])
        XCTAssertTrue(d.isImage)
    }

    func testPromiseOfAPDFIsNotAnImage() {
        let d = classify(["com.apple.pasteboard.promised-file-content-type"],
                         ["com.apple.pasteboard.promised-file-content-type": ["com.adobe.pdf"]])
        XCTAssertFalse(d.isImage)
    }

    func testLegacyTIFFNameIsAnImage() {
        XCTAssertTrue(classify(["NeXT TIFF v4.0 pasteboard type"]).isImage)
    }

    func testEmptyDragIsNotAnImage() {
        XCTAssertFalse(classify([]).isImage)
    }
}

final class DroppedImageReaderTests: XCTestCase {

    private var pb: NSPasteboard!
    private var folder: URL!

    override func setUpWithError() throws {
        pb = NSPasteboard(name: .init("com.qduo.tests.imagedrop.\(UUID().uuidString)"))
        pb.clearContents()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ImageDropTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        pb.releaseGlobally()
        try? FileManager.default.removeItem(at: folder)
    }

    private func image(_ w: Int, _ h: Int, as type: UTType) -> Data {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.9, green: 0.3, blue: 0.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }

    private func write(_ items: [NSPasteboardItem]) { XCTAssertTrue(pb.writeObjects(items)) }

    func testFileOnDiskWinsOverBytes() throws {
        let file = folder.appendingPathComponent("original.png")
        try image(640, 480, as: .png).write(to: file)
        let bytes = NSPasteboardItem()
        bytes.setData(image(64, 48, as: .png), forType: .png)
        let fileItem = NSPasteboardItem()
        fileItem.setString(file.absoluteString, forType: .fileURL)
        write([bytes, fileItem])

        let got = try XCTUnwrap(DroppedImageReader.read(pb))
        XCTAssertEqual(got.source, .file)
        XCTAssertEqual(got.fileURL?.lastPathComponent, "original.png")
        XCTAssertEqual(got.pixelWidth, 640)
        XCTAssertEqual(got.pixelHeight, 480)
        XCTAssertNil(got.data)
    }

    /// Chrome's case: the app's own JPEG, not a TIFF made from it.
    func testOwnEncodingWinsOverTIFF() throws {
        let item = NSPasteboardItem()
        item.setData(image(300, 200, as: .tiff), forType: .tiff)
        item.setData(image(300, 200, as: .jpeg), forType: .init("public.jpeg"))
        write([item])

        let got = try XCTUnwrap(DroppedImageReader.read(pb))
        XCTAssertEqual(got.source, .data)
        XCTAssertEqual(got.typeIdentifier, "public.jpeg")
        XCTAssertEqual(got.pixelWidth, 300)
        XCTAssertEqual(got.byteCount, got.data?.count)
    }

    func testTIFFAloneIsUsed() throws {
        let item = NSPasteboardItem()
        item.setData(image(30, 20, as: .tiff), forType: .tiff)
        write([item])
        XCTAssertEqual(DroppedImageReader.read(pb)?.typeIdentifier, "public.tiff")
    }

    func testMissingFileFallsBackToBytes() throws {
        let fileItem = NSPasteboardItem()
        fileItem.setString(folder.appendingPathComponent("gone.png").absoluteString, forType: .fileURL)
        let bytes = NSPasteboardItem()
        bytes.setData(image(10, 10, as: .png), forType: .png)
        write([fileItem, bytes])
        XCTAssertEqual(DroppedImageReader.read(pb)?.source, .data)
    }

    func testBytesThatAreNotAnImageGiveNothing() {
        let item = NSPasteboardItem()
        item.setData(Data("not a png".utf8), forType: .png)
        write([item])
        XCTAssertNil(DroppedImageReader.read(pb))
    }

    func testNonImageFileGivesNothing() throws {
        let file = folder.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: file)
        let item = NSPasteboardItem()
        item.setString(file.absoluteString, forType: .fileURL)
        write([item])
        XCTAssertNil(DroppedImageReader.read(pb))
    }

    func testTextGivesNothing() {
        pb.setString("just text", forType: .string)
        XCTAssertNil(DroppedImageReader.read(pb))
    }

    func testEmptyGivesNothing() {
        XCTAssertNil(DroppedImageReader.read(pb))
    }

    /// The pixels handed to text recognition are the image's own, from bytes and from a file.
    func testDecodesToFullSizePixels() throws {
        let item = NSPasteboardItem()
        item.setData(image(320, 240, as: .jpeg), forType: .init("public.jpeg"))
        write([item])
        let fromBytes = try XCTUnwrap(DroppedImageReader.read(pb)?.cgImage())
        XCTAssertEqual(fromBytes.width, 320)
        XCTAssertEqual(fromBytes.height, 240)

        let file = folder.appendingPathComponent("big.png")
        try image(500, 100, as: .png).write(to: file)
        let fromFile = try XCTUnwrap(DroppedImageReader.fromFile(file, source: .file)?.cgImage())
        XCTAssertEqual(fromFile.width, 500)
    }

    func testDecodeOfVanishedFileGivesNil() throws {
        let file = folder.appendingPathComponent("temp.png")
        try image(10, 10, as: .png).write(to: file)
        let got = try XCTUnwrap(DroppedImageReader.fromFile(file, source: .file))
        try FileManager.default.removeItem(at: file)
        XCTAssertNil(got.cgImage())
    }

    /// The log line carries no path.
    func testSummaryHasNoPath() throws {
        let file = folder.appendingPathComponent("secret-name.png")
        try image(8, 8, as: .png).write(to: file)
        let got = try XCTUnwrap(DroppedImageReader.fromFile(file, source: .promise))
        XCTAssertFalse(got.summary.contains("secret-name"))
        XCTAssertTrue(got.summary.hasPrefix("promise, public.png, 8x8px"))
    }
}
