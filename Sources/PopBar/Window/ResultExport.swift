import Foundation
import cmark_gfm
import cmark_gfm_extensions
import Conditions

/// A result shown as Markdown, made ready to leave the panel (2026-12-06).
///
/// The panel draws a result as Markdown — bold phrases, links kept from the
/// selection, lists — but the raw text is full of `**` and `[words](<address>)`.
/// Copy puts two versions on the clipboard and lets the app it is pasted into
/// choose: `plain` for a text field, a terminal or a code editor, `html` for
/// Notes, Pages, Word, Feishu or Notion, which keep the bold and the links.
/// Replace writes `plain`, as the field it writes back into is usually plain.
///
/// Both come from the same Markdown parser the panel uses (cmark, with the
/// GitHub extensions MarkdownUI turns on), after the same paragraph rule
/// (`ResultParagraphs`), so they hold what the panel shows: `**` inside code —
/// `**kwargs`, `2**8` — stays, as the panel shows it.
struct ResultExport {
    /// The text without Markdown marks: paragraphs separated by a blank line,
    /// list items as `- ` / `1. ` lines, a link as its words.
    let plain: String
    /// The result as an HTML fragment, bold and links included.
    let html: String

    init(markdown: String) {
        let source = ResultParagraphs.splittingLines(markdown)
        let rendered = Self.render(source)
        plain = rendered?.plain ?? markdown
        html = rendered?.html ?? ""
    }

    private static let extensionNames = ["autolink", "strikethrough", "tagfilter", "tasklist", "table"]

    private static func render(_ markdown: String) -> (plain: String, html: String)? {
        cmark_gfm_core_extensions_ensure_registered()
        guard let parser = cmark_parser_new(CMARK_OPT_DEFAULT) else { return nil }
        defer { cmark_parser_free(parser) }
        for name in extensionNames {
            if let ext = cmark_find_syntax_extension(name) { cmark_parser_attach_syntax_extension(parser, ext) }
        }
        cmark_parser_feed(parser, markdown, markdown.utf8.count)
        guard let document = cmark_parser_finish(parser) else { return nil }
        defer { cmark_node_free(document) }

        // Raw HTML in the result is dropped (no CMARK_OPT_UNSAFE): it is LLM
        // output, and the HTML copy is pasted into other apps. A single line
        // break is a line break, as in the panel (`markdownSoftBreakMode`).
        let options = CMARK_OPT_DEFAULT | CMARK_OPT_HARDBREAKS
        guard let htmlC = cmark_render_html(document, options, cmark_parser_get_syntax_extensions(parser))
        else { return nil }
        defer { free(htmlC) }
        let plain = PlainWriter().blocks(of: document).trimmingCharacters(in: .whitespacesAndNewlines)
        return (plain, "<meta charset=\"utf-8\">" + String(cString: htmlC))
    }
}

/// Walks cmark's tree and writes it as plain text. cmark's own plain-text
/// renderer drops the blank line between paragraphs and indents every list.
private struct PlainWriter {

    private func type(_ node: UnsafeMutablePointer<cmark_node>) -> String {
        cmark_node_get_type_string(node).map { String(cString: $0) } ?? ""
    }

    private func children(_ node: UnsafeMutablePointer<cmark_node>) -> [UnsafeMutablePointer<cmark_node>] {
        var out: [UnsafeMutablePointer<cmark_node>] = []
        var child = cmark_node_first_child(node)
        while let c = child { out.append(c); child = cmark_node_next(c) }
        return out
    }

    private func literal(_ node: UnsafeMutablePointer<cmark_node>) -> String {
        cmark_node_get_literal(node).map { String(cString: $0) } ?? ""
    }

    /// The blocks inside `node`, a blank line between each.
    func blocks(of node: UnsafeMutablePointer<cmark_node>) -> String {
        children(node).map(block).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    private func block(_ node: UnsafeMutablePointer<cmark_node>) -> String {
        switch type(node) {
        case "paragraph", "heading", "table_cell":
            return inlines(node)
        case "code_block":
            var code = literal(node)
            if code.hasSuffix("\n") { code.removeLast() }
            return code
        case "html_block":
            return ""
        case "thematic_break":
            return "———"
        case "block_quote":
            return blocks(of: node)
        case "list":
            return list(node)
        case "table":
            return children(node).map(block).joined(separator: "\n")
        case "table_header", "table_row":
            return children(node).map(block).joined(separator: "\t")
        default:
            return blocks(of: node)
        }
    }

    private func list(_ node: UnsafeMutablePointer<cmark_node>) -> String {
        let ordered = cmark_node_get_list_type(node) == CMARK_ORDERED_LIST
        var number = Int(cmark_node_get_list_start(node))
        var lines: [String] = []
        for item in children(node) {
            let marker = ordered ? "\(number). " : "- "
            number += 1
            let body = blocks(of: item).replacingOccurrences(of: "\n\n", with: "\n")
            let indent = String(repeating: " ", count: marker.count)
            let indented = body.split(separator: "\n", omittingEmptySubsequences: false)
                .enumerated().map { $0.offset == 0 ? String($0.element) : indent + $0.element }
                .joined(separator: "\n")
            lines.append(marker + indented)
        }
        return lines.joined(separator: "\n")
    }

    private func inlines(_ node: UnsafeMutablePointer<cmark_node>) -> String {
        children(node).map { child -> String in
            switch type(child) {
            case "text", "code": return literal(child)
            case "softbreak", "linebreak": return "\n"
            case "html_inline": return ""
            default: return inlines(child)   // strong, emph, link, image, strikethrough…
            }
        }.joined()
    }
}

/// How a result's text is to be read. Markdown drops the spaces a line starts
/// with and takes `**` and `#` for marks: right for a model's answer, wrong for
/// text a local tool made (JSON lost its indentation, 2027-01-01).
enum ResultForm: Equatable {
    case markdown
    /// Exactly as it is.
    case plain
    /// Exactly as it is, as code.
    case json

    init(of action: PopBarActionConfig, text: String) {
        // Plain text results from the Markdown plugin are Markdown source or
        // stripped text, so Copy and Replace must keep every mark verbatim.
        // Formatted rich-text output uses `{ type: "markdown" }`, which goes
        // straight to `.result` and keeps `.markdown`.
        if action.kind == .plugin, action.plugin == "dev.xueshi.markdown" {
            self = .plain
            return
        }
        guard action.kind == .transform else { self.init(reading: text); return }
        switch action.op.flatMap(TextTransform.init(rawValue:)) {
        case .jsonPretty, .jsonMinify: self = .json
        case .count, nil: self = .markdown   // a report about the text, laid out for the panel
        default: self = .plain
        }
    }

    /// Text from anything else is Markdown, unless it plainly is not: JSON, or
    /// nothing but paths (`/a/__init__.py` has no bold word in it).
    private init(reading text: String) {
        let lines = text.split(whereSeparator: \.isNewline)
        if let first = text.first(where: { !$0.isWhitespace }), "{[".contains(first), text.utf16.count <= 200_000,
           TextShape.isWhole(.json, text) == true {
            self = .json
        } else if !lines.isEmpty, lines.allSatisfy({ $0.hasPrefix("/") || $0.hasPrefix("~/") }) {
            self = .plain
        } else {
            self = .markdown
        }
    }

    /// `text` as a Markdown code block. The fence is longer than any row of
    /// backticks in the text, so nothing in it can end the block.
    static func codeBlock(_ text: String, language: String) -> String {
        var longest = 0, row = 0
        for character in text {
            row = character == "`" ? row + 1 : 0
            longest = max(longest, row)
        }
        let fence = String(repeating: "`", count: max(3, longest + 1))
        return fence + language + "\n" + text + "\n" + fence
    }
}
