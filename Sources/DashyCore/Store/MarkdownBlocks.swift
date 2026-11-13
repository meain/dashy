import Foundation

/// One list entry. `indent` is the source indent (a tab counts as 4); `number` is the written marker ("1.", "2)")
/// for ordered items and nil for bullets; `checked` is set for task items (`- [ ]` / `- [x]`).
/// Indented lines under an item are part of its `text`, separated by "\n".
public struct MarkdownListItem: Hashable, Sendable {
    public var indent: Int
    public var number: String?
    public var checked: Bool?
    public var text: String
}

public enum MarkdownBlock: Hashable, Sendable {
    case paragraph(String)
    case heading(Int, String)
    case code(lang: String, body: String)
    case table(header: [String], rows: [[String]])
    case list([MarkdownListItem])
    /// The quoted lines with their `>` removed: markdown again, so it can hold lists and code.
    case quote(String)
    case rule
    /// A line that is only `![alt](src)`. `src` is a URL, a `file://` URL or a path.
    case image(alt: String, src: String)
}

/// The one markdown block parser. The in-app view (`MarkdownText`) and the clipboard / export HTML
/// (`MarkdownHTML`) both read these blocks, so a construct is supported in both or in neither.
/// Inline styling (bold, links, code spans) is left to each renderer.
public enum MarkdownParser {
    public static func blocks(_ markdown: String) -> [MarkdownBlock] {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var out: [MarkdownBlock] = []
        var para: [String] = []
        var items: [MarkdownListItem] = []
        var code: [String]?
        var lang = ""
        var fence = "```"
        func flushPara() {
            let p = para.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !p.isEmpty { out.append(.paragraph(p)) }
            para = []
        }
        func flushList() {
            if !items.isEmpty { out.append(.list(items)); items = [] }
        }
        func flush() { flushPara(); flushList() }

        var i = 0
        while i < lines.count {
            let line = lines[i]
            i += 1
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if let c = code {
                // A fence closes only with its own marker, so "~~~" inside a ``` block stays code.
                if trimmed.hasPrefix(fence) {
                    out.append(.code(lang: lang, body: c.joined(separator: "\n")))
                    code = nil
                } else {
                    code!.append(line)
                }
                continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flush()
                fence = String(trimmed.prefix(3))
                lang = String(trimmed.drop { $0 == fence.first }.prefix { $0 != " " })
                code = []
                continue
            }
            if line.contains("|"), i < lines.count, isSeparator(lines[i]) {
                flush()
                let header = splitRow(line)
                var rows: [[String]] = []
                i += 1
                while i < lines.count, lines[i].contains("|"), !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                    rows.append(splitRow(lines[i]))
                    i += 1
                }
                out.append(.table(header: header, rows: rows))
                continue
            }
            if trimmed.isEmpty {
                flushPara()
                // A blank line between two items of one list doesn't end it.
                if !items.isEmpty,
                   let next = lines[i...].first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
                   item(next) != nil, !isRule(next) { continue }
                flushList()
                continue
            }
            if let (alt, src) = imageLine(trimmed) {
                flush()
                out.append(.image(alt: alt, src: src))
                continue
            }
            if let level = headingLevel(trimmed) {
                flush()
                out.append(.heading(level, String(trimmed.dropFirst(level + 1))))
                continue
            }
            if isRule(trimmed) {
                flush()
                out.append(.rule)
                continue
            }
            if trimmed.hasPrefix(">") {
                flush()
                var quote: [String] = []
                i -= 1
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    guard t.hasPrefix(">") else { break }
                    var rest = t.dropFirst()
                    if rest.hasPrefix(" ") { rest = rest.dropFirst() }
                    quote.append(String(rest))
                    i += 1
                }
                out.append(.quote(quote.joined(separator: "\n")))
                continue
            }
            if let it = item(line) {
                flushPara()
                items.append(it)
                continue
            }
            if !items.isEmpty, line.hasPrefix(" ") || line.hasPrefix("\t") {
                items[items.count - 1].text += "\n" + trimmed
                continue
            }
            flushList()
            para.append(line)
        }
        if let c = code { out.append(.code(lang: lang, body: c.joined(separator: "\n"))) }
        flush()
        return out
    }

    // MARK: Lines

    /// `![alt](src)` or `![alt](src "title")` filling the whole line.
    public static func imageLine(_ t: String) -> (alt: String, src: String)? {
        guard t.hasPrefix("!["), t.hasSuffix(")"),
              let m = t.firstMatch(of: /^!\[([^\]]*)\]\(\s*<?([^)<>\s]+)>?(?:\s+"[^"]*")?\s*\)$/) else { return nil }
        return (String(m.1), String(m.2))
    }

    static func headingLevel(_ t: String) -> Int? {
        let level = t.prefix { $0 == "#" }.count
        return (1...6).contains(level) && t.dropFirst(level).hasPrefix(" ") ? level : nil
    }

    /// A thematic break: three or more of `-`, `*` or `_` (spaces allowed between), nothing else on the line.
    public static func isRule(_ line: String) -> Bool {
        let t = line.filter { $0 != " " && $0 != "\t" }
        guard t.count >= 3, let c = t.first, "-*_".contains(c) else { return false }
        return t.allSatisfy { $0 == c }
    }

    static func item(_ line: String) -> MarkdownListItem? {
        guard let r = line.range(of: #"^(\s*)([-*+]|\d{1,9}[.)])\s+"#, options: .regularExpression) else { return nil }
        let head = line[r]
        let indent = head.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        let marker = head.trimmingCharacters(in: .whitespaces)
        var text = String(line[r.upperBound...])
        var checked: Bool?
        if let b = text.range(of: #"^\[([ xX])\]\s+"#, options: .regularExpression) {
            checked = text[b].contains("[ ]") ? false : true
            text = String(text[b.upperBound...])
        }
        return MarkdownListItem(indent: indent, number: marker.first?.isNumber == true ? marker : nil, checked: checked, text: text)
    }

    public static func splitRow(_ line: String) -> [String] {
        var t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|") && !t.hasSuffix("\\|") { t.removeLast() }
        return t.replacingOccurrences(of: "\\|", with: "\u{1}").components(separatedBy: "|")
            .map { $0.replacingOccurrences(of: "\u{1}", with: "|").trimmingCharacters(in: .whitespaces) }
    }

    public static func isSeparator(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.contains("-"), t.contains("|") || t.hasPrefix(":") else { return false }
        return splitRow(t).allSatisfy { $0.range(of: #"^:?-+:?$"#, options: .regularExpression) != nil }
    }
}
