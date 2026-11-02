import Foundation

/// Markdown to HTML for the rich-text clipboard. Inline styles only: Teams, Mail and Notes drop `<style>` blocks.
public enum MarkdownHTML {
    private static let codeFont = "font-family:Menlo,Consolas,monospace;font-size:0.9em;"
    private static let inlineCode = "\(codeFont)background-color:#f0f0f3;padding:1px 4px;border-radius:3px;"
    private static let preStyle = "\(codeFont)background-color:#f4f4f6;padding:8px 10px;border-radius:6px;white-space:pre-wrap;"
    private static let cellStyle = "border:1px solid #d0d0d6;padding:4px 8px;"

    /// A full HTML document for the pasteboard.
    public static func document(_ markdown: String) -> String {
        "<html><head><meta charset=\"utf-8\"></head><body>\(html(markdown))</body></html>"
    }

    public static func html(_ markdown: String) -> String {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var out = ""
        var para: [String] = []
        var list: [(indent: Int, tag: String)] = []
        var i = 0

        func flushPara() {
            if !para.isEmpty { out += "<p>\(para.map(inline).joined(separator: "<br>"))</p>"; para = [] }
        }
        func closeList() {
            while let t = list.popLast() { out += "</li></\(t.tag)>" }
        }

        while i < lines.count {
            let line = lines[i]
            i += 1
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                flushPara(); closeList()
                var body: [String] = []
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    body.append(lines[i]); i += 1
                }
                i += 1
                out += "<pre style=\"\(preStyle)\"><code>\(escape(body.joined(separator: "\n")))</code></pre>"
                continue
            }
            if trimmed.isEmpty {
                flushPara()
                // A blank line between two items of one list doesn't end it.
                if !list.isEmpty, let next = lines[i...].first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
                   item(next) != nil { continue }
                closeList()
                continue
            }
            if line.contains("|"), i < lines.count, isSeparator(lines[i]) {
                flushPara(); closeList()
                let header = splitRow(line)
                var rows: [[String]] = []
                i += 1
                while i < lines.count, lines[i].contains("|"), !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                    rows.append(splitRow(lines[i])); i += 1
                }
                out += "<table style=\"border-collapse:collapse;\"><tr>"
                out += header.map { "<th style=\"\(cellStyle)background-color:#f4f4f6;text-align:left;\">\(inline($0))</th>" }.joined()
                out += "</tr>"
                for r in rows {
                    out += "<tr>" + (0..<header.count).map { c in
                        "<td style=\"\(cellStyle)\">\(inline(c < r.count ? r[c] : ""))</td>"
                    }.joined() + "</tr>"
                }
                out += "</table>"
                continue
            }
            if let level = headingLevel(trimmed) {
                flushPara(); closeList()
                out += "<h\(level)>\(inline(String(trimmed.dropFirst(level + 1))))</h\(level)>"
                continue
            }
            if trimmed.range(of: #"^([-*_])(\s*\1){2,}$"#, options: .regularExpression) != nil {
                flushPara(); closeList()
                out += "<hr>"
                continue
            }
            if trimmed.hasPrefix(">") {
                flushPara(); closeList()
                var quote: [String] = []
                var j = i - 1
                while j < lines.count, lines[j].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    var q = lines[j].trimmingCharacters(in: .whitespaces).dropFirst()
                    if q.hasPrefix(" ") { q = q.dropFirst() }
                    quote.append(String(q)); j += 1
                }
                i = j
                out += "<blockquote style=\"margin:0 0 0 4px;padding-left:10px;border-left:3px solid #d0d0d6;color:#555;\">\(html(quote.joined(separator: "\n")))</blockquote>"
                continue
            }
            if let (indent, tag, text) = item(line) {
                flushPara()
                while let t = list.last, t.indent > indent { out += "</li></\(t.tag)>"; list.removeLast() }
                if let t = list.last, t.indent == indent {
                    out += "</li>"
                    if t.tag != tag { out += "</\(t.tag)><\(tag)>"; list[list.count - 1].tag = tag }
                } else {
                    out += "<\(tag)>"
                    list.append((indent, tag))
                }
                out += "<li>\(inline(text))"
                continue
            }
            if !list.isEmpty, line.hasPrefix("  ") || line.hasPrefix("\t") {
                out += "<br>\(inline(trimmed))"
                continue
            }
            closeList()
            para.append(line)
        }
        flushPara(); closeList()
        return out
    }

    // MARK: Blocks

    private static func headingLevel(_ t: String) -> Int? {
        let level = t.prefix { $0 == "#" }.count
        return (1...6).contains(level) && t.dropFirst(level).hasPrefix(" ") ? level : nil
    }

    private static func item(_ line: String) -> (indent: Int, tag: String, text: String)? {
        guard let r = line.range(of: #"^(\s*)([-*+]|\d+[.)])\s+"#, options: .regularExpression) else { return nil }
        let head = line[r]
        let indent = head.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        let marker = head.trimmingCharacters(in: .whitespaces)
        return (indent, marker.first?.isNumber == true ? "ol" : "ul", String(line[r.upperBound...]))
    }

    private static func splitRow(_ line: String) -> [String] {
        var t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|") && !t.hasSuffix("\\|") { t.removeLast() }
        return t.replacingOccurrences(of: "\\|", with: "\u{1}").components(separatedBy: "|")
            .map { $0.replacingOccurrences(of: "\u{1}", with: "|").trimmingCharacters(in: .whitespaces) }
    }

    private static func isSeparator(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.contains("-"), t.contains("|") || t.hasPrefix(":") else { return false }
        return splitRow(t).allSatisfy { $0.range(of: #"^:?-+:?$"#, options: .regularExpression) != nil }
    }

    // MARK: Inline

    static func inline(_ s: String) -> String {
        guard let a = try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else {
            return escape(s).replacingOccurrences(of: "\n", with: "<br>")
        }
        var out = ""
        for run in a.runs {
            var t = escape(String(a[run.range].characters)).replacingOccurrences(of: "\n", with: "<br>")
            let intent = run.inlinePresentationIntent ?? []
            if intent.contains(.code) { t = "<code style=\"\(inlineCode)\">\(t)</code>" }
            if intent.contains(.stronglyEmphasized) { t = "<b>\(t)</b>" }
            if intent.contains(.emphasized) { t = "<i>\(t)</i>" }
            if intent.contains(.strikethrough) { t = "<s>\(t)</s>" }
            if let link = run.link { t = "<a href=\"\(escape(link.absoluteString))\">\(t)</a>" }
            out += t
        }
        return out
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
