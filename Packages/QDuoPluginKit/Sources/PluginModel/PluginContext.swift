import Foundation

/// What a plugin receives with each call: the selection and the context fields it
/// was granted (docs/plugin-system.html, section 5, "输入").
public struct PluginContext: Equatable, Sendable {
    public enum Trigger: String, Sendable, CaseIterable {
        case selection, hotkey, ocr, url, button, cli
    }

    public var text: String
    public var textTruncated: Bool
    public var trigger: Trigger
    public var modifiers: [String]
    public var locale: String

    public var html: String?
    public var rtf: String?
    public var links: Links?
    public var app: App?
    public var browser: Browser?
    public var paths: [String]?
    /// PNG, base64.
    public var screenshot: String?

    public struct Links: Equatable, Sendable {
        public var inText: [String]
        /// The address QDuo already resolved for the selection, if any.
        public var associated: String?
        public init(inText: [String], associated: String?) { self.inText = inText; self.associated = associated }
    }
    public struct App: Equatable, Sendable {
        public var bundleID: String
        public var name: String
        public var windowTitle: String?
        public init(bundleID: String, name: String, windowTitle: String?) {
            self.bundleID = bundleID; self.name = name; self.windowTitle = windowTitle
        }
    }
    public struct Browser: Equatable, Sendable {
        public var url: String
        public var title: String?
        public init(url: String, title: String?) { self.url = url; self.title = title }
    }

    public init(text: String, trigger: Trigger, modifiers: [String] = [], locale: String) {
        self.text = text
        self.textTruncated = false
        self.trigger = trigger
        self.modifiers = modifiers
        self.locale = locale
    }

    /// A copy holding only the fields `granted` allows; everything else is nil.
    public func filtered(by granted: Set<ContextField>) -> PluginContext { unimplemented() }

    /// The text cut to at most `maxBytes` of UTF-8, never inside a character
    /// (grapheme cluster), with `textTruncated` set when anything was cut.
    public func truncatingText(toUTF8Bytes maxBytes: Int) -> PluginContext { unimplemented() }

    /// The JSON sent as `context` in `action.run`. Absent fields are left out,
    /// not written as null.
    public var json: JSONValue { unimplemented() }
}
