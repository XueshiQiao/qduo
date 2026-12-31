import CoreGraphics
import Foundation
import VisionKit

/// Reads text with `ImageAnalyzer`, the system's Live Text. Preview uses the same thing:
/// its binary imports `VKCImageAnalyzer` from VisionKitCore, and the public
/// `ImageAnalyzer` is a wrapper around that class (checked on macOS 27.0.1).
///
/// Why this and not only `VisionTextReader`: `VNRecognizeTextRequest` cannot read
/// vertical text (90%+ of the characters wrong or missing, against 0–17% here), and on
/// horizontal text the two are equally good. Numbers in docs/research-ocr-engines.md.
///
/// It returns only a string, without positions, so its order and line breaks cannot be
/// corrected here:
/// - a paragraph that wraps over several lines comes back as one line;
/// - every cell of a table comes back on its own line;
/// - vertical columns next to horizontal text sometimes come back in the wrong order.
///
/// Do not block the main thread while waiting for it: in a test program whose main
/// thread was blocked, it never answered.
enum LiveTextReader {

    struct NotSupported: Error {}

    static func read(_ image: CGImage) async throws -> String {
        guard ImageAnalyzer.isSupported else { throw NotSupported() }
        let configuration = ImageAnalyzer.Configuration([.text])
        return try await ImageAnalyzer().analyze(image, orientation: .up, configuration: configuration).transcript
    }
}
