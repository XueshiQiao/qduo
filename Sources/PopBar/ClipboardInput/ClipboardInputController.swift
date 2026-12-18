import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Runs the clipboard-input experiment (see `ClipboardInputSetting`): the popup
/// hotkey pressed with nothing selected opens the ring on what was copied last,
/// with a card above the ring showing it.
///
/// ```
/// the popup hotkey is pressed and no selection could be read
///     (PopBarController calls `open`):
///     in the background: read what the clipboard holds (ClipboardReader),
///         and when / in which app it was copied (ClipboardWatcher)
///     if a password, or nothing usable: a short message at the pointer
///     else if text: the ring on that text
///     else if a link: the ring on the address (Web Preview opens it)
///     else if a file: the ring on the file's path
///     else if an image: recognise its text (the screenshot OCR's recognizer);
///         the ring on that text, or "No text recognized"
///     the card above the ring shows the content: type, app, how long ago,
///         a preview
/// ```
///
/// Actions that differ per kind of content (an image's "beautify in PIQ") come
/// later; until then every kind is turned into text for the usual actions.
final class ClipboardInputController {

    private static let log = FileLog("PopBar.ClipboardInput")

    private let watcher = ClipboardWatcher()
    private let windows: PopBarWindowManager
    private let actionStore: ActionStore
    private var defaultsObserver: NSObjectProtocol?
    /// Bumped per hotkey press, so a slow read or recognition cannot open a
    /// popup after a newer press. Main thread.
    private var generation = 0
    private var progressHint: RegionProgressHint?
    private let readQueue = DispatchQueue(label: "qduo.clipboardinput.read", qos: .userInitiated)

    init(windows: PopBarWindowManager, actionStore: ActionStore) {
        self.windows = windows
        self.actionStore = actionStore
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.reconcile() }
    }

    deinit {
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
    }

    var isEnabled: Bool { ClipboardInputSetting.isEnabled }

    /// Start or stop watching the clipboard to match the switch. Main thread.
    func reconcile() {
        if isEnabled, !watcher.isRunning {
            Self.log.info("clipboard input on")
            watcher.start()
            TextRecognizer.warmUp()
        } else if !isEnabled, watcher.isRunning {
            Self.log.info("clipboard input off")
            watcher.stop()
            generation &+= 1
            progressHint?.dismiss()
            progressHint = nil
        }
    }

    /// Main thread. The popup hotkey was pressed and no selection was read.
    func open(anchor: CGPoint, front: NSRunningApplication?) {
        generation &+= 1
        let g = generation
        progressHint?.dismiss()
        progressHint = nil
        let pressedAt = Date()
        let origin = HistoryOrigin(trigger: .hotkey, app: front)
        Self.log.info("#\(g) popup hotkey, nothing selected → reading the clipboard (pointer at \(Int(anchor.x)),\(Int(anchor.y)))")
        readQueue.async { [self] in
            let pb = NSPasteboard.general
            let count = pb.changeCount
            let content = ClipboardReader.read(pb) { Self.log.debug("#\(g) \($0)") }
            let copy = watcher.isRunning ? watcher.copy(for: count) : nil
            Self.log.info("#\(g) clipboard (counter \(count)) holds: \(Self.describe(content)); copied \(copy.map { "in \($0.appName ?? "nil"), \(Int(Date().timeIntervalSince($0.at))) s ago" } ?? "before QDuo watched") — read in \(Self.ms(since: pressedAt))")
            switch content {
            case .empty:
                toast(L("clipboardInput.empty"), at: anchor, g)
            case .concealed:
                toast(L("clipboardInput.concealed"), at: anchor, g)
            case .text(let text):
                let card = ClipboardCard(kind: .text, sourceApp: copy?.appName, copiedAt: copy?.at,
                                         title: String(text.prefix(400)), subtitle: nil,
                                         detail: nil, thumbnail: nil, count: String(format: L("clipboardCard.chars"), text.count))
                show(text: text, url: nil, source: nil, card: card, anchor: anchor, origin: origin, g, pressedAt)
            case .link(let url):
                let rest = Self.rest(of: url)
                let card = ClipboardCard(kind: .link, sourceApp: copy?.appName, copiedAt: copy?.at,
                                         title: url.host, subtitle: rest, detail: nil, thumbnail: nil)
                show(text: url.absoluteString, url: url, source: nil, card: card, anchor: anchor, origin: origin, g, pressedAt)
            case .file(let url, let n):
                let card = ClipboardCard(kind: .file, sourceApp: copy?.appName, copiedAt: copy?.at,
                                         title: url.lastPathComponent, subtitle: nil,
                                         detail: Self.fileDetail(url, count: n), thumbnail: Self.icon(url))
                show(text: url.path, url: nil, source: nil, card: card, anchor: anchor, origin: origin, g, pressedAt)
            case .image(let image):
                let card = ClipboardCard(kind: .image, sourceApp: copy?.appName, copiedAt: copy?.at,
                                         title: nil, subtitle: nil, detail: Self.imageDetail(image),
                                         thumbnail: Self.thumbnail(image))
                recognize(image, card: card, anchor: anchor, origin: origin, g, pressedAt)
            }
        }
    }

    /// Off the main thread, after a selection was read for the hotkey. The user
    /// often presses the hotkey right after copying, with the text still
    /// selected: the selection is then what was copied, and the popup works on
    /// the selection (Replace still works) with the clipboard card shown too.
    ///
    /// ```
    /// if the clipboard's text is the selection (whitespace aside): its card
    /// else (the selection is something else): nil — the plain popup
    /// ```
    func cardIfJustCopied(_ selection: String) -> ClipboardCard? {
        guard isEnabled else { return nil }
        let pb = NSPasteboard.general
        let count = pb.changeCount
        if pb.types?.contains(.init(ClipboardReader.concealedType)) == true { return nil }
        guard let clip = pb.string(forType: .string), Self.sameText(clip, selection) else {
            Self.log.debug("hotkey read a selection (\(selection.count) chars) that is not what the clipboard holds → no card")
            return nil
        }
        let copy = watcher.isRunning ? watcher.copy(for: count) : nil
        let trimmed = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        Self.log.info("hotkey read a selection (\(selection.count) chars) that is what the clipboard holds (counter \(count), copied \(copy.map { "in \($0.appName ?? "nil"), \(Int(Date().timeIntervalSince($0.at))) s ago" } ?? "before QDuo watched")) → popup on the selection, with the card")
        if let url = ClipboardReader.singleLink(trimmed) {
            return ClipboardCard(kind: .link, sourceApp: copy?.appName, copiedAt: copy?.at,
                                 title: url.host, subtitle: Self.rest(of: url), detail: nil, thumbnail: nil)
        }
        return ClipboardCard(kind: .text, sourceApp: copy?.appName, copiedAt: copy?.at,
                             title: String(trimmed.prefix(400)), subtitle: nil,
                             detail: nil, thumbnail: nil, count: String(format: L("clipboardCard.chars"), trimmed.count))
    }

    /// Equal apart from whitespace: a copy and a selection of the same text can
    /// differ in line breaks.
    static func sameText(_ a: String, _ b: String) -> Bool {
        let squeeze = { (s: String) in s.filter { !$0.isWhitespace } }
        let x = squeeze(a)
        return !x.isEmpty && x == squeeze(b)
    }

    // MARK: - Steps (any thread unless noted)

    private func show(text: String, url: URL?, source: SelectionSource?, card: ClipboardCard, anchor: CGPoint,
                      origin: HistoryOrigin, _ g: Int, _ pressedAt: Date) {
        DispatchQueue.main.async { [self] in
            guard g == generation else {
                Self.log.info("#\(g): dropped, a newer press (#\(self.generation)) took over")
                return
            }
            Self.log.info("#\(g): ring on \(text.count) chars with the \(card.kind) card, \(Self.ms(since: pressedAt)) after the press")
            windows.showTransient(text: text, url: url, source: source, anchor: anchor,
                                  actions: actionStore.actions, origin: origin, card: card)
        }
    }

    private func recognize(_ image: DroppedImage, card: ClipboardCard, anchor: CGPoint,
                           origin: HistoryOrigin, _ g: Int, _ pressedAt: Date) {
        let decodeStart = Date()
        guard let cgImage = image.cgImage() else {
            Self.log.warn("#\(g) image did not decode to pixels (\(image.summary))")
            toast(L("imageDrop.noImage"), at: anchor, g)
            return
        }
        Self.log.info("#\(g) decoded \(cgImage.width)x\(cgImage.height)px in \(Self.ms(since: decodeStart)) — recognizing text")
        DispatchQueue.main.async { [self] in
            guard g == generation else { return }
            let progress = RegionProgressHint(L("popbar.ocr.recognizing"), atGlobalCocoa: anchor, delay: 0.4)
            progressHint = progress
            TextRecognizer.recognize(cgImage) { [weak self] text in   // calls back on main
                progress.dismiss()
                guard let self else { return }
                if self.progressHint === progress { self.progressHint = nil }
                guard g == self.generation else { return }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    Self.log.info("#\(g): no text in the image, \(Self.ms(since: pressedAt)) after the press → \"no text\" toast")
                    RegionToast.show(L("popbar.ocr.noText"), atGlobalCocoa: anchor)
                    return
                }
                var card = card
                card.detail = [card.detail, String(format: L("clipboardCard.recognized"), trimmed.count)]
                    .compactMap { $0 }.joined(separator: "\n")
                Self.log.info("#\(g): recognized \(trimmed.count) chars, \(trimmed.split(whereSeparator: \.isNewline).count) lines")
                self.show(text: trimmed, url: nil, source: .ocr, card: card, anchor: anchor, origin: origin, g, pressedAt)
            }
        }
    }

    private func toast(_ message: String, at anchor: CGPoint, _ g: Int) {
        DispatchQueue.main.async { [self] in
            guard g == generation else { return }
            Self.log.info("#\(g): nothing to open → toast")
            windows.dismissTransient()
            RegionToast.show(message, atGlobalCocoa: anchor)
        }
    }

    // MARK: - Card pieces (background)

    /// For the log: the kind and its size, never the text, path or address.
    private static func describe(_ content: ClipboardContent) -> String {
        switch content {
        case .empty: return "nothing usable"
        case .concealed: return "a password (not read)"
        case .text(let t): return "text, \(t.count) chars, \(t.split(whereSeparator: \.isNewline).count) lines"
        case .link(let u): return "a link (\(u.scheme ?? "?"), \(u.absoluteString.count) chars)"
        case .file(let u, let n): return "file(s): \(n), the first .\(u.pathExtension.lowercased())"
        case .image(let i): return "an image: \(i.summary)"
        }
    }

    /// The address after the host: "/watch?v=…". Nil when there is none.
    private static func rest(of url: URL) -> String? {
        var rest = url.path
        if let q = url.query { rest += "?" + q }
        if let f = url.fragment { rest += "#" + f }
        return rest.isEmpty || rest == "/" ? nil : rest
    }

    private static func fileDetail(_ url: URL, count: Int) -> String {
        var parts: [String] = []
        let ext = url.pathExtension
        if !ext.isEmpty { parts.append(ext.uppercased()) }
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
            parts.append(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
        }
        if count > 1 { parts.append(String(format: L("clipboardCard.files"), count)) }
        return parts.joined(separator: " · ")
    }

    private static func imageDetail(_ image: DroppedImage) -> String {
        let format = UTType(image.typeIdentifier)?.preferredFilenameExtension?.uppercased() ?? "?"
        let size = ByteCountFormatter.string(fromByteCount: Int64(image.byteCount), countStyle: .file)
        return "\(image.pixelWidth) × \(image.pixelHeight) · \(format)\n\(size)"
    }

    private static func icon(_ url: URL) -> NSImage {
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: 64, height: 64)
        return icon
    }

    /// A small copy, made without decoding the whole image.
    private static func thumbnail(_ image: DroppedImage) -> NSImage? {
        let src: CGImageSource?
        if let data = image.data { src = CGImageSourceCreateWithData(data as CFData, nil) }
        else if let url = image.fileURL { src = CGImageSourceCreateWithURL(url as CFURL, nil) }
        else { src = nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 288,
                                        kCGImageSourceCreateThumbnailWithTransform: true]
        guard let src, let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    #if DEBUG
    /// Debug builds (`--clipboard-input-check <folder>`): read the clipboard the
    /// way the hotkey does and log what it holds, showing nothing; and draw a
    /// card for each kind of content, from made-up samples, into `folder`.
    func debugCheck(renderTo folder: URL) {
        readQueue.async { [self] in
            let pb = NSPasteboard.general
            let count = pb.changeCount
            let content = ClipboardReader.read(pb) { Self.log.debug("check: \($0)") }
            let copy = watcher.isRunning ? watcher.copy(for: count) : nil
            Self.log.info("check: clipboard (counter \(count)) holds \(Self.describe(content)); copied \(copy.map { "in \($0.appName ?? "nil"), \(Int(Date().timeIntervalSince($0.at))) s ago" } ?? "before QDuo watched") — showing nothing")
        }
        DispatchQueue.main.async {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let now = Date()
            let ctx = CGContext(data: nil, width: 600, height: 450, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(CGColor(red: 0.95, green: 0.95, blue: 0.95, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 600, height: 450))
            ctx.setFillColor(CGColor(red: 0.58, green: 0.92, blue: 0.41, alpha: 1)); ctx.fill(CGRect(x: 260, y: 260, width: 300, height: 70))
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 40, y: 120, width: 340, height: 100))
            let shot = NSImage(cgImage: ctx.makeImage()!, size: NSSize(width: 600, height: 450))
            let pdfIcon = NSWorkspace.shared.icon(for: .pdf)
            pdfIcon.size = NSSize(width: 64, height: 64)
            let samples: [(String, ClipboardCard)] = [
                ("text", ClipboardCard(kind: .text, sourceApp: "Notes", copiedAt: now.addingTimeInterval(-12),
                                       title: "下周三下午三点在三楼会议室评审图片输入的方案，大家提前看一下文档，有问题直接在文档里留言，会上只讨论没有结论的部分。",
                                       subtitle: nil, detail: nil, thumbnail: nil, count: String(format: L("clipboardCard.chars"), 61))),
                ("image", ClipboardCard(kind: .image, sourceApp: "WeChat", copiedAt: now.addingTimeInterval(-5),
                                        title: nil, subtitle: nil,
                                        detail: "2215 × 2082 · TIFF\n13.8 MB\n" + String(format: L("clipboardCard.recognized"), 120),
                                        thumbnail: shot)),
                ("link", ClipboardCard(kind: .link, sourceApp: "Google Chrome", copiedAt: now.addingTimeInterval(-40),
                                       title: "video.example.com", subtitle: "/watch?v=aBcD3fGh1Jk", detail: nil, thumbnail: nil)),
                ("file", ClipboardCard(kind: .file, sourceApp: "Finder", copiedAt: now.addingTimeInterval(-130),
                                       title: "季度报告.pdf", subtitle: nil, detail: "PDF · 2.4 MB", thumbnail: pdfIcon)),
                ("earlier", ClipboardCard(kind: .text, sourceApp: nil, copiedAt: nil, title: "short", subtitle: nil,
                                          detail: nil, thumbnail: nil, count: String(format: L("clipboardCard.chars"), 5))),
            ]
            for (name, card) in samples {
                for dark in [false, true] {
                    ClipboardCard.debugRender(card, dark: dark, to: folder.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
                }
            }
            Self.log.info("check: drew \(samples.count * 2) sample cards")
        }
    }
    #endif

    private static func ms(since: Date) -> String { "\(Int(Date().timeIntervalSince(since) * 1000))ms" }
}
