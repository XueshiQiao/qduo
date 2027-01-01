import AppKit
import SwiftUI

/// The box a plugin's question is answered in (`qduo.ui.input`).
///
/// An `NSTextView` and not SwiftUI's `TextEditor`: Return has to send and
/// Shift-Return to start a new line, and a Return that ends an input method's
/// composition must do neither. AppKit asks the view for a command only once
/// the input method has let the key through, and SwiftUI has no such place
/// before macOS 14. It also takes the focus by itself: nobody should have to
/// click into the only box there is.
struct PromptTextBox: NSViewRepresentable {
    let initialText: String
    let placeholder: String
    let isMultiline: Bool
    let onChange: (String) -> Void
    let onSend: () -> Void
    let onCancel: () -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let textView = PromptTextView.make(isMultiline: isMultiline)
        textView.string = initialText
        textView.placeholder = placeholder
        let scrollView = NSScrollView()
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        connect(textView)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        (scrollView.documentView as? PromptTextView).map(connect)
    }

    private func connect(_ textView: PromptTextView) {
        textView.onChange = onChange
        textView.onSend = onSend
        textView.onCancel = onCancel
    }
}

final class PromptTextView: NSTextView {
    var onChange: ((String) -> Void)?
    var onSend: (() -> Void)?
    var onCancel: (() -> Void)?
    var placeholder = ""
    private var isMultiline = true
    /// Of the key being handled, as it came in here: a command does not say
    /// which modifiers it was typed with.
    private var isShiftDown = false

    static func make(isMultiline: Bool) -> PromptTextView {
        let textView = PromptTextView(frame: .zero)
        textView.isMultiline = isMultiline
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.font = .systemFont(ofSize: 13)
        textView.textColor = .labelColor
        textView.insertionPointColor = .labelColor
        textView.textContainerInset = NSSize(width: 4, height: 6)
        // What is typed is a question for a program: quotes and dashes stay as typed.
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        return textView
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
    }

    /// The popup is moved by dragging its background; text is selected instead.
    override var mouseDownCanMoveWindow: Bool { false }

    override func keyDown(with event: NSEvent) {
        isShiftDown = event.modifierFlags.contains(.shift)
        super.keyDown(with: event)
    }

    override func doCommand(by selector: Selector) {
        switch selector {
        case #selector(insertNewline(_:)):
            if isMultiline && isShiftDown { insertNewlineIgnoringFieldEditor(nil) } else { onSend?() }
        case #selector(insertNewlineIgnoringFieldEditor(_:)), #selector(insertLineBreak(_:)):   // ⌥↩, ⌃↩
            if isMultiline { insertNewlineIgnoringFieldEditor(nil) } else { onSend?() }
        case #selector(cancelOperation(_:)):
            onCancel?()
        default:
            super.doCommand(by: selector)
        }
    }

    override func didChangeText() {
        super.didChangeText()
        onChange?(string)
        needsDisplay = true   // the placeholder comes and goes with the text
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText(), !placeholder.isEmpty else { return }
        let origin = NSPoint(x: textContainerInset.width + (textContainer?.lineFragmentPadding ?? 0), y: textContainerInset.height)
        (placeholder as NSString).draw(at: origin, withAttributes: [
            .font: font ?? .systemFont(ofSize: 13), .foregroundColor: NSColor.placeholderTextColor,
        ])
    }
}
