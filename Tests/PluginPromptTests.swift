import AppKit
import XCTest

/// What can be said about a plugin's input box without a window on screen. That
/// the keys really reach it is scripts/prompt-selftest.py's to show.
final class PluginPromptTests: XCTestCase {

    private struct Box {
        let view: PromptTextView
        /// Never on screen, so it never has the keyboard.
        let window: NSWindow
        var sentCount = 0, cancelledCount = 0
    }
    private var box: Box!

    private func makeBox(isMultiline: Bool) {
        let view = PromptTextView.make(isMultiline: isMultiline)
        view.frame = NSRect(x: 0, y: 0, width: 200, height: 60)
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        box = Box(view: view, window: window)
        view.onSend = { [unowned self] in box.sentCount += 1 }
        view.onCancel = { [unowned self] in box.cancelledCount += 1 }
    }

    private func press(_ characters: String, code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws {
        box.view.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: box.window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)))
    }

    func testReturnSendsAndShiftReturnStartsALine() throws {
        makeBox(isMultiline: true)
        box.view.insertText("a", replacementRange: NSRange(location: NSNotFound, length: 0))
        try press("\r", code: 36, .shift)
        XCTAssertEqual(box.view.string, "a\n")
        XCTAssertEqual(box.sentCount, 0)
        try press("\r", code: 36)
        XCTAssertEqual(box.view.string, "a\n", "the one that sends is not a new line, Shift having been down before")
        XCTAssertEqual(box.sentCount, 1)
    }

    func testABoxOfOneLineOnlySends() throws {
        makeBox(isMultiline: false)
        try press("\r", code: 36)
        try press("\r", code: 36, .shift)
        try press("\r", code: 36, .option)
        XCTAssertEqual(box.view.string, "")
        XCTAssertEqual(box.sentCount, 3)
    }

    func testEscapeCancels() {
        makeBox(isMultiline: true)
        box.view.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertEqual(box.cancelledCount, 1)
        XCTAssertEqual(box.sentCount, 0)
    }

    func testEveryChangeIsToldAndTextStaysAsTyped() {
        makeBox(isMultiline: true)
        var toldText = ""
        box.view.onChange = { toldText = $0 }
        box.view.insertText("\"it's\" -- 这个", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(toldText, "\"it's\" -- 这个")
    }

    func testOnlyTypedWordsKeepAWindowOpen() {
        let input = PluginPrompt(kind: .input(title: nil, placeholder: nil, multiline: true), cancel: {})
        XCTAssertTrue(input.asksForText)
        XCTAssertFalse(input.holdsTypedText)
        input.typedText = " \n"
        XCTAssertFalse(input.holdsTypedText)
        input.typedText = "why"
        XCTAssertTrue(input.holdsTypedText)
        let list = PluginPrompt(kind: .choose(title: nil, items: [], multiple: false), cancel: {})
        list.typedText = "why"
        XCTAssertFalse(list.asksForText || list.holdsTypedText)
    }

    func testAnAnswerBringsThePickedItems() {
        let twoItems: [(title: String, subtitle: String?)] = [("a", nil), ("b", "more")]
        var answer: (text: String, picked: [Int])?
        let prompt = PluginPrompt(kind: .input(title: nil, placeholder: nil, multiline: true),
                                  menus: [.init(title: "P", items: twoItems, picked: 0), .init(title: "W", items: twoItems, picked: 1)],
                                  input: { answer = ($0, $1) }, cancel: {})
        prompt.menus[0].picked = 1
        prompt.answer("why")
        XCTAssertEqual(answer?.text, "why")
        XCTAssertEqual(answer?.picked, [1, 1])
    }

    func testThePopupLeavesTheKeyboardAloneUntilItAsksForText() {
        let window = PopupWindow(contentRect: .zero, styleMask: [.fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: true)
        XCTAssertFalse(window.canBecomeKey)
    }
}
