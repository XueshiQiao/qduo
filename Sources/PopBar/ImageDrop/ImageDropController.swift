import AppKit

/// Runs the image-drop experiment (see `ImageDropSetting`): watches for image
/// drags, shows the drop circle, reads the dropped image, recognises its text
/// and opens the popup with that text.
///
/// ```
/// runs only while: the experiment is switched on
///                  AND the popup is not paused
///                  AND QDuo's input monitor is running (Accessibility granted)
/// an image drag starts → the circle appears beside the pointer
/// the drag ends anywhere else → the circle goes
/// the image is dropped on the circle → checkmark; then, in the background:
///     read the best image out of the drop: a file the app handed over >
///         the image's bytes > a file promise
///     recognise its text (the same recognizer as the screenshot OCR)
///     if there is text: the circle goes and the usual popup opens where the
///         circle was, with that text — every action works on it, as on a
///         screenshot OCR
///     else if no text: the circle goes, "No text recognized" is shown there
///     else (no readable image): the circle goes, "Could not read the image"
/// ```
///
/// A dedicated popup for images is still being designed; until then a dropped
/// image means its text. Nothing is written to the clipboard.
final class ImageDropController {

    private static let log = FileLog("PopBar.ImageDrop")

    private let watcher = DragSessionWatcher()
    private let circle = ImageDropCircle()
    private let windows: PopBarWindowManager
    private let actionStore: ActionStore
    private let shouldRun: () -> Bool
    private var defaultsObserver: NSObjectProtocol?

    /// Bumped per drop, and when the feature stops, so a slow read or
    /// recognition of an earlier drop cannot open a popup after a newer drop
    /// (or after the feature was switched off). Main thread.
    private var generation = 0
    /// The "Recognizing…" label of the drop being worked on.
    private var progressHint: RegionProgressHint?

    private static let promiseQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "qduo.imagedrop.promises"
        return q
    }()
    private let readQueue = DispatchQueue(label: "qduo.imagedrop.read")

    /// One drop, as captured inside the drop callback.
    private struct Drop {
        let generation: Int
        let at: Date
        /// Where the circle was: the popup opens here.
        let anchor: CGPoint
        /// The app the image was dragged from (still frontmost: the circle never
        /// takes the focus).
        let origin: HistoryOrigin
        /// Debug check: log what would be shown instead of showing it.
        var dryRun = false
    }

    /// - Parameter shouldRun: whether the popup machinery is live (not paused,
    ///   monitor running). Read on the main thread; must be cheap.
    init(windows: PopBarWindowManager, actionStore: ActionStore, shouldRun: @escaping () -> Bool) {
        self.windows = windows
        self.actionStore = actionStore
        self.shouldRun = shouldRun
        watcher.onImageDrag = { [weak self] gesture in
            self?.circle.show(near: NSEvent.mouseLocation, gesture: gesture)
        }
        watcher.onGestureEnded = { [weak self] gesture in self?.circle.gestureEnded(gesture) }
        circle.onDrop = { [weak self] pb, promises in self?.received(pb, promises: promises) }
        // The Debug switch, or `defaults write` on a release build, applies at once.
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.reconcile() }
    }

    deinit {
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
    }

    /// Start or stop to match the switch and the popup's state. Main thread.
    func reconcile() {
        let want = ImageDropSetting.isEnabled && shouldRun()
        if want, !watcher.isRunning {
            Self.log.info("image drop on (switch \(ImageDropSetting.isEnabled), popup live)")
            watcher.start()
            // The first recognition after an install or update can take 10+
            // seconds; get it out of the way before the first drop.
            TextRecognizer.warmUp()
        } else if !want, watcher.isRunning {
            Self.log.info("image drop off (switch \(ImageDropSetting.isEnabled), popup live \(self.shouldRun()))")
            watcher.stop()
            circle.hide()
            generation &+= 1
            progressHint?.dismiss()
            progressHint = nil
        }
    }

    // MARK: - Drop

    /// Inside AppKit's drop callback (main thread).
    private func received(_ pb: NSPasteboard, promises: [NSFilePromiseReceiver]) {
        generation &+= 1
        progressHint?.dismiss()
        progressHint = nil
        let drop = Drop(generation: generation, at: Date(), anchor: circle.centre,
                        origin: HistoryOrigin(trigger: .ocr, app: NSWorkspace.shared.frontmostApplication))
        // A promise has to be asked for while the drop is still being handled.
        // The circle only passes promises when the drop has no file and no image
        // bytes. It is asked for last: in the probe this call raised an exception
        // for Chrome's promise, and nothing after it in this callback ran.
        defer { if let promise = promises.first { receive(promise, drop) } }
        guard promises.isEmpty else { return }
        Self.log.info("drop #\(drop.generation) on the circle from \(drop.origin.appBundleID ?? "?") — reading it in the background")
        readQueue.async { [self] in
            // Development: everything the drop handed over, into the log and to disk.
            ImageDropDump.dump(pb, label: "drop\(drop.generation)")
            if let image = DroppedImageReader.read(pb, note: { Self.log.info("drop #\(drop.generation) read: \($0)") }) {
                recognize(image, drop)
            } else {
                Self.log.info("drop #\(drop.generation) held no readable image — \(DroppedImageReader.diagnose(pb))")
                fail(drop)
            }
        }
    }

    /// Asks the app to write its promised file into the temporary folder (which
    /// always exists, so nothing is created on the main thread). The app writes
    /// in the background and the answer arrives on `promiseQueue`.
    private func receive(_ promise: NSFilePromiseReceiver, _ drop: Drop) {
        Self.log.info("drop offers only a promised file (\(promise.fileTypes.joined(separator: ","))) — asking the app to write it")
        promise.receivePromisedFiles(atDestination: FileManager.default.temporaryDirectory, options: [:],
                                     operationQueue: Self.promiseQueue) { [self] url, error in
            if let error {
                Self.log.warn("promised file failed after \(Self.ms(since: drop.at)): \(error.localizedDescription)")
                fail(drop)
            } else if let image = DroppedImageReader.fromFile(url, source: .promise) {
                recognize(image, drop)
            } else {
                Self.log.info("promised file arrived but is not an image ImageIO can read")
                fail(drop)
            }
        }
    }

    /// Off the main thread: decode, then hand the pixels to the recognizer.
    private func recognize(_ image: DroppedImage, _ drop: Drop) {
        Self.log.info("drop #\(drop.generation) image ready \(Self.ms(since: drop.at)) after the drop: \(image.summary)")
        let decodeStart = Date()
        guard let cgImage = image.cgImage() else {
            Self.log.warn("drop #\(drop.generation) image did not decode to pixels")
            fail(drop)
            return
        }
        Self.log.info("drop #\(drop.generation) decoded to \(cgImage.width)x\(cgImage.height)px in \(Self.ms(since: decodeStart)) — recognizing text")
        DispatchQueue.main.async { [self] in
            guard drop.dryRun || drop.generation == generation else { return }
            let progress = RegionProgressHint(L("popbar.ocr.recognizing"), atGlobalCocoa: drop.anchor, delay: 0.4)
            progressHint = progress
            // Calls back on the main thread.
            TextRecognizer.recognize(cgImage) { [weak self] text in
                progress.dismiss()
                guard let self else { return }
                if self.progressHint === progress { self.progressHint = nil }
                guard drop.dryRun || drop.generation == self.generation else {
                    Self.log.info("drop #\(drop.generation): discarding its text, a newer drop (#\(self.generation)) took over")
                    return
                }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if drop.dryRun {
                    Self.log.info("dry run: recognized \(trimmed.count) chars \(Self.ms(since: drop.at)) after the drop — \(trimmed.isEmpty ? "would show the no-text toast" : "would open the popup")")
                    return
                }
                self.circle.hide()
                guard !trimmed.isEmpty else {
                    Self.log.info("drop #\(drop.generation): no text in the image (\(Self.ms(since: drop.at)) after the drop) → \"no text\" toast")
                    RegionToast.show(L("popbar.ocr.noText"), atGlobalCocoa: drop.anchor)
                    return
                }
                Self.log.info("drop #\(drop.generation): recognized \(trimmed.count) chars, \(trimmed.split(whereSeparator: \.isNewline).count) lines, \(Self.ms(since: drop.at)) after the drop → popup at (\(Int(drop.anchor.x)),\(Int(drop.anchor.y)))")
                self.windows.showTransient(text: trimmed, url: nil, source: .ocr, anchor: drop.anchor,
                                           actions: self.actionStore.actions, origin: drop.origin)
            }
        }
    }

    /// Any thread: the drop gave no image QDuo could use.
    private func fail(_ drop: Drop) {
        DispatchQueue.main.async { [self] in
            guard drop.dryRun || drop.generation == generation else { return }
            if drop.dryRun {
                Self.log.info("dry run: no usable image — would show the could-not-read toast")
                return
            }
            Self.log.info("drop #\(drop.generation): no usable image \(Self.ms(since: drop.at)) after the drop → \"could not read\" toast")
            circle.hide()
            RegionToast.show(L("imageDrop.noImage"), atGlobalCocoa: drop.anchor)
        }
    }

    #if DEBUG
    /// Debug builds: run a dropped file through everything after the drop —
    /// read, decode, recognise — and log the outcome without showing anything.
    /// Launch argument `--image-drop-check <path>` (see `AppState`), so the
    /// pipeline can be checked without anyone dragging.
    func debugCheck(file url: URL) {
        let drop = dryRunDrop()
        Self.log.info("dry run: checking a dropped file")
        readQueue.async { [self] in
            if let image = DroppedImageReader.fromFile(url, source: .file) {
                recognize(image, drop)
            } else {
                Self.log.info("dry run: file unreadable — \(DroppedImageReader.whyUnreadable(url))")
                fail(drop)
            }
        }
    }

    /// Debug builds: read a named pasteboard exactly as a drop is read
    /// (`--image-drop-check-pasteboard <name>`): another process puts file URLs
    /// or image bytes there, as a dragging app would.
    func debugCheck(pasteboard name: String) {
        let drop = dryRunDrop()
        let pb = NSPasteboard(name: .init(name))
        Self.log.info("dry run: checking a pasteboard")
        readQueue.async { [self] in
            ImageDropDump.dump(pb, label: "dryrun")
            if let image = DroppedImageReader.read(pb) {
                recognize(image, drop)
            } else {
                Self.log.info("dry run: no readable image — \(DroppedImageReader.diagnose(pb))")
                fail(drop)
            }
        }
    }

    private func dryRunDrop() -> Drop {
        var drop = Drop(generation: generation, at: Date(), anchor: .zero, origin: HistoryOrigin(trigger: .ocr, app: nil))
        drop.dryRun = true
        return drop
    }
    #endif

    private static func ms(since date: Date) -> String { "\(Int(Date().timeIntervalSince(date) * 1000))ms" }
}
