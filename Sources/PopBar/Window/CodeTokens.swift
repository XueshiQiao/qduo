import Foundation

/// Splits a code block into the few parts worth a colour: comments, strings,
/// numbers, keywords and type names. A glance-level reading of the code, not a
/// parser: a language it does not know, or a block that names none, is left plain
/// (it may be a file tree or a log).
///
/// Runs again on every piece of a streamed answer, so it copes with code that
/// stops in the middle of a string or a comment.
enum CodeTokens {
    enum Kind: Equatable { case plain, comment, string, number, keyword, type }

    struct Token: Equatable {
        var text: String
        var kind: Kind
    }

    /// `code` in order, nothing left out: the tokens joined are the code again.
    static func split(_ code: String, language: String?) -> [Token] {
        // The line that opens a block may say more than its language: `python title="a.py"`.
        let name = language?.split(whereSeparator: \.isWhitespace).first?.lowercased()
        guard let grammar = name.flatMap({ grammars[$0] }) else { return [Token(text: code, kind: .plain)] }
        let whole = code as NSString
        var tokens: [Token] = []
        var end = 0
        func add(_ range: NSRange, _ kind: Kind) {
            guard range.length > 0 else { return }
            let text = whole.substring(with: range)
            if kind == .plain, tokens.last?.kind == .plain { tokens[tokens.count - 1].text += text } else { tokens.append(Token(text: text, kind: kind)) }
        }
        grammar.pattern.enumerateMatches(in: code, range: NSRange(location: 0, length: whole.length)) { match, _, _ in
            guard let match else { return }
            add(NSRange(location: end, length: match.range.location - end), .plain)
            end = NSMaxRange(match.range)
            let kind: Kind
            if match.range(at: 1).location != NSNotFound { kind = .comment }
            else if match.range(at: 2).location != NSNotFound { kind = .string }
            else if match.range(at: 3).location != NSNotFound { kind = .number }
            else { kind = grammar.kind(ofWord: whole.substring(with: match.range)) }
            add(match.range, kind)
        }
        add(NSRange(location: end, length: whole.length - end), .plain)
        return tokens
    }

    // MARK: - Languages

    private struct Grammar {
        let pattern: NSRegularExpression
        let keywords: Set<String>
        var ignoresCase = false
        /// Whether a capitalised word is a type's name.
        var hasTypes = true

        func kind(ofWord word: String) -> Kind {
            if keywords.contains(ignoresCase ? word.lowercased() : word) { return .keyword }
            guard hasTypes, let first = word.unicodeScalars.first, ("A"..."Z").contains(first),
                  word.contains(where: \.isLowercase) else { return .plain }   // not a CONSTANT
            return .type
        }
    }

    private static let slashes = #"//[^\n]*|/\*[\s\S]*?(?:\*/|\z)"#
    private static let hash = #"(?<!\S)#[^\n]*"#
    private static let dashes = #"--[^\n]*|/\*[\s\S]*?(?:\*/|\z)"#
    private static let double = #""(?:\\.|[^"\\\n])*"?"#
    private static let single = #"'(?:\\.|[^'\\\n])*'"#
    private static let triple = #""{3}[\s\S]*?(?:"{3}|\z)"#
    private static let backtick = #"`(?:\\.|[^`\\])*(?:`|\z)"#
    /// One character in quotes: Rust's `'a` and the like are not strings.
    private static let character = #"'(?:\\[^'\n]+|[^'\\\n])'"#

    private static func grammar(_ comment: String, _ strings: [String], _ keywords: String,
                                ignoresCase: Bool = false, hasTypes: Bool = true) -> Grammar {
        let pattern = "(\(comment))|(\(strings.joined(separator: "|")))"
            + #"|(\b(?:0[xX][0-9a-fA-F_]+|\d[\d_]*(?:\.\d+)?(?:[eE][+-]?\d+)?))|[A-Za-z_]\w*"#
        return Grammar(pattern: try! NSRegularExpression(pattern: pattern),
                       keywords: Set(keywords.split(separator: " ").map(String.init)),
                       ignoresCase: ignoresCase, hasTypes: hasTypes)
    }

    private static let grammars: [String: Grammar] = {
        let swift = grammar(slashes, [triple, double], "actor any as associatedtype async await break case catch class continue default defer deinit do else enum extension fallthrough false fileprivate final for func guard if import in init inout internal is lazy let mutating nil open override private protocol public repeat rethrows return self some static struct subscript super switch throw throws true try typealias var weak where while")
        let python = grammar(hash, [triple, #"'{3}[\s\S]*?(?:'{3}|\z)"#, double, single], "and as assert async await break class continue def del elif else except False finally for from global if import in is lambda match None nonlocal not or pass raise return self True try while with yield")
        let script = grammar(slashes, [double, single, backtick], "abstract any as async await boolean break case catch class const continue debugger declare default delete do else enum export extends false finally for from function get if implements import in instanceof interface keyof let namespace never new null number of private protected public readonly return set static string super switch this throw true try type typeof undefined unknown var void while yield")
        let shell = grammar(hash, [double, single], "case do done elif else esac exit export fi for function if in local return set source then unset until while alias cd echo sudo", hasTypes: false)
        let jvm = grammar(slashes, [triple, double, character], "abstract as assert boolean break by byte case catch char class companion const continue data default do double else enum extends false final finally float for fun if implements import in instanceof int interface internal is lateinit long native new null object open operator override package private protected public record return sealed short static super suspend switch synchronized this throw throws true try typealias val var void volatile when while")
        let c = grammar(slashes, [double, character], "alignas async auto await base bool break case catch char class const constexpr continue decimal default delete do double else enum explicit extern false final float for foreach friend get goto if in inline int internal is lock long mutable namespace new noexcept null nullptr object operator out override private protected public readonly ref return set short signed sizeof static string struct switch template this throw true try typedef typename union unsigned using var virtual void volatile while")
        let go = grammar(slashes, [double, backtick, character], "any bool break byte case chan const continue default defer else error fallthrough false float64 for func go goto if import int int64 interface map nil package range return rune select string struct switch true type var")
        let rust = grammar(slashes, [double, character], "as async await bool break const continue crate dyn else enum extern false fn for i32 i64 if impl in let loop match mod move mut pub ref return self Self static str struct super trait true type u32 u64 u8 unsafe use usize where while")
        let ruby = grammar(hash, [double, single], "alias and begin break case class def do else elsif end ensure false for if in module next nil not or raise redo require rescue retry return self super then true unless until when while yield")
        let php = grammar(slashes + "|" + hash, [double, single], "abstract array as break case catch class const continue default do echo else elseif extends false final finally fn for foreach function if implements include interface match namespace new null private protected public readonly require return static switch this throw trait true try use var while yield")
        let sql = grammar(dashes, [single, double], "add all alter and as asc between by case count create default delete desc distinct drop else end exists from full group having if in index inner insert into is join key left like limit max min not null offset on or order outer over partition primary references right select set sum table then union unique update values view when where with", ignoresCase: true, hasTypes: false)
        let json = grammar(slashes, [double], "true false null", hasTypes: false)
        let yaml = grammar(hash, [double, single], "true false null yes no", hasTypes: false)
        let css = grammar(#"/\*[\s\S]*?(?:\*/|\z)"#, [double, single], "important", hasTypes: false)
        return [
            "swift": swift, "python": python, "py": python,
            "javascript": script, "js": script, "jsx": script, "typescript": script, "ts": script, "tsx": script,
            "bash": shell, "sh": shell, "zsh": shell, "shell": shell,
            "java": jvm, "kotlin": jvm, "kt": jvm,
            "c": c, "h": c, "cpp": c, "c++": c, "objc": c, "objective-c": c, "csharp": c, "cs": c, "c#": c,
            "go": go, "golang": go, "rust": rust, "rs": rust, "ruby": ruby, "rb": ruby, "php": php, "sql": sql,
            "json": json, "jsonc": json, "yaml": yaml, "yml": yaml, "toml": yaml, "css": css, "scss": css,
        ]
    }()
}
