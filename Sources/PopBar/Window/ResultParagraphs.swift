import Foundation

/// The result panel shows a single line break between two lines of prose as a
/// new paragraph, with paragraph spacing — not as one more line at ordinary line
/// spacing. In a model's reply (a translation that kept the original's
/// paragraphs, an answer written line by line) a single line break nearly always
/// means a new paragraph, and drawn as a plain line break it was hard to tell
/// from a line that had merely wrapped (2026-12-06).
///
/// Only the text drawn on screen changes; Copy and Replace still use the raw
/// result. Line breaks that Markdown needs as they are are kept: inside code
/// blocks, in lists, tables, quotes and headings, at indented lines, and at a
/// line that ends in an explicit hard break (two spaces or a backslash).
enum ResultParagraphs {

    /// `text` with every single line break between two lines of prose doubled,
    /// so Markdown reads the two lines as two paragraphs.
    static func splittingLines(_ text: String) -> String {
        // Swift reads "\r\n" as one character, so it would not split on "\n".
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var out = ""
        var inFence = false
        for (index, line) in lines.enumerated() {
            if index > 0 {
                out += "\n"
                let previous = lines[index - 1]
                if !inFence, isProse(previous), !endsInHardBreak(previous), isProse(line) {
                    out += "\n"
                }
            }
            out += line
            if isFence(line) { inFence.toggle() }
        }
        return out
    }

    /// A line of ordinary text: not blank, not indented, and not the start of a
    /// Markdown block that has its own line rules.
    static func isProse(_ line: String) -> Bool {
        guard let first = line.first, !first.isWhitespace else { return false }
        if "#>|<".contains(first) || isFence(line) { return false }
        let range = NSRange(line.startIndex..., in: line)
        return blockStart.firstMatch(in: line, range: range) == nil
    }

    private static func isFence(_ line: String) -> Bool {
        let trimmed = line.drop(while: { $0 == " " })
        return trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~")
    }

    private static func endsInHardBreak(_ line: String) -> Bool {
        line.hasSuffix("  ") || line.hasSuffix("\\")
    }

    /// A list item (`- `, `* `, `+ `, `1. `, `1) `), a thematic break (`---`,
    /// `***`, `___`), or a setext heading's underline (`===`).
    private static let blockStart = try! NSRegularExpression(
        pattern: #"^(?:[-*+](?:\s|$)|\d{1,9}[.)](?:\s|$)|(?:[-*_]\s*){3,}$|=+\s*$)"#)
}
