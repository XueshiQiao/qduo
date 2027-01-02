import Foundation
import PluginModel
import Conditions

/// One part of a selection, which an action works on instead of all of it.
///
///     the selection
///         is, as a whole, what the action takes   → the selection
///         has exactly one such part               → that part
///         has none or several                     → the selection: which one is
///                                                   meant is not ours to say
///     → the action's conditions (`when`, `suggest`) about that text
///     → the action, which gets that text
///
/// An action only says what it takes (`TakenPart`). Looking for it happens here
/// for all of them, and the same way for what is shown, what is recommended and
/// what runs, so that an action gets the very part it was recommended for.
struct SelectionPart: Equatable {
    /// As it is written in the selection.
    let text: String
    /// What stands around it, so that a result can be put in its place.
    let before: String
    let after: String

    /// The selection with `result` where this part was.
    func replaced(by result: String) -> String { before + result + after }
}

enum PartFinder {

    /// A part is recommended for only with this little around it, in characters:
    /// a number somewhere in an article is not why the article was selected. The
    /// part itself may be long, as a token, an address or JSON is.
    static let longestAround = 200
    /// Beyond this a click does not look for a part either (UTF-16 units; the
    /// detectors take 4 ms for 5,000).
    static let longestSearched = 10_000
    /// For a pattern somebody else wrote.
    private static let patience: TimeInterval = 0.03

    /// The one part of `text` that is `taken`. Nil when the text itself is one,
    /// and when there are none or several. A path asks the disk: off the main
    /// thread (`asksDisk`).
    static func part(_ taken: TakenPart, in text: String) -> SelectionPart? {
        guard text.utf16.count <= (taken == .kind(.json) ? TextShape.maxJSONCharacters : longestSearched), !isOne(taken, text) else { return nil }
        let found = ranges(of: taken, in: text)
        guard let first = found.first, found.allSatisfy({ text[$0] == text[first] }) else { return nil }
        return SelectionPart(text: String(text[first]), before: String(text[..<first.lowerBound]), after: String(text[first.upperBound...]))
    }

    /// Where a path ends only the disk can tell.
    static func asksDisk(_ taken: TakenPart?) -> Bool { taken == .kind(.path) }

    private static func isOne(_ taken: TakenPart, _ text: String) -> Bool {
        switch taken {
        case .kind(.path): return PathFinder.isPath(text)
        case .kind(let kind):
            return AppSelectionFacts(text: text, appBundleID: nil, linkHint: false).matches(kind, whole: true, deadline: .infinity) == true
                && !(kind == .url && WebAddressFinder.goesOnInWords(text))
        case .pattern:
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return ranges(of: taken, in: trimmed).first == trimmed.startIndex..<trimmed.endIndex
        }
    }

    static func ranges(of taken: TakenPart, in text: String) -> [Range<String.Index>] {
        switch taken {
        case .kind(.url): return WebAddressFinder.found(in: text).filter { isMeant(text[$0.range]) }.map(\.range)
        case .kind(.email):
            return detected(.link, in: text).compactMap { match, range in
                guard match.url?.scheme == "mailto" else { return nil }
                let prefix = "mailto:"
                return text[range].lowercased().hasPrefix(prefix) ? text.index(range.lowerBound, offsetBy: prefix.count)..<range.upperBound : range
            }
        case .kind(.phone): return detected(.phoneNumber, in: text).map(\.1)
        case .kind(.date): return detected(.date, in: text).map(\.1)
        case .kind(.address): return detected(.address, in: text).map(\.1)
        case .kind(.path): return PathFinder.places(in: text)
        case .kind(.json): return JSONFinder.found(in: text)
        case .kind: return []
        case .pattern(let pattern, let caseInsensitive): return matches(pattern, caseInsensitive, in: text)
        }
    }

    /// Among words, `ASP.NET` and `item.id` look like addresses too. Without
    /// `https://`, `www.` or a path it takes one of the commonest endings, in
    /// small letters.
    private static func isMeant(_ written: Substring) -> Bool {
        if written.contains("/") || written.lowercased().hasPrefix("www.") { return true }
        let host = written.prefix { $0 != ":" && $0 != "?" && $0 != "#" }
        return host == host.lowercased() && ["com", "cn", "org", "net", "edu", "gov", "io", "dev", "ai"].contains(host.split(separator: ".").last.map(String.init) ?? "")
    }

    static func detected(_ type: NSTextCheckingResult.CheckingType, in text: String) -> [(NSTextCheckingResult, Range<String.Index>)] {
        guard let detector = try? NSDataDetector(types: type.rawValue) else { return [] }
        return detector.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            Range(match.range, in: text).map { (match, $0) }
        }
    }

    // MARK: - Patterns

    /// Safe on several threads: a click looks on the main one.
    private static let compiled = NSCache<NSString, NSRegularExpression>()

    /// What the first group holds, or all of the match when there is no group.
    /// None when it takes too long.
    private static func matches(_ pattern: String, _ caseInsensitive: Bool, in text: String) -> [Range<String.Index>] {
        let key = ((caseInsensitive ? "i:" : ":") + pattern) as NSString
        let expression: NSRegularExpression
        if let known = compiled.object(forKey: key) { expression = known } else {
            guard let new = try? NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : []) else { return [] }
            compiled.setObject(new, forKey: key)
            expression = new
        }
        let end = ProcessInfo.processInfo.systemUptime + patience
        var found: [Range<String.Index>] = [], isLate = false
        expression.enumerateMatches(in: text, options: [.reportProgress], range: NSRange(text.startIndex..., in: text)) { match, _, stop in
            if let match {
                let group = expression.numberOfCaptureGroups > 0 ? 1 : 0
                if let range = Range(match.range(at: group), in: text), !range.isEmpty { found.append(range) }
            }
            if ProcessInfo.processInfo.systemUptime >= end { isLate = true; stop.pointee = true }
        }
        return isLate ? [] : found
    }
}

/// The JSON written among other words: what a server answered, in a line of a log.
///
/// Brackets are in any text, so what is between them has to be JSON, and to have
/// two names with a value at least: `[1]` and `{"id": 5}` need no laying out.
enum JSONFinder {

    /// Bytes looked at in all, some of them more than once.
    private static let patience = 400_000

    static func found(in text: String) -> [Range<String.Index>] {
        let bytes = Array(text.utf8)
        var found: [Range<String.Index>] = [], position = 0, left = patience
        while position < bytes.count, left > 0 {
            guard opens(at: position, in: bytes), let end = end(from: position, in: bytes, &left) else { position += 1; continue }
            left -= end - position
            guard let value = try? JSONSerialization.jsonObject(with: Data(bytes[position..<end])), names(in: value) > 1 else { position += 1; continue }
            found.append(text.utf8.index(text.startIndex, offsetBy: position)..<text.utf8.index(text.startIndex, offsetBy: end))
            position = end
        }
        return left > 0 ? found : []
    }

    /// `{` and a name, or `[` and another bracket.
    private static func opens(at position: Int, in bytes: [UInt8]) -> Bool {
        guard bytes[position] == UInt8(ascii: "{") || bytes[position] == UInt8(ascii: "[") else { return false }
        let next = bytes[(position + 1)...].first { ![0x20, 0x09, 0x0A, 0x0D].contains($0) }
        return bytes[position] == UInt8(ascii: "{") ? next == UInt8(ascii: "\"") : next == UInt8(ascii: "{") || next == UInt8(ascii: "[")
    }

    /// Behind the bracket that closes the one at `start`. What is in quotes does
    /// not count.
    private static func end(from start: Int, in bytes: [UInt8], _ left: inout Int) -> Int? {
        var depth = 0, isQuoted = false, isEscaped = false
        for position in start..<bytes.count {
            left -= 1
            guard left > 0 else { return nil }
            let byte = bytes[position]
            if isQuoted {
                if isEscaped { isEscaped = false } else if byte == UInt8(ascii: "\\") { isEscaped = true } else if byte == UInt8(ascii: "\"") { isQuoted = false }
                continue
            }
            switch byte {
            case UInt8(ascii: "\""): isQuoted = true
            case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                depth -= 1
                if depth == 0 { return position + 1 }
            default: break
            }
        }
        return nil
    }

    private static func names(in value: Any) -> Int {
        if let object = value as? [String: Any] { return object.count + object.values.reduce(0) { $0 + names(in: $1) } }
        return (value as? [Any])?.reduce(0) { $0 + names(in: $1) } ?? 0
    }
}

/// The web addresses written in a text, in order.
///
/// The system's detector takes Chinese, Japanese and Korean for a part of the
/// address they follow without a space: in 看看https://example.com不错 it finds a
/// site named `com不错`. Such an address ends where they begin:
///
///     in the name of the site                    → there, unless nothing is left
///     right behind a letter or digit of the path → there (…/abc复制打开)
///     behind `/`, `=`, `-`                       → they belong to it (/wiki/苹果)
enum WebAddressFinder {

    static func found(in text: String) -> [(range: Range<String.Index>, url: URL)] {
        PartFinder.detected(.link, in: text).compactMap { match, range in
            guard let url = match.url, URLTemplate.isWeb(url), !AppSelectionFacts.isFileName(String(text[range])) else { return nil }
            let end = end(of: text[range])
            guard end < range.upperBound else { return URLTemplate.isOpenable(url) ? (range, url) : nil }
            return URLTemplate.webAddress(in: String(text[range.lowerBound..<end])).map { (range.lowerBound..<end, $0) }
        }
    }

    /// `https://example.com/a，你看看` has no space in it and begins like an
    /// address, which is all it takes to be one. The detector stops at the comma.
    /// Not …/wiki/我，机器人, where the address was in Chinese already.
    static func goesOnInWords(_ text: String) -> Bool {
        let bare = URLTemplate.unwrapped(text)
        guard let range = PartFinder.detected(.link, in: bare).first?.1, range.lowerBound == bare.startIndex, range.upperBound < bare.endIndex,
              isEastAsian(bare[range.upperBound]) else { return false }
        let last = bare[bare.index(before: range.upperBound)]
        return last.isASCII && (last.isLetter || last.isNumber || last == ")")
    }

    private static func end(of written: Substring) -> String.Index {
        let host = written.range(of: "://")?.upperBound ?? written.startIndex
        let path = written[host...].firstIndex { "/?#".contains($0) } ?? written.endIndex
        if let first = written[host..<path].firstIndex(where: isEastAsian),
           URLTemplate.webAddress(in: String(written[..<first])) != nil { return first }
        var previous: Character = "/"
        for index in written[path...].indices {
            let character = written[index]
            if isEastAsian(character), previous.isASCII, previous.isLetter || previous.isNumber { return index }
            // Once inside, their own words may be mixed with others'.
            if isEastAsian(character) { break }
            previous = character
        }
        return written.endIndex
    }

    private static func isEastAsian(_ character: Character) -> Bool { character.unicodeScalars.first.map { $0.value >= 0x2E80 } ?? false }
}
