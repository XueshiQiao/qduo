import AppKit
import ImageIO
import UniformTypeIdentifiers

/// `--selftest`: fills a private pasteboard (never the user's clipboard) with
/// an image, a file URL to an image, HTML with an <img>, a data: URL and some
/// text, dumps it, and checks that (a) every image source is recognised and
/// (b) none of the planted private values reached the log.
enum SelfTest {
    static func run() -> Bool {
        let secret = "SECRET-TOKEN-8f3a"
        let planted = [secret, "probe-user@example.com", "198.51.100.23", "Private Person Name", NSUserName()]
        var ok = true
        func check(_ cond: Bool, _ what: String) {
            log("selftest", "\(cond ? "PASS" : "FAIL") \(what)")
            if !cond { ok = false }
        }

        let png = makePNG(width: 300, height: 200)
        let imageFile = ProbeLog.shared.dir.appendingPathComponent("selftest-\(NSUserName())-photo.png")
        try? png.write(to: imageFile)

        let pb = NSPasteboard(name: .init("com.qduo.imageprobe.selftest"))
        pb.clearContents()
        let itemImage = NSPasteboardItem()
        itemImage.setData(png, forType: .png)
        let itemFile = NSPasteboardItem()
        itemFile.setString(imageFile.absoluteString, forType: .fileURL)
        let itemHTML = NSPasteboardItem()
        itemHTML.setString("<p>Private Person Name</p><img src=\"https://198.51.100.23/a/b.png?token=\(secret)&amp;w=10\" width=\"300\" alt=\"Private Person Name\">", forType: .html)
        itemHTML.setString("Private Person Name probe-user@example.com", forType: .string)
        let itemURL = NSPasteboardItem()
        itemURL.setString("data:image/png;base64," + png.base64EncodedString(), forType: .URL)
        pb.writeObjects([itemImage, itemFile, itemHTML, itemURL])

        let v = Dumper.dump(pb, tag: "selftest", savePrefix: "selftest")
        check(v.imageData.count == 1, "PNG data recognised (\(v.imageData.count))")
        check(v.imageData.first?.contains("300x200px") == true, "PNG pixel size read")
        check(v.imageFiles.count == 1, "file URL to an image recognised (\(v.imageFiles.count))")
        check(v.htmlImages.count == 1, "<img> in HTML recognised (\(v.htmlImages.count))")
        check(v.imageURLs.count == 1, "data:image URL recognised (\(v.imageURLs.count))")
        check(v.best == "image file on disk", "best source is the file (\(v.best))")
        let guess = Dumper.quickGuess(pb)
        check(guess.isImage, "quick guess says image (\(guess.reason))")

        let textOnly = NSPasteboard(name: .init("com.qduo.imageprobe.selftest2"))
        textOnly.clearContents()
        textOnly.setString("just text", forType: .string)
        check(!Dumper.quickGuess(textOnly).isImage, "quick guess says a text drag is not an image")
        check(!Dumper.dump(textOnly, tag: "selftest", savePrefix: nil).hasImage, "text-only pasteboard has no image")

        ProbeLog.shared.flush()
        let logText = (try? String(contentsOf: ProbeLog.shared.dir.appendingPathComponent("probe.log"), encoding: .utf8)) ?? ""
        for value in planted {
            check(!logText.contains(value), "private value of \(value.count) chars is not in the log")
        }
        check(!logText.contains(NSHomeDirectory()), "home folder path is not in the log")

        pb.releaseGlobally()
        textOnly.releaseGlobally()
        try? FileManager.default.removeItem(at: imageFile)
        log("selftest", ok ? "ALL PASSED" : "SOME CHECKS FAILED")
        ProbeLog.shared.flush()
        return ok
    }

    private static func makePNG(width: Int, height: Int) -> Data {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }
}
