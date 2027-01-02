import Foundation

/// The files and folders a messy selection names: a line of terminal output
/// with its frame, a sentence from a chat, a log line. `PathResolver` is for a
/// selection that IS a path; this one looks inside.
///
/// Where a path ends cannot be told from the text (names have spaces, and a
/// sentence goes on behind them), so the disk decides:
///
///     at every place a path can start (`/`, `~/`, `file://`):
///         of everything that could be its end, the longest that exists wins
///         the line ends before it does (a terminal broke the line)
///             → with the next line or two joined on, if that exists
///
/// Touches the disk: off the main thread.
enum PathFinder {

    static let maxLength = 20_000
    static let maxFound = 20
    private static let maxChecks = 600

    static func paths(in text: String, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> [String] {
        found(in: text, exists: exists).map(\.path)
    }

    // MARK: - For an action that works on one (`TakenPart`)

    /// Where in `text` a file or folder is named, with the line behind it
    /// (`main.swift:12:5`). None when one of them goes on in the next line.
    ///
    /// Recommended for, so less counts than in `paths`:
    ///
    ///     a program or a device (/usr/bin/env, /dev/null)   → part of a command
    ///     a folder at the very top (/users)                 → an address of a server
    ///     on a network volume, or /home/… of a server's log → the disk is not
    ///         asked: what is not there can keep a caller waiting
    static func places(in text: String) -> [Range<String.Index>] {
        guard text.contains("/") else { return [] }
        let volumes = Volumes()
        let found = found(in: text) { path in
            path.dropFirst().contains("/") && !notMeant.contains(where: path.hasPrefix) && !volumes.mayKeepWaiting(path)
                && FileManager.default.fileExists(atPath: path)
        }
        let written = found.compactMap(\.written)
        return written.count == found.count ? written : []
    }

    /// All of `text` is a path, as `PathResolver` reads one. On a network volume
    /// that is taken on trust.
    static func isPath(_ text: String) -> Bool {
        guard let path = PathResolver.normalize(text) else { return false }
        return Volumes().isOnNetwork(path) || (!Volumes.isAutomounted(path) && PathResolver.resolve(text) != nil)
    }

    private static let notMeant = ["/bin/", "/sbin/", "/usr/bin/", "/usr/sbin/", "/usr/libexec/", "/dev/"]
    private static let lineNumber = try! NSRegularExpression(pattern: #"^(?::\d+){1,2}(?!\d|:\d)"#)

    // MARK: - Looking

    /// `written`: where in `text`; nil when it goes on in the next line.
    private static func found(in text: String, exists: (String) -> Bool) -> [(path: String, written: Range<String.Index>?)] {
        guard text.utf16.count <= maxLength else { return [] }
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(withoutFrame)
        let starts = start.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text)?.lowerBound }
        var found: [(path: String, written: Range<String.Index>?)] = []
        var checks = 0

        /// The path as the disk has it, when it is there.
        func existing(_ written: String) -> String? {
            for path in readings(of: written) where checks < maxChecks {
                checks += 1
                if exists(path) { return path }
            }
            return nil
        }

        func longest(of text: String, beyond: Int) -> (path: String, end: Int)? {
            for end in ends(of: text, beyond: beyond) {
                if let path = existing(String(text.prefix(end))) { return (path, end) }
            }
            return nil
        }

        for (index, line) in lines.enumerated() {
            var from = line.startIndex
            while found.count < maxFound, checks < maxChecks, let start = starts.first(where: { $0 >= from && $0 < line.endIndex }) {
                let rest = String(line[start...])
                var path: String?, written: Range<String.Index>?
                from = line.index(after: start)
                if let whole = longest(of: rest, beyond: 1) {
                    path = whole.path
                    from = line.index(start, offsetBy: whole.end)
                    let number = lineNumber.firstMatch(in: text, range: NSRange(from..<line.endIndex, in: text)).flatMap { Range($0.range, in: text) }
                    written = start..<(number?.upperBound ?? from)
                }
                // Joined to what follows, it may be something longer: a folder's
                // name at the end of a line exists by itself, too.
                for joined in continuations(of: rest, after: index, in: lines) {
                    guard let whole = longest(of: joined, beyond: rest.count) else { continue }
                    path = whole.path
                    written = nil
                    from = line.endIndex
                    break
                }
                if let path, !found.contains(where: { $0.path == path }) { found.append((path, written)) }
            }
        }
        return found
    }

    // MARK: - Pieces

    /// Spaces, and the lines terminals draw around things.
    private static func withoutFrame(_ line: Substring) -> Substring {
        func isFrame(_ character: Character) -> Bool { character.isWhitespace || "│┃║▏▕|╎┆┊".contains(character) }
        guard let last = line.lastIndex(where: { !isFrame($0) }) else { return line.prefix(0) }
        return line[...last].drop(while: isFrame)
    }

    /// Not the slash in `and/or`, in a date or in an address.
    private static let start = try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9/._~-])(?:file:///|~/|/(?![/\s]))"#)

    private static func continuations(of rest: String, after index: Int, in lines: [Substring]) -> [String] {
        guard index + 1 < lines.count, !lines[index + 1].isEmpty else { return [] }
        let next = lines[index + 1]
        var out = [rest + next, rest + " " + next]
        if index + 2 < lines.count, !lines[index + 2].isEmpty { out.insert(rest + next + lines[index + 2], at: 0) }
        return out
    }

    /// How many characters could be the path, longest first: up to each place
    /// where something that is not part of a name may begin.
    private static func ends(of text: String, beyond: Int) -> [Int] {
        let characters = Array(text.prefix(1024))
        guard characters.count > beyond else { return [] }
        var out: [Int] = []
        for position in stride(from: characters.count, to: beyond, by: -1) {
            let last = characters[position - 1]
            if last.isWhitespace { continue }
            if position == characters.count || isBreak(characters[position]) || isMark(last)
                || last.isASCII != characters[position].isASCII {
                out.append(position)
            }
        }
        return out
    }

    private static func isBreak(_ character: Character) -> Bool { character.isWhitespace || isMark(character) }

    private static func isMark(_ character: Character) -> Bool {
        "\"'`<>|()[]{}.,;:!?*，。；：、！？（）「」『』《》“”‘’".contains(character)
    }

    /// What was written, as paths to look for: as it is, and without the
    /// backslashes a shell puts before spaces.
    private static func readings(of written: String) -> [String] {
        if written.hasPrefix("file://") {
            guard let url = URL(string: written), url.isFileURL else { return [] }
            return [url.standardizedFileURL.path].filter { $0 != "/" }
        }
        var out = [written]
        let plain = written.replacingOccurrences(of: #"\\([^A-Za-z0-9])"#, with: "$1", options: .regularExpression)
        if plain != written { out.append(plain) }
        return out.map { (($0 as NSString).expandingTildeInPath as NSString).standardizingPath }.filter { $0 != "/" }
    }
}
