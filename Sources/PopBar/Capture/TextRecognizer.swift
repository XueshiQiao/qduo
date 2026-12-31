import Foundation
import CoreGraphics
import CoreText

/// Reads the text in an image, off the main thread: Live Text first (`LiveTextReader`,
/// what Preview uses; it can read vertical text), then Vision (`VisionTextReader`) when
/// Live Text fails, takes too long or finds nothing. `RecognitionChain` makes that choice.
///
/// Vision here means the old `VNRecognizeTextRequest`, not the new `RecognizeTextRequest`
/// (macOS 15+). The new one does not shorten the first-use compile described at
/// `warmUp()`: on a fresh process it took 23.7–23.9 s with auto-detect (3 runs) and
/// 12.3 s with a language list (1 run), the same as the old one. QDuo still supports
/// macOS 13 and 14, where the new request does not exist, so using it would mean
/// keeping two code paths for no gain.
enum TextRecognizer {

    private static let log = FileLog("PopBar.OCR")

    /// One queue for Vision's warm-up and every Vision recognition, so one that is needed
    /// while the warm-up is still running waits for it instead of starting a second
    /// compilation next to it. Live Text does not use this queue and never waits for it.
    private static let queue = DispatchQueue(label: "me.xueshi.qduo.ocr", qos: .userInitiated)

    /// How long Live Text may take before Vision is asked instead. It normally answers
    /// in 0.05–0.5 s.
    private static let liveTextTimeout: TimeInterval = 10

    /// Calls `completion` on the MAIN thread with the recognized text ("\n" between
    /// lines), or "" if there is none.
    static func recognize(_ image: CGImage, completion: @escaping (String) -> Void) {
        let start = Date()
        RecognitionChain.recognize(
            timeout: liveTextTimeout,
            liveText: { try await LiveTextReader.read(image) },
            vision: { recognizeWithVision(image, completion: $0) },
            note: { outcome in
                let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)
                let size = "\(image.width)x\(image.height) px"
                switch outcome {
                case .text(let text): log.info("Live Text \(size) -> \(text.count) chars in \(elapsedMs)ms")
                case .empty: log.info("Live Text \(size) found no text in \(elapsedMs)ms — asking Vision")
                case .failed(let reason): log.warn("Live Text \(size) failed after \(elapsedMs)ms: \(reason) — asking Vision")
                case .timedOut: log.warn("Live Text \(size) gave no answer in \(elapsedMs)ms — asking Vision")
                }
            },
            completion: completion)
    }

    /// The Vision half of `recognize`. Calls `completion` on `queue`.
    private static func recognizeWithVision(_ image: CGImage, completion: @escaping (String) -> Void) {
        let width = image.width
        let height = image.height
        let queued = Date()

        queue.async {
            let start = Date()
            #if DEBUG
            let watch = OCRStallWatch.start(kind: "user")
            #endif

            // An empty result is not always "no text in the image": in a 24 h run, one
            // recognition of an image that had text returned nothing in 8 ms. So an empty
            // result (or a thrown error) is tried exactly once more before giving up.
            let first = recognizeOnce(image)
            let firstMs = Int(Date().timeIntervalSince(start) * 1000)
            var retry: Pass?
            var repair: OCRWarmHelper.Result?
            if first.text.isEmpty {
                // On macOS 27, a process whose compile cache was deleted keeps failing with
                // an e5rt error until a fresh process recompiles (see `OCRWarmHelper`), so
                // retrying in this process alone would fail the same way.
                if first.error?.contains("e5rt") == true {
                    log.warn("OCR failed after \(firstMs)ms with an e5rt error — repairing from a fresh process, then trying once more")
                    let result = OCRWarmHelper.repair()
                    let outcome = result.timedOut ? "timed out" : "exit code \(result.exitCode.map(String.init) ?? "none")"
                    log.info("OCR repair from a fresh process took \(result.durationMs)ms (\(outcome)\(result.launchError.map { ", launch failed: \($0)" } ?? ""))")
                    repair = result
                } else {
                    log.warn("OCR came back empty after \(firstMs)ms — trying once more")
                }
                retry = recognizeOnce(image)
            }
            let text = retry?.text ?? first.text
            #if DEBUG
            watch.finish()
            #endif

            let waitMs = Int(start.timeIntervalSince(queued) * 1000)
            let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)
            log.info("OCR \(width)x\(height) px -> \(text.count) chars in \(elapsedMs)ms (waited \(waitMs)ms in the queue)")
            #if DEBUG
            OCRCacheMonitor.shared.recordUserRecognition(.init(
                width: width, height: height, chars: text.count, waitMs: waitMs, recognizeMs: elapsedMs,
                firstMs: firstMs, firstEmpty: first.text.isEmpty, firstError: first.error,
                retryMs: retry.map { $0.ms }, retryEmpty: retry.map { $0.text.isEmpty }, retryError: retry?.error,
                repair: repair?.json))
            if repair != nil {
                DispatchQueue.main.async { OCRCacheMonitor.shared.requestRound(trigger: "userFailure") }
            }
            #endif

            completion(text)
        }
    }

    /// One recognition pass: the text ("" if Vision threw or found nothing), how long it
    /// took, and the error Vision threw, if any.
    struct Pass {
        let text: String
        let ms: Int
        let error: String?
    }

    /// `recognizeOnce`, and if that gives nothing, exactly one more time. Runs on `queue`.
    private static func recognizeWithRetry(_ image: CGImage) -> String {
        let first = recognizeOnce(image)
        guard first.text.isEmpty else { return first.text }
        log.warn("OCR came back empty after \(first.ms)ms — trying once more")
        return recognizeOnce(image).text
    }

    /// One Vision pass over `image`. The text is "" if Vision threw or found nothing
    /// (text that is only spaces counts as nothing).
    private static func recognizeOnce(_ image: CGImage) -> Pass {
        let start = Date()
        func ms() -> Int { Int(Date().timeIntervalSince(start) * 1000) }
        do {
            let text = try VisionTextReader.read(image)
            return Pass(text: text, ms: ms(), error: nil)
        } catch {
            log.warn("OCR request failed: \(error)")
            return Pass(text: "", ms: ms(), error: String(describing: error))
        }
    }

    /// Recognize the built-in probe image right here, synchronously, without the queue.
    /// Only for the `--ocr-warm-helper` child process, which has nothing else to do.
    static func recognizeProbeNow() -> Pass {
        guard let image = warmUpImage() else { return Pass(text: "", ms: 0, error: "could not draw the probe image") }
        return recognizeOnce(image)
    }

    #if DEBUG
    /// What one probe of the built-in image measured (see `OCRCacheMonitor`, Debug only).
    struct ProbeRun {
        /// Time spent waiting in `queue` behind other recognitions, and the recognition itself.
        let waitMs: Int
        let recognizeMs: Int
        let text: String
        let error: String?
    }

    /// Recognize the built-in warm-up image once, with exactly the settings real
    /// captures use, on the same queue (so a capture made meanwhile waits for it, and
    /// the probe waits for a capture). No retry: the experiment wants the first answer.
    /// Calls `completion` on the main thread.
    static func probe(label: String, completion: @escaping (ProbeRun) -> Void) {
        let queued = Date()
        queue.async {
            let start = Date()
            guard let image = warmUpImage() else {
                DispatchQueue.main.async {
                    completion(ProbeRun(waitMs: 0, recognizeMs: 0, text: "", error: "could not draw the probe image"))
                }
                return
            }
            let watch = OCRStallWatch.start(kind: label)
            let pass = recognizeOnce(image)
            watch.finish()
            let run = ProbeRun(waitMs: Int(start.timeIntervalSince(queued) * 1000), recognizeMs: pass.ms,
                               text: pass.text, error: pass.error)
            DispatchQueue.main.async { completion(run) }
        }
    }
    #endif

    private static var warmedUp = false

    /// The first time a newly built or newly installed copy of the app runs Vision text
    /// recognition, macOS compiles the recognizer's networks for the Neural Engine
    /// (ANECompilerService). Measured here on freshly compiled test programs: the whole
    /// cost is about 24 s, and it is paid in different shapes. Starting with real
    /// screenshots (4 of 4 programs), the first recognition took 12–14 s and the second
    /// another 12–13 s. Starting with the generated image below (5 of 5 programs), the
    /// first recognition took 23–27 s and every later one, real screenshots included,
    /// took 75–150 ms. Why it splits in two for real screenshots is not known. So run
    /// that one generated image in the background as soon as Screenshot Text is on,
    /// with the same settings as `recognizeWithVision`, to pay the whole cost before
    /// Vision is first needed. A capture that needs Vision while this is still running
    /// waits for it, which is why the caller shows a "recognizing…" hint. Live Text has no
    /// such cost (0.27 s in a program that had never run); it is only asked once here so
    /// the log shows whether it works on this Mac.
    /// Not yet seen cold inside the app itself: the Xcode-signed Debug build was always
    /// already warm when this ran (90–105 ms).
    /// Main thread only; does nothing after the first call.
    ///
    /// When the compile-cache experiment runs (Debug builds launched with
    /// `--ocr-cache-monitor`, see docs/ocr-cache-monitor-plan.md), its rounds do this job
    /// instead: the first round IS the warm-up.
    static func warmUp() {
        #if DEBUG
        if OCRCacheMonitor.isEnabled {
            OCRCacheMonitor.shared.start()
            return
        }
        #endif
        guard !warmedUp else { return }
        warmedUp = true
        Task.detached(priority: .utility) {
            let start = Date()
            guard let image = warmUpImage() else { return }
            do {
                let text = try await LiveTextReader.read(image)
                log.info("Live Text warm-up: \(text.count) chars in \(Int(Date().timeIntervalSince(start) * 1000))ms")
            } catch {
                log.warn("Live Text warm-up failed: \(error)")
            }
        }
        queue.async {
            let start = Date()
            guard let image = warmUpImage() else { return }
            _ = recognizeWithRetry(image)
            log.info("OCR warm-up finished in \(Int(Date().timeIntervalSince(start) * 1000))ms")
        }
    }

    /// A white image with two lines of black text (Chinese, then Latin — see
    /// `OCRCacheModel.probeLines` for why they are not on one line), so the warm-up runs
    /// the whole recognition path rather than being skipped for an empty image.
    static func warmUpImage() -> CGImage? {
        let lines = OCRCacheModel.probeLines
        let fontSize: CGFloat = 32
        let size = CGSize(width: 480, height: CGFloat(lines.count) * fontSize * 1.6 + 30)
        guard let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: size))
        for (i, text) in lines.enumerated() {
            let line = CTLineCreateWithAttributedString(NSAttributedString(
                string: text,
                attributes: [.font: CTFontCreateWithName("PingFang SC" as CFString, fontSize, nil),
                             .foregroundColor: CGColor(gray: 0, alpha: 1)]))
            ctx.textPosition = CGPoint(x: 10, y: size.height - CGFloat(i + 1) * fontSize * 1.6)
            CTLineDraw(line, ctx)
        }
        return ctx.makeImage()
    }
}
