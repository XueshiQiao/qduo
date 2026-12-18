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

    /// Text: "61 chars", shown after the kind on the header's left ("Text  61
    /// chars"); the text card has no line under its text.
    var count: String?

    /// Header line, right side: "Chrome · 7 s ago".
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

    /// Which popup the card sits over: it takes that popup's look.
    enum Skin {
        /// The capsule bar and the Liquid ring: light glass, with a dark scrim
        /// and light ink when the system is in dark mode.
        case liquid
        /// The 3D ring: its surface is always light (ceramic), in dark mode too,
        /// with dark ink.
        case ceramic
    }

    /// Above the wheel; the capsule bar sets its own width (see `show`).
    static let wheelWidth: CGFloat = 280
    /// Over the 3D ring the card casts the ring's shadow, drawn in its own window:
    /// this much room is left around the card for it.
    static let ceramicMargin: CGFloat = 16
    private static let gap: CGFloat = 8

    private let window: NSPanel

    init() {
        window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: Self.wheelWidth, height: 80),
                         styleMask: [.borderless, .nonactivatingPanel],
                         backing: .buffered, defer: true)
        // One level below the popup: the wheel draws its second ring (a group's
        // submenu) inside its own window, and that ring must come out over the
        // card, not under it. Every other popup window (the capsule's dropdown,
        // results, previews) sits at the popup's level too, so all of them cover
        // the card wherever they overlap it.
        window.level = NSWindow.Level(rawValue: PopBarPanel.level.rawValue - 1)
        window.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false   // like the bar and its dropdown: no window-shadow rim
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
    }

    var isVisible: Bool { window.isVisible }
    /// For the popup's visibility log.
    var diagnostics: String {
        guard window.isVisible else { return "not shown" }
        return "shown, on screen \(window.occlusionState.contains(.visible)), active space \(window.isOnActiveSpace), level \(window.level.rawValue)"
    }

    /// Put `card` above the popup — above the ring itself for the wheel (the
    /// popup's window is a larger square that leaves room for the submenu ring),
    /// above the bar for the capsule. Below it when there is no room above.
    ///
    /// - Parameters:
    ///   - centre: the popup's horizontal centre (and the ring's centre), screen
    ///     coordinates.
    ///   - top, bottom: the popup's visible top and bottom edges.
    ///   - width: the card's width — the bar's own width for the capsule, so the
    ///     two line up.
    func show(_ card: ClipboardCard, skin: Skin, centre: CGPoint, top: CGFloat, bottom: CGFloat, width: CGFloat,
              belowReserve: CGFloat) {
        let hosting = NSHostingView(rootView: ClipboardCardView(card: card, sourceLine: card.sourceLine(),
                                                                width: width, skin: skin))
        // Over the 3D ring, drawn in the light appearance, as the ring's own layer
        // is (DonutLayerWindow): its glass goes grey when it inherits a dark one.
        hosting.appearance = skin == .ceramic ? NSAppearance(named: .aqua) : nil
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        window.setContentSize(size)
        // The window is larger than the card by the room left for its shadow;
        // the card itself is what is placed.
        let m = skin == .ceramic ? Self.ceramicMargin : 0
        let card = CGSize(width: size.width - 2 * m, height: size.height - 2 * m)
        let screen = NSScreen.screens.first { $0.frame.contains(centre) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .infinite
        var y = top + Self.gap
        if y + card.height > visible.maxY {
            y = bottom - Self.gap - belowReserve - card.height
        }
        let x = min(max(centre.x - card.width / 2, visible.minX + 4), visible.maxX - card.width - 4)
        window.setFrameOrigin(CGPoint(x: (x - m).rounded(), y: (y - m).rounded()))
        window.orderFront(nil)
    }

    func hide() {
        guard window.isVisible else { return }
        window.orderOut(nil)
        window.contentView = nil
    }
}

/// Drawn like the popup under it (`ClipboardCardWindow.Skin`):
///
/// ```
/// capsule bar, Liquid ring: the bar's glass (LiquidBarBackground, with the
///     bar's optional outline) and ink (LiquidInk), dark in dark mode
/// 3D ring: the ring's three layers in the ring's order — the same adaptive
///     system glass, the ring's Metal shading on a flat slab with the ring's
///     shadow around it (DonutCardSurface), and the ring's light ink. Never
///     dark: the ring's surface never is either
/// ```
private struct ClipboardCardView: View {
    let card: ClipboardCard
    let sourceLine: String
    let width: CGFloat
    let skin: ClipboardCardWindow.Skin
    @ObservedObject private var darkMode = SystemDarkMode.shared

    private static let cornerRadius: CGFloat = 11
    private var cornerRadius: CGFloat { skin == .ceramic ? 14 : Self.cornerRadius }

    /// Dark ink on light glass or the reverse.
    private var dark: Bool { skin == .liquid && darkMode.isDark }
    private var ink: AnyShapeStyle { LiquidInk.glyph(hot: false, dark: dark) }
    private var accent: AnyShapeStyle { LiquidInk.glyph(hot: true, dark: dark) }
    /// The ink, faded, for the second-order lines.
    private var faint: Color {
        dark ? Color.white.opacity(0.6) : Color(red: 0.17, green: 0.21, blue: 0.27).opacity(0.62)
    }
    private var hairline: Color { dark ? Color.white.opacity(0.18) : Color.black.opacity(0.12) }

    /// The glass the 3D ring sits on (`WheelActionsView.donutGlassBackdrop`): the
    /// system's ADAPTIVE Liquid Glass on macOS 26, the frost before it.
    @ViewBuilder private var ringGlass: some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            Color.clear.glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            VisualEffectBlur(cornerRadius: cornerRadius, bordered: false)
        }
        #else
        VisualEffectBlur(cornerRadius: cornerRadius, bordered: false)
        #endif
    }

    @ViewBuilder var body: some View {
        switch skin {
        case .liquid:
            cardBody
                .background(LiquidBarBackground(cornerRadius: Self.cornerRadius, bordered: PopBarPreferences.capsuleBorder))
                .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
                .fixedSize(horizontal: false, vertical: true)
        case .ceramic:
            let m = ClipboardCardWindow.ceramicMargin
            cardBody
                .padding(m)
                .background(ZStack {
                    ringGlass.padding(m)
                    DonutCardSurface(cornerRadius: cornerRadius, margin: m, pageDark: darkMode.isDark)
                })
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var cardBody: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: icon).font(.system(size: 10.5, weight: .semibold))
                    Text(kindName).font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundStyle(accent)
                if let count = card.count {
                    Text(count)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(faint)
                        .padding(.leading, 2)
                }
                Spacer(minLength: 8)
                Text(sourceLine)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(faint)
                    .lineLimit(1)
            }
            content
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: width, alignment: .leading)
    }

    @ViewBuilder private var content: some View {
        switch card.kind {
        case .text:
            // Header and text only: the length is in the header.
            Text(card.title ?? "")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(ink)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .image, .link, .file:
            HStack(alignment: .center, spacing: 10) {
                if let thumb = card.thumbnail {
                    Image(nsImage: thumb)
                        .resizable()
                        .aspectRatio(contentMode: card.kind == .image ? .fill : .fit)
                        .frame(width: card.kind == .image ? 96 : 40, height: card.kind == .image ? 72 : 40)
                        .clipShape(RoundedRectangle(cornerRadius: card.kind == .image ? 7 : 0, style: .continuous))
                        .overlay(card.kind == .image
                                 ? RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(hairline, lineWidth: 0.5)
                                 : nil)
                } else if card.kind == .link {
                    Image(systemName: "link")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(accent)
                        .frame(width: 40, height: 40)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hairline.opacity(0.6)))
                }
                VStack(alignment: .leading, spacing: 2) {
                    if let title = card.title {
                        Text(title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(ink)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    if let subtitle = card.subtitle {
                        Text(subtitle)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(faint)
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
            Text(text).font(.system(size: 11.5, weight: .medium)).foregroundStyle(faint).lineLimit(3)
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
        let view = ClipboardCardView(card: card, sourceLine: card.sourceLine(), width: ClipboardCardWindow.wheelWidth,
                                     skin: .liquid)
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
