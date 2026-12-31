import CoreGraphics
import Foundation
import Vision

/// Reads text with Vision's `VNRecognizeTextRequest`. Since Live Text became the first
/// choice (`LiveTextReader`), this is the fallback. It cannot read vertical text.
enum VisionTextReader {

    /// One synchronous pass; call it off the main thread. "" when nothing was found.
    static func read(_ image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        let pieces = (request.results ?? []).map {
            TextReadingOrder.Piece(text: $0.topCandidates(1).first?.string ?? "", box: $0.boundingBox)
        }
        return TextReadingOrder.join(pieces).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Puts the pieces of text Vision found into natural reading order.
enum TextReadingOrder {

    /// `box` is Vision's normalized box: y is measured from the BOTTOM (0 at the bottom,
    /// 1 at the top), so "top first" means DESCENDING `maxY`.
    struct Piece {
        let text: String
        let box: CGRect
    }

    /// How close the tops of two pieces must be to count as the same line (a fraction of
    /// the image height).
    static let sameLineTolerance: CGFloat = 0.02

    /// Top→bottom, then left→right within a line. Pieces on one visual line are joined
    /// with a space, lines with a newline.
    static func join(_ pieces: [Piece]) -> String {
        var lines: [[Piece]] = []
        var lineTop: CGFloat = 0
        for piece in pieces.sorted(by: { $0.box.maxY > $1.box.maxY }) {
            if lines.isEmpty || abs(piece.box.maxY - lineTop) > sameLineTolerance {
                lines.append([])
                lineTop = piece.box.maxY
            }
            lines[lines.count - 1].append(piece)
        }
        return lines
            .map { line in
                line.sorted { $0.box.minX < $1.box.minX }.map(\.text).filter { !$0.isEmpty }.joined(separator: " ")
            }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}
