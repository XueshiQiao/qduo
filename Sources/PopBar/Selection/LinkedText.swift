import Foundation

/// The selection with the links it had on the page, for an AI action whose
/// result is shown in the panel (2026-12-06).
///
/// When text is copied out of a browser, the clipboard holds the page's HTML as
/// well as the plain text. From that HTML this builds the text the model is
/// sent, with each link written as `[words](1)`: the link's words in Markdown
/// brackets and a number in place of its address. The model keeps the markup
/// around the words it translates; the numbers are turned back into the real
/// addresses only for showing the result (`resolve`). The addresses themselves
/// never go to the model, so it cannot get one wrong, and they cost no tokens.
///
/// The same pass drops text a page hides from sight but leaves in for screen
/// readers — "(opens in a new window)" inside a link — which otherwise came
/// back translated, five times in one article.
///
/// Built only when the HTML says the same thing as the plain text (`fromHTML`
/// checks); anything else falls back to the plain text, as before.
struct LinkedText: Equatable {
    /// The text for the model: paragraphs separated by a blank line, links as
    /// `[words](n)`.
    let markdown: String
    /// `urls[n - 1]` is the address behind `[words](n)`.
    let urls: [URL]

    /// Added to an AI action's own instructions when the text it is sent has links.
    static let promptNote = """


        The user's text may contain links written as [words](1), where the number \
        stands for a web address. In your reply, wherever you translate, quote or \
        restate those words, keep them in the same [words](number) form with the \
        same number, and translate the words inside the brackets as usual. Do not \
        add links of your own and do not mention the numbers.
        """

    // MARK: - Building

    /// Builds the text from copied HTML. Returns nil when the HTML has neither a
    /// link nor hidden text (the plain text says it all), or when its visible and
    /// hidden text together do not match `plain` letter for letter — then the
    /// HTML is not the same selection, or this reader got it wrong.
    static func fromHTML(_ data: Data, plain: String) -> LinkedText? {
        guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
        else { return nil }
        var reader = HTMLReader()
        reader.read(html)
        guard !reader.urls.isEmpty || reader.droppedHidden else { return nil }
        let plainLetters = letters(plain)
        guard plainLetters == reader.allLetters || plainLetters == reader.visibleLetters else { return nil }
        let markdown = reader.markdown()
        guard !markdown.isEmpty else { return nil }
        return LinkedText(markdown: markdown, urls: reader.urls)
    }

    static func fromHTML(_ html: String, plain: String) -> LinkedText? {
        fromHTML(Data(html.utf8), plain: plain)
    }

    /// Everything but whitespace: what two renderings of one text agree on.
    static func letters(_ text: String) -> String {
        String(text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }
                   .map(Character.init))
    }

    // MARK: - The model's reply

    /// The model's reply with `[words](n)` turned into a link to the n-th
    /// address. The address goes in angle brackets, which Markdown reads as one
    /// address even if it holds parentheses. A
    /// number with no address behind it is left as the model wrote it. Accepts
    /// the full-width parentheses a model writing Chinese sometimes uses.
    func resolve(_ reply: String) -> String {
        guard !urls.isEmpty else { return reply }
        let ns = reply as NSString
        var out = ""
        var last = 0
        for match in Self.numberedLink.matches(in: reply, range: NSRange(location: 0, length: ns.length)) {
            let numberRange = match.range(at: 1)
            guard let n = Int(ns.substring(with: numberRange)), n >= 1, n <= urls.count else { continue }
            out += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            out += "](<\(urls[n - 1].absoluteString)>)"
            last = match.range.location + match.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    private static let numberedLink = try! NSRegularExpression(pattern: #"\][(（]\s*(\d{1,4})\s*[)）]"#)

    static func escape(_ words: String) -> String {
        words.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
    }
}

// MARK: - HTML reading

/// A small, forgiving reader for the HTML a browser puts on the clipboard:
/// paragraphs, line breaks, links and hidden elements, nothing else. Not
/// `NSAttributedString(html:)`, which loads WebKit and must run on the main
/// thread (see LinkResolver).
private struct HTMLReader {
    private(set) var urls: [URL] = []
    private(set) var droppedHidden = false
    private(set) var visibleLetters = ""
    private(set) var allLetters = ""

    /// Finished paragraphs, and the one being written.
    private var blocks: [String] = []
    private var current = ""
    private var pendingSpace = false

    private struct Open {
        let name: String
        let hidden: Bool
        let pre: Bool
        /// For `a`: the link's number, and where its words start in `current`,
        /// counted in UTF-8 bytes.
        var link: (number: Int, start: Int)?
    }
    private var stack: [Open] = []

    private var hidden: Bool { stack.contains { $0.hidden } }
    private var inPre: Bool { stack.contains { $0.pre } }

    private static let blockTags: Set<String> = [
        "p", "div", "li", "ul", "ol", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "pre",
        "section", "article", "header", "footer", "aside", "nav", "main", "figure", "figcaption",
        "table", "tr", "dl", "dt", "dd", "hr", "address", "details", "summary",
    ]
    private static let voidTags: Set<String> = [
        "br", "img", "hr", "meta", "link", "input", "wbr", "area", "base", "col", "embed", "source", "track",
    ]
    private static let skippedTags: Set<String> = ["script", "style", "head", "title", "template", "noscript"]

    mutating func read(_ html: String) {
        var i = html.startIndex
        while i < html.endIndex {
            if html[i] == "<" {
                if html[i...].hasPrefix("<!--") {
                    i = html.range(of: "-->", range: i..<html.endIndex)?.upperBound ?? html.endIndex
                    continue
                }
                guard let close = html[i...].firstIndex(of: ">") else { break }
                let tag = html[html.index(after: i)..<close]
                i = html.index(after: close)
                if let skipped = handleTag(String(tag)) {
                    // Jump over everything up to this element's end tag.
                    i = html.range(of: "</\(skipped)", options: .caseInsensitive, range: i..<html.endIndex)
                        .flatMap { html[$0.upperBound...].firstIndex(of: ">") }
                        .map { html.index(after: $0) } ?? html.endIndex
                }
            } else {
                let next = html[i...].firstIndex(of: "<") ?? html.endIndex
                addText(Self.decodeEntities(String(html[i..<next])))
                i = next
            }
        }
        while !stack.isEmpty { closeTop() }
        endBlock()
    }

    func markdown() -> String {
        blocks.joined(separator: "\n\n")
    }

    // MARK: Tags

    /// Handles one tag. Returns the name of an element whose content is skipped
    /// whole (`script`, `style`…).
    private mutating func handleTag(_ raw: String) -> String? {
        var body = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasPrefix("!") || body.hasPrefix("?") { return nil }
        let closing = body.hasPrefix("/")
        if closing { body.removeFirst() }
        let selfClosing = body.hasSuffix("/")
        if selfClosing { body.removeLast() }
        let name = String(body.prefix { !$0.isWhitespace }).lowercased()
        guard !name.isEmpty else { return nil }

        if closing {
            guard let at = stack.lastIndex(where: { $0.name == name }) else { return nil }
            while stack.count > at { closeTop() }
            return nil
        }
        if Self.skippedTags.contains(name) { return selfClosing ? nil : name }
        let attributes = Self.attributes(String(body.dropFirst(name.count)))

        if name == "br" {
            if !hidden { lineBreak() }
            return nil
        }
        if Self.blockTags.contains(name), !hidden { endBlock() }
        if Self.voidTags.contains(name) || selfClosing { return nil }

        var open = Open(name: name, hidden: Self.isHidden(attributes), pre: name == "pre")
        if name == "a", !hidden, !open.hidden,
           let href = attributes["href"], let url = URL(string: href.trimmingCharacters(in: .whitespaces)),
           let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            flushSpace()
            let number = (urls.firstIndex(of: url) ?? { urls.append(url); return urls.count - 1 }()) + 1
            open.link = (number, current.utf8.count)
        }
        stack.append(open)
        return nil
    }

    private mutating func closeTop() {
        guard let top = stack.popLast() else { return }
        if let link = top.link, link.start <= current.utf8.count,
           let start = current.utf8.index(current.utf8.startIndex, offsetBy: link.start, limitedBy: current.utf8.endIndex) {
            let words = String(current[start...])
            let trimmed = words.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty, !trimmed.contains("\n") {
                current.removeSubrange(start...)
                current += "[\(LinkedText.escape(trimmed))](\(link.number))"
            }
        }
        if Self.blockTags.contains(top.name), !hidden { endBlock() }
    }

    // MARK: Text

    private mutating func addText(_ text: String) {
        let letters = LinkedText.letters(text)
        allLetters += letters
        if hidden {
            if !letters.isEmpty { droppedHidden = true }
            return
        }
        visibleLetters += letters
        if inPre {
            flushSpace()
            current += text
            return
        }
        for ch in text {
            if ch.isWhitespace {
                pendingSpace = true
            } else {
                flushSpace()
                current.append(ch)
            }
        }
    }

    private mutating func flushSpace() {
        if pendingSpace, let last = current.last, !last.isWhitespace { current.append(" ") }
        pendingSpace = false
    }

    private mutating func lineBreak() {
        pendingSpace = false
        while current.last == " " { current.removeLast() }
        current.append("\n")
    }

    private mutating func endBlock() {
        pendingSpace = false
        // A link still open across a block boundary cannot be kept.
        for index in stack.indices where stack[index].link != nil { stack[index].link = nil }
        let text = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { blocks.append(text) }
        current = ""
    }

    // MARK: Attributes

    private static func attributes(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        let pattern = #"([A-Za-z_:][-A-Za-z0-9_:.]*)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+)))?"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return out }
        let ns = text as NSString
        for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let name = ns.substring(with: m.range(at: 1)).lowercased()
            var value = ""
            for group in 2...4 where m.range(at: group).location != NSNotFound {
                value = ns.substring(with: m.range(at: group))
            }
            out[name] = decodeEntities(value)
        }
        return out
    }

    /// Hidden from sight: `hidden`, `display: none`, `visibility: hidden`, or the
    /// screen-reader-only pattern — clipped to nothing, or squeezed into 1×1 px.
    /// Browsers copy an element's computed style inline, so the style says it
    /// even when the page did it with a class.
    private static func isHidden(_ attributes: [String: String]) -> Bool {
        if attributes["hidden"] != nil { return true }
        let classes = (attributes["class"] ?? "").lowercased().split(separator: " ")
        if classes.contains(where: { ["sr-only", "visually-hidden", "screen-reader-text", "visuallyhidden"].contains($0) }) {
            return true
        }
        let style = (attributes["style"] ?? "").lowercased().filter { !$0.isWhitespace }
        if style.contains("display:none") || style.contains("visibility:hidden") { return true }
        if style.contains("clip:rect(0px,0px,0px,0px)") || style.contains("clip:rect(0,0,0,0)")
            || style.contains("clip:rect(1px,1px,1px,1px)") || style.contains("clip-path:inset(50%)") {
            return true
        }
        let tiny = style.contains("width:1px") && style.contains("height:1px") && style.contains("overflow:hidden")
        return tiny
    }

    private static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = ""
        var i = text.startIndex
        while i < text.endIndex {
            if text[i] == "&", let semi = text[i...].prefix(12).firstIndex(of: ";") {
                let name = String(text[text.index(after: i)..<semi])
                if let decoded = entity(name) {
                    out += decoded
                    i = text.index(after: semi)
                    continue
                }
            }
            out.append(text[i])
            i = text.index(after: i)
        }
        return out
    }

    private static func entity(_ name: String) -> String? {
        switch name {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        case "nbsp": return "\u{00A0}"
        default: break
        }
        guard name.hasPrefix("#") else { return nil }
        let digits = name.dropFirst()
        let value = digits.first == "x" || digits.first == "X"
            ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
        return value.flatMap(Unicode.Scalar.init).map { String(Character($0)) }
    }
}
