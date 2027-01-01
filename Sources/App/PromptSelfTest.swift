#if DEBUG
import AppKit
import ApplicationServices

/// `--prompt-selftest` (Debug builds only; run it with scripts/prompt-selftest.py).
///
/// A plugin's input box in real popups. Whether keys reach it is between AppKit
/// and the window server and cannot be read off the code: it shipped with a box
/// nobody could type into, and every check passed, because `cli plugin run`
/// answers the question itself.
///
/// The popups are invisible, but while one asks, the keyboard is QDuo's: what
/// the user types in those two seconds would land here. So it is run by hand,
/// with a word to the user first. The keys are made up and handed to the window
/// inside this process; none is posted to the system.
@MainActor
enum PromptSelfTest {
    private static var failures = 0

    static func run(state: AppState) {
        Task { @MainActor in
            await steps(llm: state.llm)
            print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
            exit(failures == 0 ? 0 : 1)
        }
    }

    private static func check(_ isRight: Bool, _ what: String, _ detail: @autoclosure () -> String = "") {
        if !isRight { failures += 1 }
        print((isRight ? "PASS  " : "FAIL  ") + what + (isRight ? "" : "  — " + detail()))
    }

    private static func pause(_ milliseconds: UInt64) async { try? await Task.sleep(nanoseconds: milliseconds * 1_000_000) }

    /// The app the next key goes to, which is not always the active one.
    private static func keyboardOwner() -> pid_t? {
        var value: CFTypeRef?
        let system = AXUIElementCreateSystemWide()
        guard AXUIElementCopyAttributeValue(system, kAXFocusedApplicationAttribute as CFString, &value) == .success, let value else { return nil }
        var owner: pid_t = 0
        return AXUIElementGetPid(value as! AXUIElement, &owner) == .success ? owner : nil
    }

    private static func press(_ characters: String, code: UInt16 = 0, _ flags: NSEvent.ModifierFlags = []) {
        guard let window = NSApp.keyWindow,
              let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, characters: characters,
                                           charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else { return }
        NSApp.sendEvent(event)
    }

    private static func open(_ windows: PopBarWindowManager) async -> PopBarSession {
        let anchor = CGPoint(x: NSScreen.main?.frame.midX ?? 400, y: NSScreen.main?.frame.midY ?? 400)
        windows.showTransient(text: "selected", url: nil, anchor: anchor, actions: [], applyConditions: false)
        let session = windows.transientForSelfTest
        session.panel.hideForSelfTest()
        await pause(150)
        return session
    }

    private static func ask(_ session: PopBarSession, _ answered: @escaping (String) -> Void = { _ in }) async {
        session.showPluginPanel()
        session.panel.model.pluginPrompt = PluginPrompt(kind: .input(title: "t", placeholder: "p", multiline: true), input: { text, _ in answered(text) }, cancel: {})
        session.panel.applyPhase(.result(""))
        await pause(250)
    }

    private static func steps(llm: LLMService) async {
        let activeApp = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let ownerBefore = keyboardOwner()
        let windows = PopBarWindowManager(llm: llm)
        defer { windows.closeAll() }

        var session = await open(windows)
        check(!session.panel.hasKeyboard, "a popup with actions leaves the keyboard alone")
        var answer: String?
        await ask(session) { answer = $0 }
        check(session.panel.hasKeyboard, "one that asks for text has it")
        check(NSWorkspace.shared.frontmostApplication?.processIdentifier == activeApp, "and the other app stays the active one")
        check(NSApp.keyWindow?.firstResponder is PromptTextView, "the box has the focus with no click", "\(String(describing: NSApp.keyWindow?.firstResponder))")
        press("h"); press("i")
        press("\r", code: 36, .shift)
        press("!")
        check(session.panel.model.pluginPrompt?.typedText == "hi\n!", "keys and Shift-Return land in it", "\(String(describing: session.panel.model.pluginPrompt?.typedText))")
        press("\r", code: 36)
        session.panel.model.pluginPrompt = nil   // what the view does once answered; said again in case it is late
        await pause(250)
        check(answer == "hi\n!", "Return sends it", "\(String(describing: answer))")
        check(!session.panel.hasKeyboard && session.panel.isVisible, "the keyboard is given back and the popup stays")
        let ownerAfter = keyboardOwner()
        check(ownerBefore == nil || ownerAfter == ownerBefore, "to the app that had it", "\(String(describing: ownerBefore)) → \(String(describing: ownerAfter))")

        session = await open(windows)
        await ask(session)
        windows.dismissOnOutsideClick(isScroll: true)
        check(session.panel.isVisible, "scrolling the page keeps an empty box")
        windows.dismissOnOutsideClick()
        check(!session.panel.isVisible, "a click elsewhere closes it")

        session = await open(windows)
        await ask(session)
        press("x")
        windows.dismissOnOutsideClick()
        check(session.panel.isVisible && session.holdsTypedText, "with something typed a click elsewhere does not")
        let next = await open(windows)
        check(next !== session && session.panel.isVisible && session.holdsTypedText, "nor does the next selection")
        session.panel.model.pluginPrompt = nil
        windows.dismissOnOutsideClick()
        check(!session.panel.isVisible, "once answered it closes like any other")
    }
}
#endif
