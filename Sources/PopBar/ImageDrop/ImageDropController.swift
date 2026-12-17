import AppKit

/// Runs the image-drop experiment (see `ImageDropSetting`): watches for image
/// drags, shows the drop circle, and reads the dropped image.
///
/// ```
/// runs only while: the experiment is switched on
///                  AND the popup is not paused
///                  AND QDuo's input monitor is running (Accessibility granted)
/// an image drag starts → the circle appears beside the pointer
/// the image is dropped on the circle → checkmark for 2s, then the circle goes;
///     in the background the best image is read out of the drop: a file the
///     app handed over > the image's bytes > a file promise
/// the drag ends anywhere else → the circle goes
/// ```
///
/// What QDuo does with the image is not decided yet; for now it is logged
/// (source, format, pixel size, size in bytes — never a path) and dropped.
final class ImageDropController {

    private static let log = FileLog("PopBar.ImageDrop")

    private let watcher = DragSessionWatcher()
    private let circle = ImageDropCircle()
    private let shouldRun: () -> Bool
    private var defaultsObserver: NSObjectProtocol?

    private static let promiseQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "qduo.imagedrop.promises"
        return q
    }()
    private let readQueue = DispatchQueue(label: "qduo.imagedrop.read")

    /// - Parameter shouldRun: whether the popup machinery is live (not paused,
    ///   monitor running). Read on the main thread; must be cheap.
    init(shouldRun: @escaping () -> Bool) {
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
            watcher.start()
        } else if !want, watcher.isRunning {
            watcher.stop()
            circle.hide()
        }
    }

    // MARK: - Drop

    /// Inside AppKit's drop callback (main thread).
    private func received(_ pb: NSPasteboard, promises: [NSFilePromiseReceiver]) {
        let droppedAt = Date()
        // A promise has to be asked for while the drop is still being handled.
        // The circle only passes promises when the drop has no file and no image
        // bytes. It is asked for last: in the probe this call raised an exception
        // for Chrome's promise, and nothing after it in this callback ran.
        defer { if let promise = promises.first { receive(promise, droppedAt: droppedAt) } }
        guard promises.isEmpty else { return }
        readQueue.async { [self] in
            if let image = DroppedImageReader.read(pb) {
                deliver(image, after: droppedAt)
            } else {
                Self.log.info("drop held no readable image (\((pb.types ?? []).count) types)")
            }
        }
    }

    /// Asks the app to write its promised file into the temporary folder (which
    /// always exists, so nothing is created on the main thread). The app writes
    /// in the background and the answer arrives on `promiseQueue`.
    private func receive(_ promise: NSFilePromiseReceiver, droppedAt: Date) {
        Self.log.info("drop offers only a promised file (\(promise.fileTypes.joined(separator: ","))) — asking the app to write it")
        promise.receivePromisedFiles(atDestination: FileManager.default.temporaryDirectory, options: [:],
                                     operationQueue: Self.promiseQueue) { [self] url, error in
            if let error {
                Self.log.warn("promised file failed after \(Self.ms(since: droppedAt)): \(error.localizedDescription)")
            } else if let image = DroppedImageReader.fromFile(url, source: .promise) {
                deliver(image, after: droppedAt)
            } else {
                Self.log.info("promised file arrived but is not an image ImageIO can read")
            }
        }
    }

    /// Called off the main thread.
    private func deliver(_ image: DroppedImage, after droppedAt: Date) {
        Self.log.info("dropped image ready \(Self.ms(since: droppedAt)) after the drop: \(image.summary)")
    }

    private static func ms(since date: Date) -> String { "\(Int(Date().timeIntervalSince(date) * 1000))ms" }
}
