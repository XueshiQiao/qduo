import AppKit
import SwiftUI

/// What the card above the ring shows about the clipboard content the ring is
/// working on (`docs/clipboard-input-options.html`, option B).
struct ClipboardCard {
    enum Kind { case text, image, link, file }

    let kind: Kind
    /// The app in front when the copy happened; nil when QDuo was not watching.
    let sourceApp: String?
    let copiedAt: Date?
    /// Text: the text. Link: the host. File: the file name. Image: nil.
    let title: String?
    /// Link: the rest of the address. Otherwise nil.
    let subtitle: String?
    /// "61 characters", "2215 × 2082 · PNG · 13.8 MB", "PDF · 2.4 MB".
    var detail: String?
    /// Image: a small copy of it. File: its icon.
    let thumbnail: NSImage?

    /// Header line: "WeChat · 5 s ago".
    func sourceLine(now: Date = Date()) -> String {
        let ago = copiedAt.map { Self.ago(now.timeIntervalSince($0)) } ?? L("clipboardCard.earlier")
        return [sourceApp, ago].compactMap { $0 }.joined(separator: " · ")
    }

    static func ago(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        if s < 5 { return L("clipboardCard.ago.now") }
        if s < 60 { return String(format: L("clipboardCard.ago.seconds"), s) }
        if s < 3600 { return String(format: L("clipboardCard.ago.minutes"), s / 60) }
        if s < 86400 { return String(format: L("clipboardCard.ago.hours"), s / 3600) }
        return String(format: L("clipboardCard.ago.days"), s / 86400)
    }
}

/// The card's window: above the ring, never takes a click, never changes the
/// popup's size. Owned by `PopBarPanel`, like the debug read-via label.
final class ClipboardCardWindow {

    static let width: CGFloat = 280
    private static let gap: CGFloat = 10

    private let window: NSPanel

    init() {
        window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 80),
                         styleMask: [.borderless, .nonactivatingPanel],
                         backing: .buffered, defer: true)
        window.level = PopBarPanel.level
        window.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
    }

    var isVisible: Bool { window.isVisible }

    /// Put `card` above the popup — above the ring itself for the wheel (the
    /// popup's window is a larger square that leaves room for the submenu ring),
    /// above the window for the capsule. Below it when there is no room above.
    ///
    /// - Parameters:
    ///   - centre: the ring's centre (the window's centre), screen coordinates.
    ///   - top, bottom: the popup's visible top and bottom edges.
    func show(_ card: ClipboardCard, centre: CGPoint, top: CGFloat, bottom: CGFloat, belowReserve: CGFloat) {
        let hosting = NSHostingView(rootView: ClipboardCardView(card: card, sourceLine: card.sourceLine()))
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        window.setContentSize(size)
        let screen = NSScreen.screens.first { $0.frame.contains(centre) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .infinite
        var y = top + Self.gap
        if y + size.height > visible.maxY {
            y = bottom - Self.gap - belowReserve - size.height
        }
        let x = min(max(centre.x - size.width / 2, visible.minX + 4), visible.maxX - size.width - 4)
        window.setFrameOrigin(CGPoint(x: x.rounded(), y: y.rounded()))
        window.orderFront(nil)
    }

    func hide() {
        guard window.isVisible else { return }
        window.orderOut(nil)
        window.contentView = nil
    }
}

private struct ClipboardCardView: View {
    let card: ClipboardCard
    let sourceLine: String

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                HStack(spacing: 3) {
                    Image(systemName: icon).font(.system(size: 9.5, weight: .semibold))
                    Text(kindName).font(.system(size: 11, weight: .semibold))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 1.5)
                .foregroundStyle(Color.accentColor)
                .background(Color.accentColor.opacity(0.14), in: Capsule())
                Spacer(minLength: 8)
                Text(sourceLine)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            content
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: ClipboardCardWindow.width, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var content: some View {
        switch card.kind {
        case .text:
            VStack(alignment: .leading, spacing: 3) {
                Text(card.title ?? "")
                    .font(.system(size: 13))
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                detail
            }
        case .image, .link, .file:
            HStack(alignment: .center, spacing: 10) {
                if let thumb = card.thumbnail {
                    Image(nsImage: thumb)
                        .resizable()
                        .aspectRatio(contentMode: card.kind == .image ? .fill : .fit)
                        .frame(width: card.kind == .image ? 96 : 40, height: card.kind == .image ? 72 : 40)
                        .clipShape(RoundedRectangle(cornerRadius: card.kind == .image ? 8 : 0, style: .continuous))
                        .overlay(card.kind == .image
                                 ? RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5)
                                 : nil)
                } else if card.kind == .link {
                    Image(systemName: "link")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 40, height: 40)
                        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 2) {
                    if let title = card.title {
                        Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    }
                    if let subtitle = card.subtitle {
                        Text(subtitle)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                    detail
                }
                Spacer(minLength: 0)
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if let text = card.detail {
            Text(text).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(3)
        }
    }

    private var kindName: String {
        switch card.kind {
        case .text: return L("clipboardCard.kind.text")
        case .image: return L("clipboardCard.kind.image")
        case .link: return L("clipboardCard.kind.link")
        case .file: return L("clipboardCard.kind.file")
        }
    }

    private var icon: String {
        switch card.kind {
        case .text: return "text.alignleft"
        case .image: return "photo"
        case .link: return "link"
        case .file: return "doc"
        }
    }
}

#if DEBUG
extension ClipboardCard {
    /// Debug builds: draw `card` into a PNG without putting a window on screen
    /// (`--clipboard-input-check`). The material behind it has nothing to blur
    /// off screen, so it comes out as a flat fill.
    static func debugRender(_ card: ClipboardCard, dark: Bool, to url: URL) {
        let view = ClipboardCardView(card: card, sourceLine: card.sourceLine())
            .padding(24)
            .background(dark ? Color(white: 0.12) : Color(white: 0.9))
        let host = NSHostingView(rootView: view)
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
#endif
