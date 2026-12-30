import AppKit
import MarkdownUI
import SwiftUI

// Why this is a theme of our own on MarkdownUI and not another component
// (compared 2026-12-30 by drawing the same answer in each):
// - Textual, SwiftStreamingMarkdown and hairball need macOS 14 or 15; QDuo runs on 13.
// - Lakr233/MarkdownView draws every heading in one size and in the body colour.
// - LiYanan2004/MarkdownView brings four more packages, and its GitHub table and
//   its code blocks paint opaque white boxes over the glass.
// The cramped tables were ours: the old theme never styled a table.

/// The colours of a Markdown result. Each one has a light and a dark value and
/// follows the appearance the panel is drawn in, exactly as `Color.primary` does.
///
/// Colour marks what a part IS — a heading, a term, a note, a table's head — and
/// running text stays in ink, so a long answer still reads as text.
struct ResultPalette {
    var heading1: Color
    var heading2: Color
    var heading3: Color
    /// The bar in front of a second-level heading, top to bottom.
    var headingBar: [Color]
    var strong: Color
    var link: Color
    var marker: Color
    var code: Color
    var codeFill: Color
    var quoteBar: Color
    var quoteFill: Color
    var tableHead: Color
    var tableHeadFill: Color
    var tableStripe: Color
    var line: Color
    var codeKeyword: Color
    var codeString: Color
    var codeNumber: Color
    var codeType: Color
    var codeComment: Color

    /// The app icon's blue and cyan, with a warm tone for terms in code.
    static let brand = ResultPalette(
        heading1: .result(light: 0x1E3A8A, dark: 0xBFDBFE),
        heading2: .result(light: 0x1D4ED8, dark: 0x93C5FD),
        heading3: .result(light: 0x0E7490, dark: 0x67E8F9),
        headingBar: [.result(light: 0x2563EB, dark: 0x60A5FA), .result(light: 0x06B6D4, dark: 0x22D3EE)],
        strong: .result(light: 0x1E3A5F, dark: 0xE0F2FE),
        link: .result(light: 0x2563EB, dark: 0x7DB7FF),
        marker: .result(light: 0x06A0BD, dark: 0x22D3EE),
        code: .result(light: 0xBE185D, dark: 0xF9A8D4),
        codeFill: .result(light: 0xBE185D, dark: 0xF472B6, opacity: 0.09),
        quoteBar: .result(light: 0xF59E0B, dark: 0xFBBF24),
        quoteFill: .result(light: 0xF59E0B, dark: 0xFBBF24, opacity: 0.10),
        tableHead: .result(light: 0x1D4ED8, dark: 0xBFDBFE),
        tableHeadFill: .result(light: 0x2563EB, dark: 0x60A5FA, opacity: 0.13),
        tableStripe: .result(light: 0x2563EB, dark: 0x60A5FA, opacity: 0.045),
        line: .result(light: 0x1E3A8A, dark: 0xBFDBFE, opacity: 0.18),
        codeKeyword: .result(light: 0x7C3AED, dark: 0xC4B5FD),
        codeString: .result(light: 0x15803D, dark: 0x86EFAC),
        codeNumber: .result(light: 0xC2410C, dark: 0xFDBA74),
        codeType: .result(light: 0x0E7490, dark: 0x67E8F9),
        codeComment: .result(light: 0x64748B, dark: 0x94A3B8))
}

/// Colours the code blocks of a result (see `CodeTokens`).
struct ResultCodeHighlighter: CodeSyntaxHighlighter {
    var palette: ResultPalette = .brand

    func highlightCode(_ code: String, language: String?) -> Text {
        // One attributed text: thousands of `Text`s added together overflow the stack.
        var out = AttributedString()
        for token in CodeTokens.split(code, language: language) {
            var run = AttributedString(token.text)
            run.foregroundColor = color(token.kind)
            out += run
        }
        return Text(out)
    }

    private func color(_ kind: CodeTokens.Kind) -> Color? {
        switch kind {
        case .plain: return nil
        case .comment: return palette.codeComment
        case .string: return palette.codeString
        case .number: return palette.codeNumber
        case .keyword: return palette.codeKeyword
        case .type: return palette.codeType
        }
    }
}

extension Color {
    /// A colour given as 0xRRGGBB for each appearance.
    fileprivate static func result(light: UInt32, dark: UInt32, opacity: Double = 1) -> Color {
        func color(_ hex: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: opacity)
        }
        return Color(nsColor: NSColor(name: nil) { appearance in
            color(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
        })
    }
}

extension Theme {
    /// The result panel's Markdown. Sizes and gaps are fractions of `baseSize`
    /// (the user's result font size, issue #14), so everything scales together.
    ///
    /// A gap above a heading is clearly larger than the gap below it, so a heading
    /// belongs to the text it introduces; tables, quotes and code blocks keep the
    /// same distance from their neighbours on both sides.
    static func result(baseSize: CGFloat, palette: ResultPalette = .brand) -> Theme {
        Theme()
        .text {
            FontSize(baseSize)
            ForegroundColor(Color.primary.opacity(ResultTextStyle.inkOpacity))
        }
        .code {
            FontFamilyVariant(.monospaced)
            FontSize(.em(0.9))
            ForegroundColor(palette.code)
            BackgroundColor(palette.codeFill)
        }
        .strong {
            FontWeight(.semibold)
            ForegroundColor(palette.strong)
        }
        .emphasis {
            FontStyle(.italic)
        }
        .link {
            ForegroundColor(palette.link)
            UnderlineStyle(.single)
        }
        .paragraph { configuration in
            configuration.label
                .fixedSize(horizontal: false, vertical: true)
                .relativeLineSpacing(.em(ResultTextStyle.lineSpacingEm))
                .markdownMargin(top: .zero, bottom: .em(ResultTextStyle.paragraphSpacingEm))
        }
        .heading1 { configuration in
            configuration.label
                .fixedSize(horizontal: false, vertical: true)
                .markdownMargin(top: .em(0.9), bottom: .em(0.5))
                .markdownTextStyle {
                    FontWeight(.bold)
                    FontSize(.em(1.5))
                    ForegroundColor(palette.heading1)
                }
        }
        .heading2 { configuration in
            configuration.label
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, baseSize * 0.7)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(LinearGradient(colors: palette.headingBar, startPoint: .top, endPoint: .bottom))
                        .frame(width: baseSize * 0.25)
                        .padding(.vertical, baseSize * 0.1)
                }
                .markdownMargin(top: .em(1.0), bottom: .em(0.5))
                .markdownTextStyle {
                    FontWeight(.bold)
                    FontSize(.em(1.22))
                    ForegroundColor(palette.heading2)
                }
        }
        .heading3 { configuration in
            smallHeading(configuration, size: 1.08, color: palette.heading3)
        }
        .heading4 { configuration in
            smallHeading(configuration, size: 1, color: palette.heading3)
        }
        .heading5 { configuration in
            smallHeading(configuration, size: 1, color: palette.heading3)
        }
        .heading6 { configuration in
            smallHeading(configuration, size: 1, color: palette.heading3)
        }
        .listItem { configuration in
            configuration.label
                .markdownMargin(top: .em(ResultTextStyle.listItemSpacingEm))
        }
        .bulletedListMarker { configuration in
            // Filled at the first level, a ring below it.
            ZStack {
                if configuration.listLevel > 1 {
                    Circle().strokeBorder(palette.marker, lineWidth: 1)
                } else {
                    Circle().fill(palette.marker)
                }
            }
            .frame(width: baseSize * 0.36, height: baseSize * 0.36)
            .frame(minWidth: baseSize * 1.2, minHeight: baseSize * 1.2, alignment: .center)
        }
        .numberedListMarker { configuration in
            Text("\(configuration.itemNumber).")
                .monospacedDigit()
                .fontWeight(.semibold)
                .foregroundColor(palette.marker)
                .frame(minWidth: baseSize * 1.5, alignment: .trailing)
        }
        .blockquote { configuration in
            configuration.label
                .markdownTextStyle { FontSize(.em(0.95)) }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, baseSize * 0.6)
                .padding(.leading, baseSize * 0.95)
                .padding(.trailing, baseSize * 0.75)
                .background(palette.quoteFill)
                .overlay(alignment: .leading) { palette.quoteBar.frame(width: 3) }
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .markdownMargin(top: .em(0.75), bottom: .em(0.85))
        }
        .codeBlock { configuration in
            ScrollView(.horizontal, showsIndicators: false) {
                configuration.label
                    .fixedSize(horizontal: false, vertical: true)
                    .relativeLineSpacing(.em(0.2))
                    .markdownTextStyle {
                        FontFamilyVariant(.monospaced)
                        FontSize(.em(0.88))
                    }
                    .padding(.vertical, baseSize * 0.7)
                    .padding(.horizontal, baseSize * 0.85)
            }
            .background(Color.primary.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.line, lineWidth: 0.75))
            .markdownMargin(top: .em(0.75), bottom: .em(0.85))
        }
        .table { configuration in
            configuration.label
                .fixedSize(horizontal: false, vertical: true)
                // Lines both ways: the grid leaves a gap as wide as the line
                // between cells, which shows as a pale crack where no line is drawn.
                .markdownTableBorderStyle(.init(.insideBorders, color: palette.line, width: 0.75))
                .markdownTableBackgroundStyle(
                    .alternatingRows(Color.clear, palette.tableStripe, header: palette.tableHeadFill))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.line, lineWidth: 0.75))
                .markdownMargin(top: .em(0.75), bottom: .em(0.95))
        }
        .tableCell { configuration in
            configuration.label
                .markdownTextStyle {
                    if configuration.row == 0 {
                        FontWeight(.semibold)
                        ForegroundColor(palette.tableHead)
                    }
                    FontSize(.em(0.95))
                }
                .fixedSize(horizontal: false, vertical: true)
                .relativeLineSpacing(.em(0.15))
                .padding(.vertical, baseSize * 0.45)
                .padding(.horizontal, baseSize * 0.8)
                // Fill the row: the lines are drawn along the cells, and stopped
                // short of the table's edge in a row taller than its text.
                .frame(maxHeight: .infinity)
        }
        .thematicBreak {
            palette.line
                .frame(height: 0.75)
                .markdownMargin(top: .em(1.0), bottom: .em(1.0))
        }
    }

    private static func smallHeading(_ configuration: BlockConfiguration, size: Double, color: Color) -> some View {
        configuration.label
            .fixedSize(horizontal: false, vertical: true)
            .markdownMargin(top: .em(0.85), bottom: .em(0.4))
            .markdownTextStyle {
                FontWeight(.semibold)
                FontSize(.em(size))
                ForegroundColor(color)
            }
    }
}
