import CoreGraphics

/// The height the result panel gives its text: never less than it already was
/// while an answer is still coming in, the text's own height once it is complete.
///
/// Half-received Markdown is laid out as what it looks like so far — `###` is a
/// line of text until the heading's words arrive, a table's first row a
/// paragraph — so the text gets shorter for a moment again and again. The panel
/// follows the text at its bottom, and each of those moments pulled the whole
/// page down and pushed it back up (2026-12-30).
struct SteadyHeight: Equatable {
    /// The text's own height, as last measured.
    private(set) var natural: CGFloat = 0
    /// The least height the text is given; 0 when it is simply its own.
    private(set) var held: CGFloat = 0
    private var growing = false

    var height: CGFloat { max(natural, held) }

    /// More of the answer came in.
    mutating func grow() {
        growing = true
        held = max(held, natural)
    }

    /// The answer is complete, or a new one begins.
    mutating func settle() {
        growing = false
        held = 0
    }

    mutating func measured(_ height: CGFloat) {
        natural = height
        if growing { held = max(held, height) }
    }
}
