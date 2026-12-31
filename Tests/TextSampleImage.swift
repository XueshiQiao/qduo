import CoreGraphics
import CoreText
import Foundation

/// Draws text into an image for the recognition tests, so no screenshot of anybody's
/// content has to be stored in the repository.
enum TextSampleImage {

    struct Block {
        var text: String
        var frame: CGRect
        var isVertical = false
        var fontName = "PingFangSC-Regular"
        var fontSize: CGFloat = 24
    }

    /// `frame` uses CoreGraphics coordinates (y from the bottom).
    static func draw(_ blocks: [Block], size: CGSize = CGSize(width: 900, height: 520), isDark: Bool = false) -> CGImage {
        let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: isDark ? 0.12 : 1, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        for block in blocks { draw(block, in: context, isDark: isDark) }
        return context.makeImage()!
    }

    static func draw(_ text: String, isVertical: Bool = false, fontName: String = "PingFangSC-Regular",
                     fontSize: CGFloat = 24, isDark: Bool = false) -> CGImage {
        draw([Block(text: text, frame: CGRect(x: 40, y: 40, width: 820, height: 440), isVertical: isVertical,
                    fontName: fontName, fontSize: fontSize)], isDark: isDark)
    }

    private static func draw(_ block: Block, in context: CGContext, isDark: Bool) {
        var lineSpacing = block.fontSize * 0.6
        let paragraphStyle = withUnsafeBytes(of: &lineSpacing) { rawBytes in
            CTParagraphStyleCreate([CTParagraphStyleSetting(spec: .lineSpacingAdjustment,
                                                            valueSize: MemoryLayout<CGFloat>.size,
                                                            value: rawBytes.baseAddress!)], 1)
        }
        var attributes: [NSAttributedString.Key: Any] = [
            .init(kCTFontAttributeName as String): CTFontCreateWithName(block.fontName as CFString, block.fontSize, nil),
            .init(kCTForegroundColorAttributeName as String): CGColor(gray: isDark ? 0.92 : 0.05, alpha: 1),
            .init(kCTParagraphStyleAttributeName as String): paragraphStyle,
        ]
        if block.isVertical { attributes[.init(kCTVerticalFormsAttributeName as String)] = true }
        let framesetter = CTFramesetterCreateWithAttributedString(NSAttributedString(string: block.text, attributes: attributes))
        let options: CFDictionary? = block.isVertical
            ? [kCTFrameProgressionAttributeName: CTFrameProgression.rightToLeft.rawValue] as CFDictionary : nil
        CTFrameDraw(CTFramesetterCreateFrame(framesetter, CFRange(), CGPath(rect: block.frame, transform: nil), options), context)
    }
}

/// How far a recognized text is from the expected one.
enum TextErrorRate {

    /// Wrong, missing and extra characters divided by the expected length. Spaces and
    /// line breaks do not count.
    static func measure(expected: String, actual: String) -> Double {
        let left = Array(expected.filter { !$0.isWhitespace }), right = Array(actual.filter { !$0.isWhitespace })
        guard !left.isEmpty else { return right.isEmpty ? 0 : 1 }
        var previousRow = Array(0...right.count)
        for (leftIndex, leftCharacter) in left.enumerated() {
            var currentRow = [leftIndex + 1]
            for (rightIndex, rightCharacter) in right.enumerated() {
                currentRow.append(min(previousRow[rightIndex + 1] + 1, currentRow[rightIndex] + 1,
                                      previousRow[rightIndex] + (leftCharacter == rightCharacter ? 0 : 1)))
            }
            previousRow = currentRow
        }
        return Double(previousRow[right.count]) / Double(left.count)
    }
}
