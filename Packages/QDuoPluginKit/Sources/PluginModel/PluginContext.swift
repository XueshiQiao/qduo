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
    public func filtered(by granted: Set<ContextField>) -> PluginContext {
        var c = self
        if !granted.contains(.richText) { c.html = nil; c.rtf = nil }
        if !granted.contains(.links) { c.links = nil }
        if !granted.contains(.app) { c.app = nil }
        if !granted.contains(.browser) { c.browser = nil }
        if !granted.contains(.paths) { c.paths = nil }
        if !granted.contains(.screenshot) { c.screenshot = nil }
        return c
    }

    /// The text cut to at most `maxBytes` of UTF-8, never inside a character
    /// (grapheme cluster), with `textTruncated` set when anything was cut.
    public func truncatingText(toUTF8Bytes maxBytes: Int) -> PluginContext {
        guard text.utf8.count > maxBytes else { return self }
        var c = self
        var used = 0
        var end = text.startIndex
        for character in text {
            let size = character.utf8.count
            if used + size > maxBytes { break }
            used += size
            end = text.index(after: end)
        }
        c.text = String(text[..<end])
        c.textTruncated = true
        return c
    }

    /// The JSON sent as `context` in `action.run`. Absent fields are left out,
    /// not written as null.
    public var json: JSONValue {
        var o: [String: JSONValue] = [
            "text": .string(text), "textTruncated": .bool(textTruncated), "trigger": .string(trigger.rawValue),
            "modifiers": .array(modifiers.map(JSONValue.string)), "locale": .string(locale),
        ]
        if let html { o["html"] = .string(html) }
        if let rtf { o["rtf"] = .string(rtf) }
        if let links {
            var l: [String: JSONValue] = ["inText": .array(links.inText.map(JSONValue.string))]
            if let associated = links.associated { l["associated"] = .string(associated) }
            o["links"] = .object(l)
        }
        if let app {
            var a: [String: JSONValue] = ["bundleID": .string(app.bundleID), "name": .string(app.name)]
            if let title = app.windowTitle { a["windowTitle"] = .string(title) }
            o["app"] = .object(a)
        }
        if let browser {
            var b: [String: JSONValue] = ["url": .string(browser.url)]
            if let title = browser.title { b["title"] = .string(title) }
            o["browser"] = .object(b)
        }
        if let paths { o["paths"] = .array(paths.map(JSONValue.string)) }
        if let screenshot { o["screenshot"] = .string(screenshot) }
        return .object(o)
    }
}
