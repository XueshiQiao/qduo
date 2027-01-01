import AppKit
import CoreImage.CIFilterBuiltins

/// A web address as a picture a phone can read. Made on this Mac.
enum QRCode {
    /// Off the main thread. Nil: too long for a code (about 2,300 bytes).
    static func image(of text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let code = filter.outputImage, !code.extent.isEmpty else { return nil }
        // Whole pixels per square, so that the edges stay sharp, and the white
        // margin readers need, which a dark panel does not give.
        let scale = max((720 / code.extent.width).rounded(.down), 4), margin = scale * 3
        let large = code.transformed(by: CGAffineTransform(scaleX: scale, y: scale)).transformed(by: CGAffineTransform(translationX: margin, y: margin))
        let size = CGRect(x: 0, y: 0, width: code.extent.width * scale + margin * 2, height: code.extent.height * scale + margin * 2)
        guard let drawn = CIContext().createCGImage(large.composited(over: CIImage(color: .white).cropped(to: size)), from: size) else { return nil }
        return NSImage(cgImage: drawn, size: NSSize(width: size.width / 3, height: size.height / 3))
    }
}
