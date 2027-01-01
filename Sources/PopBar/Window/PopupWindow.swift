import AppKit

/// The popup's window: it takes the keyboard only while it asks for text.
///
/// A panel without a title bar cannot take the keyboard at all unless it says
/// so (`canBecomeKey` was false, measured), and for everything else the popup
/// does that is right: the keyboard stays with the app the text was selected in.
/// But a plugin's input box (`qduo.ui.input`) was dead in it. Every key went to
/// the app behind, where the input monitor took it for typing elsewhere and
/// closed the popup.
///
/// The panel is non-activating, so even then the other app stays the active one:
/// only the keys come here.
final class PopupWindow: NSPanel {
    private(set) var takesKeyboard = false

    override var canBecomeKey: Bool { takesKeyboard }

    func takeKeyboard() {
        takesKeyboard = true
        makeKey()
    }

    /// Gives the keys back to the app in front. A window that is key stays so
    /// until another one takes over or it leaves the screen, so it leaves and
    /// comes back in one turn of the run loop, which draws nothing in between.
    func giveKeyboardBack() {
        takesKeyboard = false
        guard isKeyWindow else { return }
        let usualAnimation = animationBehavior
        animationBehavior = .none
        orderOut(nil)
        orderFrontRegardless()
        animationBehavior = usualAnimation
    }
}
