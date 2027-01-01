import Foundation

/// What a piece of text is made of, told from its shape alone: an expression
/// that can be calculated, a JSON document, program code. The system's data
/// detectors know none of these.
///
/// They answer "should an action made for this be offered?", so a doubtful text
/// is a no: a range (`1-2`), a date, a version or a footnote mark is not an
/// expression, and a sentence that mentions `print` is not code.
///
/// Everything here is bounded: a longer text than `maxCharacters` is a no for
/// math and JSON, and only its beginning is read for code.
public enum TextShape {
    /// JSON larger than this is not parsed on the way to showing a popup.
    public static let maxJSONCharacters = 100_000
    public static let maxMathCharacters = 500
    /// How many lines of a long text are looked at for code.
    public static let maxCodeLines = 200
    /// How much of one line is looked at: some patterns below take time that grows
    /// with the square of a line's length, and a minified file is one line.
    public static let maxLineCharacters = 400

    /// The WHOLE text is one.
    public static func isWhole(_ kind: TextKind, _ text: String) -> Bool? {
        switch kind {
        case .math: return isMath(text)
        case .json: return isJSON(text)
        case .code: return isCode(text)
        case .url, .email, .phone, .date, .address, .path, .number: return nil
        }
    }

    /// The text CONTAINS one: a line for math, a part between blank lines for
    /// JSON and code. Nil for the kinds that are not told by shape.
    public static func contains(_ kind: TextKind, _ text: String) -> Bool? {
        guard let whole = isWhole(kind, text) else { return nil }
        if whole { return true }
        let parts = kind == .math ? lines(of: text) : blocks(of: text)
        return parts.count > 1 && parts.contains { isWhole(kind, $0) == true }
    }

    // MARK: - Math

    private static let functionNames = expression(
        #"\b(sqrt|cbrt|abs|asin|acos|atan|sin|cos|tan|ln|log2|log10|log|exp|floor|ceil|round|min|max|pow)\s*(?=\()"#, [.caseInsensitive])
    private static let constantNames = expression(#"(?<![a-z])(pi|e)(?![a-z])"#, [.caseInsensitive])
    private static let mathCharacters = expression(#"^[\s\d.,+\-*/×÷^%!√−–—()=?π·✕✖⋅]+$"#)
    /// Prices are added up too: `¥399 + ¥58`.
    private static let currency = expression(#"[¥$€£₹₩]"#)
    /// `1_000_000`, as programmers write it.
    private static let digitGroups = expression(#"(?<=\d)_(?=\d{3})"#)
    /// An operator with something to work on at both sides.
    private static let operation = expression(#"[\d)π%!]\s*(?:\*\*|[+\-*/×÷^−–—·✕✖⋅])\s*[-+−]?\s*[\d(.√π]"#)
    private static let root = expression(#"√\s*[\d(.π]"#)
    /// Text that has operators in it and is something else.
    private static let notMath: [NSRegularExpression] = [
        expression(#"^\d{4}[-/.]\d{1,2}[-/.]\d{1,2}$"#),                // a date: 2026-12-23
        expression(#"^\d{1,2}[-/.]\d{1,2}[-/.]\d{2,4}$"#),              // 12/23/2026
        expression(#"^\d{1,2}/\d{1,2}$"#),                              // 12/31, 24/7, 3/4
        expression(#"^\+?\(?\d{1,4}\)?(?:[\s\-–—]\(?\d{2,5}\)?){2,}$"#), // a phone number
        expression(#"^\d+(?:[-–—/]\d+){2,}$"#),                         // 12-34-56, an order number
        expression(#"^\+\d[\d\s\-()]*$"#),                              // +86 10 1234 5678
        expression(#"\d\.\d+\.\d"#),                                    // a version or an address: 3.14.2
    ]
    private static let range = expression(#"^(\d+)[-–—](\d+)$"#)

    static func isMath(_ text: String) -> Bool {
        guard text.utf16.count <= maxMathCharacters else { return false }
        let all = lines(of: text)
        return !all.isEmpty && all.allSatisfy(isMathLine)
    }

    private static func isMathLine(_ line: String) -> Bool {
        let normal = digitGroups.replacing(currency.replacing(line.precomposedStringWithCompatibilityMapping, with: ""), with: "")
            .trimmingCharacters(in: .whitespaces)
        let hasFunction = functionNames.matches(normal)
        let bare = constantNames.replacing(functionNames.replacing(normal, with: " "), with: "π")
        guard mathCharacters.matches(bare), !notMath.contains(where: { $0.matches(bare) }) else { return false }
        // `12-15` is a range, a score or page numbers; `100-37` is a subtraction.
        if let ends = range.groups(in: bare), let from = Double(ends[0]), let to = Double(ends[1]), from <= to { return false }
        return hasFunction || operation.matches(bare) || root.matches(bare)
    }

    // MARK: - JSON

    /// An object or an array worth laying out. `[1]` and `[3, 4]` are what a
    /// footnote or an index looks like; `{}` has nothing in it.
    static func isJSON(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first, let last = trimmed.last,
              (first == "{" && last == "}") || (first == "[" && last == "]"),
              trimmed.utf16.count <= maxJSONCharacters,
              let value = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) else { return false }
        if let object = value as? [String: Any] { return !object.isEmpty }
        return (value as? [Any]).map { items in
            items.count > 3 || items.contains { !($0 is NSNumber) && !($0 is NSNull) }
        } == true
    }

    // MARK: - Code

    /// Program code, markup or a command. Prose wins when in doubt.
    static func isCode(_ text: String) -> Bool {
        let all = lines(of: text)
        guard !all.isEmpty, !isJSON(text) else { return false }
        let read = all.prefix(maxCodeLines).map { String($0.prefix(maxLineCharacters)) }
        if read.count == 1 { return CodeLine.strength(of: read[0], alone: true) >= 2 }
        var strong = 0, weak = 0, prose = 0
        for line in read {
            switch CodeLine.strength(of: line, alone: false) {
            case 2...: strong += 1
            case 1: weak += 1
            case ..<0: prose += 1
            default: break
            }
        }
        if isOutline(read) { return true }
        // At least one line nobody would write in a letter, most of the rest in
        // keeping with it, and little that reads as a sentence.
        return strong > 0 && (strong + weak) * 2 >= read.count && prose * 4 <= read.count
    }

    private static let outlineLine = expression(#"^\s*(?:-\s+)?(?:["']?[A-Za-z_][\w.\-/]*["']?:(?:\s+\S.*)?|-\s+\S.*|#.*)$"#)
    private static let outlineParent = expression(#"^\s*(?:-\s+)?["']?[A-Za-z_][\w.\-/]*["']?:\s*$"#)

    /// YAML: nothing but keys and items, some of them inside another.
    private static func isOutline(_ lines: [String]) -> Bool {
        lines.count >= 3 && lines.allSatisfy(outlineLine.matches)
            && zip(lines, lines.dropFirst()).contains { outlineParent.matches($0) && indent($1) > indent($0) }
    }

    private static func indent(_ line: String) -> Int { line.prefix { $0 == " " || $0 == "\t" }.count }

    // MARK: - Pieces

    /// The lines with something on them, without the space at their end.
    static func lines(of text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map(String.init)
            .filter { !$0.allSatisfy(\.isWhitespace) }
    }

    static func blocks(of text: String) -> [String] {
        var blocks: [[Substring]] = [[]]
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            if line.allSatisfy(\.isWhitespace) { blocks.append([]) } else { blocks[blocks.count - 1].append(line) }
        }
        return blocks.filter { !$0.isEmpty }.map { $0.joined(separator: "\n") }
    }

    static func expression(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
        // Written here, and every one is used by the tests.
        try! NSRegularExpression(pattern: pattern, options: options)
    }
}

/// How much one line looks like code: 2 = nobody writes this in prose,
/// 1 = could be either but fits, 0 = says nothing, -1 = a sentence.
enum CodeLine {
    static func strength(of line: String, alone: Bool) -> Int {
        let text = line.trimmingCharacters(in: .whitespaces)
        // A comment says nothing by itself: `# Title` is also a heading.
        if comment.matches(text) { return alone ? 0 : 1 }
        if strong.contains(where: { $0.matches(text) }) || isCommand(text) { return 2 }
        if isSentence(text) { return -1 }
        return weak.contains(where: { $0.matches(text) }) ? 1 : 0
    }

    private static let comment = TextShape.expression(#"^(//|/\*|\*/|\*\s|#\s|#$|--\s|<!--)"#)

    private static let strong: [NSRegularExpression] = [
        // Declarations.
        #"^(?:(?:public|private|internal|fileprivate|open|protected|static|final|override|async|export|default|abstract|mutating|pub|inline|virtual|const|unsafe)\s+)*(?:func|fn|def|function\*?)\s+[\w$.]+\s*[(<\[]"#,
        #"^(?:(?:public|private|internal|protected|static|final|export|default|abstract|pub|sealed|data)\s+)*(?:class|struct|enum|interface|protocol|trait|extension|namespace|impl|actor)\s+[\w$.<>:, ]+\s*[({:]?\s*(?:\{.*)?$"#,
        #"^(?:export\s+|private\s+|public\s+|static\s+|lazy\s+)*(?:let|var|const|val)\s+(?:mut\s+)?[\w$\[\]{},: ]+\s*(?::\s*[\w<>\[\]?., ]+)?\s*=\s*\S"#,
        #"^(?:import\s+[\w.*{}, $]+(?:\s+from\s+['"].*)?;?|from\s+[\w.]+\s+import\s+.+|import\s+['"].+['"];?|#include\s*[<"].+|using\s+[\w.:]+;|package\s+[\w.]+;?|use\s+[\w:{}, ]+;|require\(.+\)|@import\s.+)$"#,
        // Statements.
        #"^(?:if|for|while|switch|catch|elif|else if|guard|match|with|unless)\b.*[{:]$"#,
        #"^(?:\}\s*)?(?:else|do|try|finally)\s*[{:]?$"#,
        #"^return\b.*[;(){}\[\]"'=]"#,
        #"^[})\]]+[;,)]*$"#,
        #"[{;]\s*$"#,
        #"=>|[=!]==?\s|&&|\|\||:=|[+\-*/|]=\s|\S\$\{|\$\{[^}]*\}\s*\S|\w->\w|\)\s*->\s*\w|::\w"#,
        // A call: a name right before its parentheses, at the line's start.
        #"^(?:await\s+|try\s+|return\s+|[\w$]+\s*=\s*)?[A-Za-z_$][\w$]*(?:\.[A-Za-z_$][\w$]*)*\([^()]*(?:\([^()]*\)[^()]*)*\)[;,]?(?:\s*(?:#|//).*)?$"#,
        #"^[A-Za-z_$][\w$]*(?:\.[\w$]+)+\s*=\s*\S"#,
        // A value made of brackets: `totals = {k: sum(v) for k, v in items}`.
        #"^[A-Za-z_$][\w$.]*(?:\[[^\]]*\])?\s*[-+*/|]?=\s*[^=\s()\[\]{}]*[(\[{].*[)\]}][;,]?$"#,
        // Markup and style sheets.
        #"^<(?:!DOCTYPE\b.*|\?xml\b.*|/?[A-Za-z][\w:-]*(?:\s+[\w:@.-]+(?:=(?:"[^"]*"|'[^']*'|\{.*\}))?)*\s*/?)>"#,
        #"^@(?:media|font-face|keyframes|supports|State|Published|MainActor|objc|Override|property)\b"#,
        // A regular expression by itself.
        #"^\^.*(?:\\[dwsDWS]|\[[^\]]+\]).*\$$|\\[dwsDWS][+*?{)].*"#,
        // A shebang, a prompt.
        #"^#!/"#, #"^(?:\$|❯|➜)\s+[a-z]"#,
    ].map { TextShape.expression($0) } + [
        // SQL is written in either case.
        #"^(?:select\s+(?:distinct\s+)?[\w*.,()"`\s]+\s+from\s+[\w."`]+|insert\s+into\s+\S+|update\s+\S+\s+set\s+\S+\s*=|delete\s+from\s+\S+|create\s+(?:or\s+replace\s+)?(?:unique\s+)?(?:temp\s+)?(?:table|index|view|database|function|trigger)\s+\S+|alter\s+table\s+\S+|drop\s+(?:table|index|view|database)\s+\S+)"#,
    ].map { TextShape.expression($0, [.caseInsensitive]) }

    private static let weak: [NSRegularExpression] = [
        #"^[\w$.\[\]"'-]+\s*[:=]\s*\S"#,                                 // key: value, name = value
        #"^[\w"'-]+:\s*$"#,                                              // key:
        #"^-\s+[\w"'-]+(?::\s|$)"#,                                      // - item, - key: value
        #"[;,({\[\\]$"#,
        #"^[.)\]}]"#,
        #"^(?:return|break|continue|pass|else|end|fi|done|esac|then|do|nil|true|false|null)\b"#,
        #"^(?:from|where|join|left join|inner join|order by|group by|having|limit|values|set|and|or|on)\b"#,
        #"^\s*--?[a-z][\w-]*(?:[ =]\S+)?\s*\\?$"#,                       // an option on its own line
        #"[A-Za-z_]\w*\(.*\)"#,
    ].map { TextShape.expression($0, [.caseInsensitive]) }

    // MARK: Commands

    /// Programs nobody starts a sentence with.
    private static let programs: Set<String> = [
        "git", "npm", "npx", "pnpm", "yarn", "brew", "ls", "cd", "grep", "rg", "docker", "kubectl", "curl", "wget", "sudo", "pip", "pip3",
        "python3", "python", "cargo", "ssh", "scp", "rsync", "mkdir", "chmod", "chown", "xcodebuild", "xcrun", "swiftc", "awk", "sed", "tar",
        "unzip", "systemctl", "apt", "apt-get", "yum", "dnf", "defaults", "launchctl", "codesign", "ffmpeg", "jq", "tmux", "vim", "nano",
        "psql", "mysql", "sqlite3", "redis-cli", "terraform", "helm", "gh", "uv", "bun", "deno", "gcc", "clang", "cmake", "javac", "mvn",
        "gradle", "rustup", "adb", "ollama", "pod", "bundle", "rails", "openssl", "lsof", "killall", "pkill", "xargs", "softwareupdate",
    ]
    /// Programs that are also English words: an option, a path, a pipe or a
    /// file name has to say which is meant.
    private static let ambiguousPrograms: Set<String> = [
        "make", "find", "go", "cat", "echo", "export", "node", "swift", "sort", "head", "tail", "open", "touch", "kill", "watch", "which",
        "rm", "cp", "mv", "ps", "source", "set", "say", "top", "less", "more", "cut", "ruby", "java", "php", "perl", "env", "date", "test",
    ]
    private static let commandSigns = TextShape.expression(#"(?:^|\s)--?[A-Za-z][\w-]*|(?:^|\s)[~.]{0,2}/\S|\s\|\s|\s>{1,2}\s|\s&&\s|\$\w|=\S|\s\S+\.[a-z]{1,5}(?:\s|$)|(?:^|\s)["']"#)
    private static let goCommand = TextShape.expression(#"^(?:go (?:build|run|test|mod|get|install|fmt|vet)|swift (?:build|run|test|package)|make [a-z_-]+$|node \S+\.[cm]?js)"#)

    static func isCommand(_ text: String) -> Bool {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard words.count > 1, words.count <= 60 else { return false }
        if ambiguousPrograms.contains(words[0]) {
            return goCommand.matches(text) || (commandSigns.matches(text) && !isSentence(text))
        }
        return programs.contains(words[0]) && !isSentence(text)
    }

    // MARK: Prose

    private static let commonWords: Set<String> = [
        "the", "a", "an", "is", "are", "was", "were", "be", "been", "to", "of", "and", "that", "this", "it", "you", "we", "they", "he", "she",
        "i", "with", "as", "at", "by", "but", "or", "if", "when", "will", "would", "can", "could", "should", "have", "has", "had", "not",
        "your", "our", "their", "my", "his", "her", "its", "so", "what", "which", "who", "there", "than", "then", "just", "about", "into",
    ]
    private static let wordPattern = TextShape.expression(#"(?<![\w.$/'"-])[A-Za-z']+(?![\w(/$=])"#)

    /// Chinese or Japanese that is most of the line, or an English sentence.
    static func isSentence(_ text: String) -> Bool {
        var cjk = 0, letters = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x3040...0x30FF, 0x3400...0x9FFF, 0xAC00...0xD7AF: cjk += 1
            case 0x41...0x5A, 0x61...0x7A: letters += 1
            default: break
            }
        }
        if cjk * 2 > letters { return true }
        let words = wordPattern.allMatches(in: text).map { $0.lowercased() }
        let common = words.filter(commonWords.contains).count
        return words.count >= 4 && common >= 2 && common * 6 >= words.count
    }
}

// MARK: - Regex in one word

extension NSRegularExpression {
    func matches(_ text: String) -> Bool {
        firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    func replacing(_ text: String, with replacement: String) -> String {
        stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: replacement)
    }

    func allMatches(in text: String) -> [String] {
        matches(in: text, range: NSRange(text.startIndex..., in: text)).map { (text as NSString).substring(with: $0.range) }
    }

    /// The capture groups of the first match; nil when there is none.
    func groups(in text: String) -> [String]? {
        firstMatch(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
            (1..<match.numberOfRanges).map { (text as NSString).substring(with: match.range(at: $0)) }
        }
    }
}
