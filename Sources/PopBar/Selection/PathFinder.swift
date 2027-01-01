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
        guard text.utf16.count <= maxLength else { return [] }
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: frame) }
        var found: [String] = []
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
            while found.count < maxFound, checks < maxChecks, let start = nextStart(in: line, from: from) {
                let rest = String(line[start...])
                var path: String?
                from = line.index(after: start)
                if let whole = longest(of: rest, beyond: 1) {
                    path = whole.path
                    from = line.index(start, offsetBy: whole.end)
                }
                // Joined to what follows, it may be something longer: a folder's
                // name at the end of a line exists by itself, too.
                for joined in continuations(of: rest, after: index, in: lines) {
                    guard let whole = longest(of: joined, beyond: rest.count) else { continue }
                    path = whole.path
                    from = line.endIndex
                    break
                }
                if let path, !found.contains(path) { found.append(path) }
            }
        }
        return found
    }

    // MARK: - Pieces

    /// Spaces, and the lines terminals draw around things.
    private static let frame = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "│┃║▏▕|╎┆┊"))

    /// Not the slash in `and/or`, in a date or in an address.
    private static let start = try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9/._~-])(?:file:///|~/|/(?![/\s]))"#)

    private static func nextStart(in line: String, from: String.Index) -> String.Index? {
        guard from < line.endIndex else { return nil }
        // The whole line, so that the look behind sees what is before `from`.
        return start.matches(in: line, range: NSRange(line.startIndex..., in: line)).lazy
            .compactMap { Range($0.range, in: line)?.lowerBound }.first { $0 >= from }
    }

    private static func continuations(of rest: String, after index: Int, in lines: [String]) -> [String] {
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
