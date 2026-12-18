import AppKit
import UniformTypeIdentifiers
import XCTest

/// What `ClipboardReader` makes of the clipboards real apps leave behind.
final class ClipboardContentTests: XCTestCase {

    private var pb: NSPasteboard!
    private var folder: URL!

    override func setUpWithError() throws {
        pb = NSPasteboard(name: .init("com.qduo.tests.clipboard.\(UUID().uuidString)"))
        pb.clearContents()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ClipboardContentTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        pb.releaseGlobally()
        try? FileManager.default.removeItem(at: folder)
    }

    private func image(_ w: Int, _ h: Int, as type: UTType) -> Data {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }

    private func item(_ pairs: [(NSPasteboard.PasteboardType, Data)]) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        for (type, data) in pairs { item.setData(data, forType: type) }
        return item
    }

    private func text(_ s: String) -> Data { Data(s.utf8) }
    private func write(_ items: [NSPasteboardItem]) { XCTAssertTrue(pb.writeObjects(items)) }
    private var read: ClipboardContent { ClipboardReader.read(pb) }

    func testPlainText() {
        write([item([(.string, text("下周三下午三点评审"))])])
        guard case .text(let t) = read else { return XCTFail("\(read)") }
        XCTAssertEqual(t, "下周三下午三点评审")
    }

    func testPasswordIsNeverRead() {
        write([item([(.string, text("hunter2")), (.init(ClipboardReader.concealedType), Data())])])
        guard case .concealed = read else { return XCTFail("\(read)") }
    }

    func testSingleAddressIsALink() {
        write([item([(.string, text("  https://video.example.com/watch?v=abc123 \n"))])])
        guard case .link(let url) = read else { return XCTFail("\(read)") }
        XCTAssertEqual(url.host, "video.example.com")
    }

    func testAddressInsideASentenceIsText() {
        write([item([(.string, text("see https://example.com for details"))])])
        guard case .text = read else { return XCTFail("\(read)") }
    }

    /// Excel, Numbers, Keynote: the cells as text and as a picture.
    func testTextWinsOverAPictureOfIt() {
        write([item([(.string, text("Q1\t120\nQ2\t140")), (.png, image(200, 80, as: .png))])])
        guard case .text = read else { return XCTFail("\(read)") }
    }

    /// Safari's Copy Image: the bytes plus the image's address as text.
    func testImageWinsOverItsOwnAddress() {
        write([item([(.tiff, image(300, 200, as: .tiff)), (.string, text("https://img.example.com/a.jpg"))])])
        guard case .image(let img) = read else { return XCTFail("\(read)") }
        XCTAssertEqual(img.pixelWidth, 300)
    }

    /// Chrome's Copy Image: bytes only.
    func testImageBytes() {
        write([item([(.png, image(320, 240, as: .png))])])
        guard case .image(let img) = read else { return XCTFail("\(read)") }
        XCTAssertEqual(img.source, .data)
        XCTAssertEqual(img.pixelHeight, 240)
    }

    /// Finder: the file URL, its name as text and its icon as TIFF — the file,
    /// not the icon.
    func testFinderFileIsNotItsIcon() throws {
        let file = folder.appendingPathComponent("report.pdf")
        try text("%PDF-1.4").write(to: file)
        write([item([(.fileURL, text(file.absoluteString)), (.string, text("report.pdf")),
                     (.tiff, image(64, 64, as: .tiff))])])
        guard case .file(let url, let n) = read else { return XCTFail("\(read)") }
        XCTAssertEqual(url.lastPathComponent, "report.pdf")
        XCTAssertEqual(n, 1)
    }

    func testSeveralFilesUseTheFirst() throws {
        let a = folder.appendingPathComponent("a.txt"), b = folder.appendingPathComponent("b.txt")
        try text("a").write(to: a); try text("b").write(to: b)
        write([item([(.fileURL, text(a.absoluteString))]), item([(.fileURL, text(b.absoluteString))])])
        guard case .file(let url, let n) = read else { return XCTFail("\(read)") }
        XCTAssertEqual(url.lastPathComponent, "a.txt")
        XCTAssertEqual(n, 2)
    }

    /// Finder copy of an image file: the original file.
    func testImageFileIsTheImage() throws {
        let file = folder.appendingPathComponent("shot.png")
        try image(800, 600, as: .png).write(to: file)
        write([item([(.fileURL, text(file.absoluteString)), (.tiff, image(64, 64, as: .tiff))])])
        guard case .image(let img) = read else { return XCTFail("\(read)") }
        XCTAssertEqual(img.source, .file)
        XCTAssertEqual(img.pixelWidth, 800)
    }

    /// WeChat: a path QDuo may not open, plus the original as TIFF bytes.
    func testUnreadableImageFileFallsBackToTheBytes() {
        let missing = folder.appendingPathComponent("gone.png")
        write([item([(.fileURL, text(missing.absoluteString)), (.tiff, image(2215, 2082, as: .tiff))])])
        guard case .image(let img) = read else { return XCTFail("\(read)") }
        XCTAssertEqual(img.source, .data)
        XCTAssertEqual(img.pixelWidth, 2215)
    }

    func testEmpty() {
        guard case .empty = read else { return XCTFail("\(read)") }
    }

    func testWhitespaceOnlyIsEmpty() {
        write([item([(.string, text("  \n\t "))])])
        guard case .empty = read else { return XCTFail("\(read)") }
    }

    func testSingleLinkRules() {
        XCTAssertNotNil(ClipboardReader.singleLink("http://example.com/a?b=1"))
        XCTAssertNotNil(ClipboardReader.singleLink("HTTPS://example.com"))
        XCTAssertNil(ClipboardReader.singleLink("ftp://example.com/file"))
        XCTAssertNil(ClipboardReader.singleLink("https://"))
        XCTAssertNil(ClipboardReader.singleLink("example.com"))
        XCTAssertNil(ClipboardReader.singleLink("https://example.com and more"))
    }
}
