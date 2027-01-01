import SwiftUI
import AppKit
import MarkdownUI

/// Drives what the capsule shows. The panel/controller mutate `phase`; the view
/// re-renders. Kept separate from the controller so the view is previewable.
final class PopBarPanelModel: ObservableObject {
    enum Phase: Equatable {
        case actions
        case loading
        case result(String)
    }

    @Published var phase: Phase = .actions
    /// Whether the capsule is pinned open (ignores auto-dismiss).
    @Published var isPinned = false
    /// Whether the result panel auto-grows its height to fit the content (issue
    /// #12). When false (default), the result keeps its fixed compact size. Seeded
    /// from `PopBarPreferences` and kept in sync so an already-open panel honors a
    /// toggle change. Width is always fixed regardless of this flag.
    @Published var autoExpandHeight = PopBarPreferences.autoExpandHeight
    /// The base font size for the result Markdown (issue #14). Seeded from
    /// `PopBarPreferences` and re-seeded on each show + on a live settings change so
    /// an already-open result re-renders at the new size. Headings/code scale as
    /// relative `.em(...)` multiples off this.
    @Published var resultFontSize: Double = PopBarPreferences.resultFontSize
    @Published var readingHighlight: ReadingHighlightStyle = PopBarPreferences.readingHighlight
    /// The height the result scroll area should use when auto-expand is ON. The
    /// panel computes this (clamping the view's measured content height against the
    /// popup's own screen — issue #12) and pushes it here; the view applies it.
    /// `nil` means "not yet measured" → fall back to the fixed height.
    @Published var resultContentHeight: CGFloat?

    /// Reports the result content's natural (unclamped) height as SwiftUI measures
    /// it. Wired by the panel, which knows the popup's screen and does the clamping
    /// + window re-fit. This is the single trigger for auto-expand re-fits, so it
    /// covers streaming deltas, one-shot results, and error results alike.
    var onMeasuredContentHeight: ((CGFloat) -> Void)?
    /// Live text shown by the result panel. Kept separate from `phase` so streaming
    /// tokens can update the text WITHOUT re-entering `.result` (which would trigger
    /// a full window re-fit on every token). The result frame is fixed, so the
    /// window stays put; only this string changes as deltas arrive.
    @Published var streamingText = ""
    /// Whether the user has scrolled the showing result, however little. From then
    /// on the panel no longer scrolls that result by itself, not even once the user
    /// is back at its bottom. Cleared when a new run starts.
    var userScrolledResult = false

    /// Buttons to show (set by the controller from the user's ActionStore).
    var actions: [PopBarActionConfig] = []

    /// The recommendations are out when the popup appears (ring styles).
    var opensSuggestions = false
    /// The recommended action the capsule's button names, when one is clear.
    var headlineID: String?
    /// The pointer is on the "Recommended" button or what it holds.
    var isPointingAtSuggestions = false
    /// The pointer came to the buttons: the popup may be used after all.
    var onEngage: (() -> Void)?

    /// Live bridge from the wheel to the panel's AppKit hit-test, so the clickable
    /// region grows while a submenu ring is unfolded. Owned here because both the
    /// SwiftUI wheel (writer) and the hosting view (reader) can reach the model.
    let wheelHitRegion = WheelHitRegion()

    /// Which presentation the action row uses (capsule bar vs radial wheel). Seeded
    /// from `PopBarPreferences` on each show; only the `.actions` phase differs —
    /// loading/result chrome is shared. `@Published` so flipping it re-renders.
    @Published var style: PopBarStyle = .liquidGlass
    /// Geometry for the wheel presentation (ignored by the capsule). `@Published` so a
    /// live settings change (dragging the radius sliders) re-renders the showing wheel.
    @Published var wheelLayout = WheelLayout()
    /// Auto-hide the ring when the pointer leaves it (wheel + liquid-glass only;
    /// the capsule ignores it). Seeded from prefs on each show.
    var autoHideOnExitRing = false
    /// Whether the 3D style carves a groove between slices. Seeded on each show.
    @Published var donutDividers = false
    /// Whether the liquid style draws dividers between slices. Seeded on each show.
    @Published var liquidDividers = false
    /// How the Liquid ring comes in. Seeded on each show.
    var wheelAppear: WheelAppear = .none
    /// How fast the Liquid ring's entrance plays. Seeded on each show.
    var wheelAppearSpeed: Double = 1
    /// Bumped on every show, so a wheel that stays on screen between popups still
    /// plays its entrance again.
    @Published var appearToken = 0
    /// Capsule icon / caption point sizes. Seeded on each show; `@Published` so a
    /// settings slider re-renders the showing preview.
    @Published var capsuleIconSize = PopBarPreferences.capsuleIconSizeDefault
    @Published var capsuleLabelSize = PopBarPreferences.capsuleLabelSizeDefault
    /// Capsule: draw the very thin outline. Seeded on each show.
    @Published var capsuleBorder = true
    /// Set only for the preview in the Appearance settings: the 3D ring is drawn
    /// in the page itself rather than in a window of its own (see `DonutInlineLayer`).
    var drawsDonutInline = false

    /// Read how the popup looks from the preferences: the style, the selected
    /// ring's geometry, the capsule's sizes and both styles' dividers. The one
    /// place this is read, for a real popup and the settings preview alike.
    func loadAppearance() {
        style = PopBarPreferences.style
        let ring = PopBarPreferences.ring(style)   // this ring style's own knobs
        wheelLayout = ring.layout   // user-adjustable radii + icon/label toggles
        autoHideOnExitRing = ring.autoHideOnExit   // wheel: hide when pointer leaves the ring
        capsuleIconSize = PopBarPreferences.capsuleIconSize
        capsuleLabelSize = PopBarPreferences.capsuleLabelSize
        capsuleBorder = PopBarPreferences.capsuleBorder
        donutDividers = PopBarPreferences.wheelDonutDividers
        liquidDividers = PopBarPreferences.wheelLiquidDividers
        wheelAppear = PopBarPreferences.wheelAppear
        wheelAppearSpeed = PopBarPreferences.wheelAppearSpeed
    }

    /// Wired by the controller.
    var onAction: ((PopBarActionConfig) -> Void)?
    /// Capsule only: the pointer came to rest on a GROUP's button (or it was
    /// clicked) — open its dropdown under `rect`, the button's frame in the
    /// hosting view's top-left-origin coordinates. Wired by the panel.
    var onGroupHover: ((PopBarActionConfig, CGRect) -> Void)?
    /// Capsule only: the pointer left the button of the group with this id.
    var onGroupHoverEnd: ((String) -> Void)?
    /// Capsule only: the pointer is on an ordinary action — any open dropdown
    /// closes at once, as a menu bar's does.
    var onPlainHover: (() -> Void)?
    /// Fired when the pointer leaves the ring (wheel styles) and auto-hide is on.
    var onExitRing: (() -> Void)?
    /// Copy a result. `markdown`: the text was shown as Markdown, so the copy
    /// leaves out the marks (ResultExport).
    var onCopyResult: ((_ text: String, _ markdown: Bool) -> Void)?
    /// Put the result in place of the selection (the Replace button).
    var onReplaceResult: ((_ text: String, _ markdown: Bool) -> Void)?
    /// Whether the selection this popup acts on can be replaced — decides whether
    /// the Replace button is offered at all (see `SelectionSource.canReplace`).
    @Published var canReplace = false
    /// How the selection was read. Debug builds show it under the popup
    /// (`DebugReadViaBadge`).
    @Published var readVia: SelectionStrategyID?
    /// Whether the text in the result panel is a FINISHED result an action
    /// produced — not an error message, and not an answer still streaming in.
    /// Only that is offered for Replace.
    @Published var resultIsFinalOutput = false
    /// What to do with the showing result next, and whether there is an earlier
    /// one to go back to (`PopBarSession`, "Going on from a result").
    @Published var next: NextOffer?
    @Published var canGoBack = false
    var onNext: ((PopBarActionConfig) -> Void)?
    /// Another of several addresses or paths was chosen.
    var onNextChoice: ((String) -> Void)?
    /// The pointer came to the row.
    var onNextEngage: (() -> Void)?
    var onBack: (() -> Void)?
    /// The content changed its height other than by its text.
    var onRefit: (() -> Void)?
    /// How the showing result's text is to be read.
    @Published var resultForm: ResultForm = .markdown
    /// A one-line note under the toolbar, e.g. why a result could not be put back.
    /// Cleared whenever the popup shows something new.
    @Published var notice: String?
    /// What a `compare` result shows besides the result itself: the selection
    /// and the result with their changes marked (issue #12). nil for any other
    /// result, and while the result is still streaming in.
    @Published var comparison: TextDiff.Comparison?
    /// Whether a comparison is shown as such or as the result alone. Seeded from
    /// `PopBarPreferences` on each show; the switch in the panel sets both.
    @Published var compareView: CompareView = PopBarPreferences.compareView
    /// What a plugin call added to the result (docs/plugin-system.html, section 5):
    /// an image result, buttons under the result, and a question being asked.
    /// Cleared whenever the popup shows something new.
    @Published var pluginImage: NSImage?
    @Published var pluginButtons: [PluginPanelButton] = []
    @Published var pluginPrompt: PluginPrompt?
    var onClose: (() -> Void)?
    var onTogglePin: (() -> Void)?

    /// The read-aloud shown in the result panel's place (a Speak action), or nil.
    /// Set together with `.result`, so the window sizes and places exactly as a
    /// result does.
    @Published var reading: SpeechPlayback?

    /// The height the result's text is given (see `SteadyHeight`).
    @Published private(set) var steadyHeight = SteadyHeight()

    /// Push a streaming delta into the live result text (no phase change → no re-fit).
    func updateStreamingText(_ text: String) {
        steadyHeight.grow()
        streamingText = text
    }

    /// The text is complete, or a new result begins: it may be its own height again.
    func settleHeight() {
        guard steadyHeight.held > 0 else { steadyHeight.settle(); return }
        let before = steadyHeight.height
        steadyHeight.settle()
        if steadyHeight.height != before { onMeasuredContentHeight?(steadyHeight.height) }
    }

    /// SwiftUI measured the result's text.
    func contentMeasured(_ height: CGFloat) {
        steadyHeight.measured(height)
        onMeasuredContentHeight?(steadyHeight.height)
    }
}

/// The capsule's content: a row of action buttons that transitions to a loading
/// spinner and then a result panel for AI actions.
///
/// Visual crispness: the rounded corners + hairline border are masked at the
/// layer level inside `VisualEffectBlur` and the drop shadow is the panel's
/// native window shadow — not a SwiftUI `.shadow` over a transparent window,
/// which is what produces fuzzy/feathered edges.
struct PopBarContentView: View {

    @ObservedObject var model: PopBarPanelModel

    private let cornerRadius: CGFloat = 11

    /// The result content area's fixed width (always) and its fixed height when
    /// auto-expand is OFF (today's behavior — issue #7). Widened +50% in issue #14.
    private let resultWidth: CGFloat = 450
    private let resultFixedHeight: CGFloat = 130

    var body: some View { popup.withoutFocusRing() }

    private var popup: some View {
        Group {
            if case .actions = model.phase, model.style.isWheel {
                // Both wheel styles bring their own circular backdrop, so they skip the
                // rounded-rect glass the capsule/loading/result share. `.liquidGlass`
                // is the same wheel with the bright Liquid Glass skin.
                WheelActionsView(actions: model.actions, layout: model.wheelLayout,
                                 skin: wheelSkin,
                                 autoHideOnExit: model.autoHideOnExitRing,
                                 liquidDividers: model.liquidDividers,
                                 appear: model.wheelAppear,
                                 appearSpeed: model.wheelAppearSpeed,
                                 appearToken: model.appearToken,
                                 drawsDonutInline: model.drawsDonutInline,
                                 opensSuggestions: model.opensSuggestions,
                                 onEngage: { model.onEngage?() },
                                 onPointAtSuggestions: { model.isPointingAtSuggestions = $0 },
                                 hitRegion: model.wheelHitRegion,
                                 onExitRing: { model.onExitRing?() }) { action in
                    model.onAction?(action)
                }
            } else {
                content
                    .background(panelBackground)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
        }
        .fixedSize()
    }

    /// The wheel skin for the current style. The 3D ring falls back to the liquid
    /// skin on a Mac where Metal could not be set up, rather than drawing nothing.
    private var wheelSkin: WheelSkin {
        switch model.style {
        case .liquidGlass: return .liquid
        case .donut: return DonutSupport.isAvailable ? .donut(dividers: model.donutDividers) : .liquid
        case .capsule: return .liquid   // never shown: the capsule has no ring
        }
    }

    /// Everything sits on Liquid Glass, like the Liquid ring. The capsule's action
    /// bar takes the ring's treatment exactly: no outline and no window shadow (see
    /// `PopBarPanel.updateWheelChrome`), and the same dark scrim in dark mode.
    @ViewBuilder
    private var panelBackground: some View {
        if case .actions = model.phase {
            LiquidBarBackground(cornerRadius: cornerRadius, bordered: model.capsuleBorder)
        } else {
            GlassPanelBackground(cornerRadius: cornerRadius)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .actions:
            actionsBar
        case .loading:
            loadingBar
        case .result:
            if let reading = model.reading {
                ReadingPanelView(playback: reading, model: model,
                                 width: resultWidth, fixedHeight: resultFixedHeight)
            } else {
                // Text comes from the live `streamingText`, not the phase payload, so
                // streaming deltas update in place without re-fitting the window.
                resultPanel(model.streamingText)
            }
        }
    }

    // MARK: - Actions row

    private var actionsBar: some View {
        // A group is one button; resting on it opens its dropdown (issue #3), the
        // capsule's counterpart of the wheel's second ring.
        let row = model.actions
        return HStack(spacing: 2) {
            ForEach(Array(row.enumerated()), id: \.element.id) { index, action in
                if index > 0 { separator }
                CapsuleActionButton(action: action, model: model,
                                    headline: action.isSuggestGroup ? action.children.first { $0.id == model.headlineID } : nil,
                                    iconSize: model.capsuleIconSize, labelSize: model.capsuleLabelSize)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
    }

    /// The same hairline as the Liquid ring's dividers, scaled with the buttons.
    private var separator: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.16))
            .frame(width: 0.75, height: model.capsuleIconSize * 1.2 + model.capsuleLabelSize * 0.9)
    }

    // MARK: - Loading

    private var loadingBar: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(L("popbar.loading")).font(.system(size: 12))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: - Result

    /// Whether Copy and Replace treat the result as Markdown and leave its marks
    /// out. Not for a compared result: that is a rewrite of the user's own text
    /// and goes back exactly as written.
    private var resultIsMarkdown: Bool { model.comparison == nil && model.resultForm == .markdown }

    private func resultPanel(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            // Unified chrome toolbar: pin · copy · close all share one button style.
            HStack(spacing: 4) {
                ChromeButton(symbol: model.isPinned ? "pin.fill" : "pin",
                             help: L(model.isPinned ? "popbar.unpin" : "popbar.pin"),
                             active: model.isPinned) { model.onTogglePin?() }
                if model.canGoBack { ChromeButton(symbol: "arrow.uturn.backward", help: L("next.back")) { model.onBack?() } }
                if model.comparison != nil {
                    Picker("", selection: Binding(
                        get: { model.compareView },
                        set: { model.compareView = $0; PopBarPreferences.compareView = $0 })) {
                        ForEach(CompareView.allCases, id: \.self) { view in
                            Text(L("popbar.compare.view.\(view.rawValue)")).tag(view)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                }
                Spacer()
                if model.canReplace, model.resultIsFinalOutput, !text.isEmpty,
                   model.comparison?.isUnchanged != true {
                    ChromeButton(symbol: "arrow.2.squarepath", help: L("popbar.replace.result")) {
                        model.onReplaceResult?(text, resultIsMarkdown)
                    }
                }
                CopyButton { model.onCopyResult?(text, resultIsMarkdown) }
                ChromeButton(symbol: "xmark", help: L("popbar.close")) {
                    model.onClose?()
                }
            }
            if let notice = model.notice {
                Label(notice, systemImage: "info.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: resultWidth, alignment: .leading)
            }
            if let prompt = model.pluginPrompt {
                PluginPromptView(prompt: prompt, width: resultWidth) { model.pluginPrompt = nil }
                    .id(prompt.id)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    // Everything that scrolls is measured as one stack: the frame is
                    // sized to that height, and anything left out of it would make the
                    // content taller than its frame and force a scrollbar on every
                    // result, however short.
                    VStack(alignment: .leading, spacing: 0) {
                        if let image = model.pluginImage {
                            Image(nsImage: image)
                                .resizable()
                                .interpolation(.high)
                                .scaledToFit()
                                .frame(maxWidth: .infinity)
                                .padding(.bottom, text.isEmpty ? 0 : 6)
                        }
                        if let comparison = model.comparison, model.compareView == .diff {
                            ComparisonView(comparison: comparison, fontSize: model.resultFontSize)
                        } else if model.resultForm == .plain, !text.isEmpty {
                            Text(text)
                                .font(.system(size: model.resultFontSize))
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        } else if text.isEmpty && model.pluginImage != nil {
                            EmptyView()
                        } else if text.isEmpty {
                            // Pre-first-token: a quiet placeholder so the chrome is
                            // visible immediately without a blank void.
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text(L("popbar.loading")).font(.system(size: 12)).foregroundStyle(.secondary)
                            }
                        } else {
                            // Render the (possibly partial) streaming text as live
                            // Markdown. MarkdownUI parses best-effort, so an unclosed
                            // code fence or half-written list during streaming degrades
                            // gracefully instead of crashing. The copy button still
                            // copies the RAW `text`, not this rendered view.
                            // A single line break between two lines of prose is a
                            // new paragraph on screen (ResultParagraphs).
                            Markdown(model.resultForm == .json ? ResultForm.codeBlock(text, language: "json")
                                                               : ResultParagraphs.splittingLines(text))
                                .markdownTheme(.result(baseSize: model.resultFontSize))
                                .markdownCodeSyntaxHighlighter(ResultCodeHighlighter())
                                // Any other single line break (in a list item,
                                // say) is a line break on screen. Markdown's own
                                // rule joins such lines with a space, which turned
                                // a translation that kept the original's lines
                                // into one block.
                                .markdownSoftBreakMode(.lineBreak)
                                // The result is untrusted LLM output. MarkdownUI's
                                // default provider would auto-fetch any `![](http…)`
                                // image, so a prompt-injected response could make us
                                // issue arbitrary network requests (tracking pixel /
                                // SSRF) just by being displayed. Render nothing for
                                // images instead.
                                .markdownImageProvider(NoRemoteImageProvider())
                                // A link opens in the browser — only a web page.
                                // The result is untrusted LLM output, so a link to
                                // a file or another app's scheme does nothing.
                                .environment(\.openURL, OpenURLAction { url in
                                    guard let scheme = url.scheme?.lowercased(),
                                          scheme == "http" || scheme == "https" else { return .discarded }
                                    NSWorkspace.shared.open(url)
                                    return .handled
                                })
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // Report this full content height so the panel can size the frame to
                    // fit it exactly when auto-expand is ON. The probe sits in a
                    // background so it never affects layout; it only reports a size.
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(key: ResultContentHeightKey.self,
                                                   value: geo.size.height)
                        }
                    )
                    .background(UserScrollWatcher { model.userScrolledResult = true })
                    .frame(minHeight: model.steadyHeight.held, alignment: .top)
                    .id(Self.page)
                }
                .frame(width: resultWidth, height: resultHeight)
                // Report the measured natural height to the panel (it clamps against
                // the popup's screen + re-fits the window). This is what makes a
                // one-shot/error result grow too, not just streaming deltas.
                .onPreferenceChange(ResultContentHeightKey.self) { model.contentMeasured($0) }
                // Follow the answer at its bottom as it grows — until the user
                // scrolls: then the page stays where they put it. Not animated: text
                // arrives faster than an animation runs, and each new one started
                // from an old position, so the page jumped back before every step
                // (up to 110 pt, 2026-12-30).
                .onChange(of: text) { _ in
                    guard !model.userScrolledResult else { return }
                    proxy.scrollTo(Self.page, anchor: .bottom)
                }
                // A comparison is read from the top, unlike a streaming answer
                // followed at its bottom — so is the result it switches to.
                .onChange(of: model.comparison) { _ in
                    guard !model.userScrolledResult else { return }
                    proxy.scrollTo(Self.page, anchor: .top)
                }
                // The user's own switch between the two views, so it always applies.
                .onChange(of: model.compareView) { _ in proxy.scrollTo(Self.page, anchor: .top) }
            }
            if !model.pluginButtons.isEmpty {
                PluginButtonsRow(buttons: model.pluginButtons).frame(width: resultWidth)
            }
            if let next = model.next { NextStepsRow(model: model, offer: next, width: resultWidth) }
        }
        .padding(ResultTextStyle.insets)
    }

    /// The result scroll area's height. OFF (default): exactly today's fixed
    /// `resultFixedHeight`. ON: the panel-computed clamped height (which already
    /// accounts for the popup's screen + min/max), falling back to the fixed height
    /// until the first measurement lands — beyond the cap the content scrolls.
    private var resultHeight: CGFloat {
        guard model.autoExpandHeight else { return resultFixedHeight }
        return model.resultContentHeight ?? resultFixedHeight
    }

    /// All of the scrolled content, to scroll to its top or its bottom.
    private static let page = "popbar.result.page"
}

// MARK: - Comparison

/// A `compare` result (issue #12): the selection, dimmed, with what the result
/// no longer has marked in red, above the result with what it added marked in
/// green. Plain text, not Markdown — this is exactly what Replace writes.
private struct ComparisonView: View {
    let comparison: TextDiff.Comparison
    let fontSize: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            caption(L("popbar.compare.original"))
            Text(attributed(comparison.original, mark: .removed))
                .opacity(0.78)
            Divider().padding(.vertical, 4)
            caption(L("popbar.compare.revised"))
            Text(attributed(comparison.revised, mark: .added))
        }
        .font(.system(size: fontSize))
        .lineSpacing(fontSize * ResultTextStyle.lineSpacingEm)
        .foregroundStyle(Color.primary.opacity(ResultTextStyle.inkOpacity))
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.bottom, 6)
    }

    private enum Mark { case removed, added }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
    }

    private func attributed(_ segments: [TextDiff.Segment], mark: Mark) -> AttributedString {
        var out = AttributedString()
        for segment in Self.trimmingEnds(segments) {
            var run = AttributedString(segment.text)
            if segment.changed {
                switch mark {
                case .removed:
                    run.foregroundColor = Color(nsColor: .systemRed)
                    run.backgroundColor = Color(nsColor: .systemRed).opacity(0.16)
                case .added:
                    run.backgroundColor = Color(nsColor: .systemGreen).opacity(0.26)
                }
            }
            out += run
        }
        return out
    }

    /// The segments without whitespace at the very start and end. A selection
    /// made by triple-clicking ends in a line break, which would otherwise draw
    /// as an empty line under the original and push the divider down.
    static func trimmingEnds(_ segments: [TextDiff.Segment]) -> [TextDiff.Segment] {
        var out = segments
        while let first = out.first {
            let text = String(first.text.drop(while: \.isWhitespace))
            if text.isEmpty { out.removeFirst() } else { out[0].text = text; break }
        }
        while let last = out.last {
            var text = last.text
            while text.last?.isWhitespace == true { text.removeLast() }
            if text.isEmpty { out.removeLast() } else { out[out.count - 1].text = text; break }
        }
        return out
    }
}

/// Reports the result content's natural height up to the parent so the panel can
/// size to fit it when auto-expand is ON. Takes the max of reported values within
/// a layout pass (only one probe exists, so this is effectively a pass-through).
struct ResultContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

// MARK: - Markdown image provider

/// Renders nothing for Markdown images. The PopBar result is untrusted LLM
/// output, so we must NOT let MarkdownUI's default provider auto-fetch remote
/// images (a prompt-injected `![](https://tracker/pixel)` would otherwise turn
/// merely displaying the result into an arbitrary network request).
private struct NoRemoteImageProvider: ImageProvider {
    func makeImage(url: URL?) -> some View { EmptyView() }
}

/// A single capsule action button: icon over a tiny caption. The WHOLE tile
/// hit-tests (`.contentShape(Rectangle())`), not just the glyph.
///
/// Marked the way the Liquid ring marks a slice: no fill behind the hovered
/// button, its icon and name take the brand gradient instead.
private struct CapsuleActionButton: View {
    let action: PopBarActionConfig
    let model: PopBarPanelModel
    /// "Recommended" with one clear favourite: the button carries its name and
    /// a click runs it. Pointing at it still shows them all.
    let headline: PopBarActionConfig?
    let iconSize: Double
    let labelSize: Double
    /// Watched so the ink follows a dark/light switch (see `SystemDarkMode`).
    @ObservedObject private var darkMode = SystemDarkMode.shared
    @State private var hovering = false
    /// This button's frame in the hosting view, kept current so a group's
    /// dropdown can be placed under it.
    @State private var frame: CGRect = .zero

    private var isGroup: Bool { action.hasChildren }
    /// "Recommended" with something in it is lit, and pale with nothing.
    private var isLit: Bool { action.isSuggestGroup && action.hasChildren }
    private var isIdle: Bool { action.isSuggestGroup && !action.hasChildren }

    /// The tile grows with its contents. At the default sizes (15 / 9) it is the
    /// 52 × 40 tile the bar always had.
    private var tileWidth: CGFloat { 52 * max(iconSize / 15, labelSize / 9) }
    private var iconSlot: CGFloat { iconSize * 1.2 }
    private var tileHeight: CGFloat { iconSlot + 3 + labelSize * 1.25 + 7.75 }

    var body: some View {
        Button {
            // A group that only unfolds answers a click by opening its dropdown;
            // one that is an action too runs it (issue #16).
            if let headline {
                model.onAction?(headline)
            } else if action.kind != .group {
                model.onAction?(action)
            } else if isGroup {
                model.onGroupHover?(action, frame)
            }
        } label: {
            VStack(spacing: 3) {
                // Fixed-height icon slot. SF Symbols have different glyph bounding
                // boxes (magnifyingglass vs lightbulb vs "Aa"/textformat), so a
                // plain centered VStack let a taller icon push BOTH itself up and
                // the caption down — the "高低不一" the bar showed. Pinning the
                // icon's vertical band keeps every icon at the same position and
                // every caption on the same baseline, independent of the glyph.
                // An app's own icon says more than the sparkles.
                ActionIconView(headline?.iconImage?.hasPrefix(AppIconStore.prefix) == true ? headline ?? action : action, size: iconSize)
                    .frame(height: iconSlot)
                HStack(spacing: 2) {
                    Text(headline?.title ?? action.title)
                        .font(.system(size: labelSize, weight: hovering || isLit ? .semibold : .medium))
                        .lineLimit(1)
                    // Marks a group: it opens a dropdown rather than running.
                    if isGroup {
                        Image(systemName: "chevron.down")
                            .font(.system(size: labelSize * 0.67, weight: .bold))
                            .opacity(0.7)
                    }
                }
            }
            .foregroundStyle(LiquidInk.glyph(hot: (hovering && !isIdle) || isLit, dark: darkMode.isDark))
            .opacity(isIdle ? 0.35 : 1)
            .padding(.horizontal, isLit ? 6 : 0)
            // "Recommended" may carry the name of any action, so it is as wide as
            // that name. It is always bold, so pointing at it does not widen it.
            .frame(minWidth: tileWidth, maxWidth: isLit ? max(tileWidth, 170) : tileWidth)
            .fixedSize(horizontal: isLit, vertical: false)
            .frame(height: tileHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(GeometryReader { geo in
            Color.clear
                .onAppear { frame = geo.frame(in: .global) }
                .onChange(of: geo.frame(in: .global)) { newFrame in
                    frame = newFrame
                    // The pointer can already be resting on a group when the bar
                    // appears, before its frame was known — open it now, since no
                    // new hover event will come.
                    if hovering, isGroup, newFrame != .zero { model.onGroupHover?(action, newFrame) }
                }
        })
        // Recommendations that arrive while the pointer waits on the button.
        .onChange(of: action.hasChildren) { has in
            if has, hovering, action.isSuggestGroup { model.onGroupHover?(action, frame) }
        }
        .onHover { inside in
            hovering = inside
            if inside { model.onEngage?() }
            if action.isSuggestGroup, isGroup { model.isPointingAtSuggestions = inside }
            if isGroup {
                if inside { model.onGroupHover?(action, frame) } else { model.onGroupHoverEnd?(action.id) }
            } else if inside {
                model.onPlainHover?()
            }
        }
        // A group's name is on the button already, and a tooltip would sit on
        // top of its dropdown.
        .help(isGroup ? "" : isIdle ? L("suggest.group.empty") : action.title)
    }
}

/// The Liquid style's ink, shared by the ring and the capsule so the two match:
/// dark navy (light mode) or near-white (dark mode) at rest, the app icon's
/// gradient when hovered.
///
/// Dark mode is read from the raw OS setting rather than the view's colour
/// scheme; see `SystemDarkMode` for why.
enum LiquidInk {
    static var isDark: Bool { SystemDarkMode.shared.isDark }

    /// How dark the black scrim over the glass is in dark mode, on the ring, its
    /// second ring, the capsule bar and the capsule's dropdowns alike. Was 0.34
    /// until 2026-12-11; raised when the capsule's glass was pinned light (which
    /// made the dark bar paler than it had been) because the user wanted it darker.
    static let darkScrimOpacity = 0.45

    /// The app icon's own gradient (`scripts/make-icon.py`: #2563EB above, #06B6D4
    /// below, leaning slightly right). Lifted a step in dark mode so it reads on the
    /// dark glass.
    static func brandColors(dark: Bool = isDark) -> (top: Color, bottom: Color) {
        dark
            ? (Color(red: 0.376, green: 0.647, blue: 0.980), Color(red: 0.133, green: 0.827, blue: 0.933))   // #60A5FA → #22D3EE
            : (Color(red: 0.145, green: 0.388, blue: 0.922), Color(red: 0.024, green: 0.714, blue: 0.831))   // #2563EB → #06B6D4
    }

    static func brandGradient(dark: Bool = isDark) -> LinearGradient {
        let c = brandColors(dark: dark)
        return LinearGradient(colors: [c.top, c.bottom], startPoint: .top, endPoint: UnitPoint(x: 0.35, y: 1))
    }

    static func glyph(hot: Bool, dark: Bool = isDark) -> AnyShapeStyle {
        if hot { return AnyShapeStyle(brandGradient(dark: dark)) }
        return AnyShapeStyle(dark ? Color.white.opacity(0.92) : Color(red: 0.17, green: 0.21, blue: 0.27))
    }
}

/// Whether the system is in dark mode, as something SwiftUI can watch.
///
/// Read from the raw OS setting (`AppleInterfaceStyle`), NOT SwiftUI's
/// `colorScheme` nor the window's `effectiveAppearance`: on macOS 26 Liquid Glass
/// promotes the popup window to a light "glass" appearance, which flips both of
/// those to light even while the system is dark.
///
/// It has to be WATCHED, not just read. The capsule's panel and its dropdown are
/// built once and reused, and SwiftUI only re-runs a view whose inputs changed. A
/// plain read inside `body` therefore kept whatever value each view first saw:
/// after the system switched appearance on its own schedule (2026-12-11), the
/// bar's backdrop kept the old dark scrim, each button kept its old ink until it
/// was hovered (so a bar showed light and dark buttons side by side), and the
/// dropdown drew new ink on an old backdrop — dark text on a scrimmed, grey panel.
/// Every view that picks colours from this observes it, so a switch repaints all
/// of them at once, even while the popup is on screen.
///
/// Main thread only.
final class SystemDarkMode: ObservableObject {
    static let shared = SystemDarkMode()

    @Published private(set) var isDark = SystemDarkMode.read()

    private init() {
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil, queue: .main
        ) { [weak self] _ in
            self?.refresh()
        }
    }

    /// Re-read the setting. Also called before a popup shows, in case the
    /// notification was missed.
    func refresh() {
        let now = Self.read()
        if now != isDark { isDark = now }
    }

    private static func read() -> Bool {
        UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
    }
}

/// The capsule bar's (and its dropdown's) backdrop: the Liquid ring's material on
/// a rounded rectangle — system Liquid Glass with no outline, plus the ring's dark
/// scrim in dark mode so light glyphs read on any backdrop. Older systems get the
/// frost, also without an outline.
struct LiquidBarBackground: View {
    var cornerRadius: CGFloat
    /// The optional very thin outline (`capsule.border`): a 0.5 pt line, faint
    /// enough to sit with the ring's hairline dividers rather than frame the bar.
    var bordered = false
    @ObservedObject private var darkMode = SystemDarkMode.shared

    var body: some View {
        ZStack {
            // Pinned light, like the ring's glass: in a dark appearance Liquid
            // Glass gets darker the taller it is, so a 2-row dropdown and a 9-row
            // one came out visibly different greys next to the same bar
            // (measured 2026-12-11 on one white page: bar and 2 rows ≈ 135, 3+
            // rows ≈ 100). Light glass is the same at every size; dark mode is
            // the scrim below, as on the ring.
            GlassPanelBackground(cornerRadius: cornerRadius, bordered: false, pinnedLight: true)
            if darkMode.isDark {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.black.opacity(LiquidInk.darkScrimOpacity))
                    .allowsHitTesting(false)
            }
            if bordered {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(darkMode.isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.12),
                                  lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// Copy, shared by the result panel and the reading window: copies, shows a
/// check for a moment, and leaves the window open.
struct CopyButton: View {
    let copy: () -> Void
    @State private var copied = false

    var body: some View {
        ChromeButton(symbol: copied ? "checkmark" : "doc.on.doc", help: L("popbar.copy.result")) {
            copy()
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
        }
    }
}

/// The one small icon button used for pin / copy / close, so they all read as a
/// single family. Whole frame hit-tests; subtle hover + active states.
struct ChromeButton: View {
    let symbol: String
    let help: String
    var active: Bool = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(active ? Color.accentColor : .secondary)
                .frame(width: 24, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(active ? Color.accentColor.opacity(0.15)
                                     : (hovering ? Color.primary.opacity(0.10) : Color.clear))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// How result text is set, shared by the text result and the reading window so
/// the two stay alike: ink a little softer than pure black/white, and roomier
/// lines — about 1.4× the font size, the usual range for short UI reading
/// (articles run 1.6–1.8×; system UI text ~1.25×). Dense black text on glass
/// read as bold; 1.6× (tried first) looked too loose for a popup.
///
/// Paragraphs are set clearly further apart than lines. With lines at 1.45×
/// and paragraphs only 6 pt apart, a new paragraph looked like one more line
/// (2026-12-06), so lines came in a little and paragraphs went out.
enum ResultTextStyle {
    /// Was 0.88 until 2026-12-06: grey text on grey glass read as faint and
    /// tired the eyes over a long translation.
    static let inkOpacity = 0.92
    /// Extra space between lines, as a fraction of the font size (the fonts'
    /// own line height is about 1.18×). Was 0.27 until 2026-12-06.
    static let lineSpacingEm = 0.22
    /// Space between paragraphs of the Markdown result, as a fraction of the
    /// font size: about 10 pt at the default 13 pt, against about 3 pt between
    /// lines. Was a fixed 6 pt until 2026-12-06.
    static let paragraphSpacingEm = 0.75
    /// Space between list items, as a fraction of the font size: about 6 pt
    /// at 14 pt, between the line gap (3 pt) and the paragraph gap (10 pt).
    static let listItemSpacingEm = 0.45
    /// Space around the panel's content. The toolbar buttons are 24×22 with an
    /// ~11 pt glyph, so they already sit ~6 pt inside this.
    static let insets = EdgeInsets(top: 6, leading: 8, bottom: 10, trailing: 8)
}

/// The result panel's backdrop: macOS 26 Liquid Glass (the same material as
/// the wheel), or the frosted blur on older systems and toolchains.
///
/// AppKit's `NSGlassEffectView` rather than SwiftUI's `.glassEffect`: the panel
/// is dragged by its background, which only works when the view under the
/// mouse says `mouseDownCanMoveWindow`. SwiftUI's glass puts in a view that
/// refuses, and the panel stopped moving (2026-09-29).
struct GlassPanelBackground: View {
    var cornerRadius: CGFloat
    /// The pre-macOS-26 frost's hairline outline. Liquid Glass has none either way.
    var bordered: Bool = true
    /// Draw the glass in the light appearance whatever the system's (Liquid
    /// Glass only). See `LiquidBarBackground`.
    var pinnedLight: Bool = false

    var body: some View {
        // `NSGlassEffectView` only exists in the macOS 26 SDK, so it is gated at
        // compile time as well as at run time (see WheelActionsView).
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            DraggableGlass(cornerRadius: cornerRadius, pinnedLight: pinnedLight)
        } else {
            VisualEffectBlur(cornerRadius: cornerRadius, bordered: bordered)
        }
        #else
        VisualEffectBlur(cornerRadius: cornerRadius, bordered: bordered)
        #endif
    }
}

#if compiler(>=6.2)
@available(macOS 26.0, *)
private struct DraggableGlass: NSViewRepresentable {
    var cornerRadius: CGFloat
    var pinnedLight = false

    final class GlassView: NSGlassEffectView {
        override var mouseDownCanMoveWindow: Bool { true }
    }

    func makeNSView(context: Context) -> GlassView {
        let view = GlassView()
        view.style = .regular
        view.cornerRadius = cornerRadius
        view.appearance = pinnedLight ? NSAppearance(named: .aqua) : nil
        return view
    }

    func updateNSView(_ view: GlassView, context: Context) {
        view.cornerRadius = cornerRadius
        view.appearance = pinnedLight ? NSAppearance(named: .aqua) : nil
    }
}
#endif

/// `NSVisualEffectView` blur, with rounded corners + a hairline border masked at
/// the layer level so the edge is crisp (no SwiftUI-shadow feathering). Reused by
/// the wheel presentation (`bordered: false`, then SwiftUI-masked to a ring).
struct VisualEffectBlur: NSViewRepresentable {
    var cornerRadius: CGFloat
    /// The wheel masks this to an annulus, so a rectangular border would just leave
    /// stray clipped edges — it turns the border off.
    var bordered: Bool = true

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .menu
        view.blendingMode = .behindWindow
        view.state = .active
        view.wantsLayer = true
        view.layer?.cornerRadius = cornerRadius
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        view.layer?.borderWidth = bordered ? 0.5 : 0
        view.layer?.borderColor = NSColor.separatorColor.cgColor
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.layer?.borderWidth = bordered ? 0.5 : 0
        nsView.layer?.borderColor = NSColor.separatorColor.cgColor
    }
}
