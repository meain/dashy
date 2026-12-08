import Foundation

/// Markdown to HTML for the rich-text clipboard. Inline styles only: Teams, Mail and Notes drop `<style>` blocks.
public enum MarkdownHTML {
    private static let codeFont = "font-family:Menlo,Consolas,monospace;font-size:0.9em;"
    private static let inlineCode = "\(codeFont)background-color:#f0f0f3;padding:1px 4px;border-radius:3px;"
    private static let preStyle = "\(codeFont)background-color:#f4f4f6;padding:8px 10px;border-radius:6px;white-space:pre-wrap;"
    private static let cellStyle = "border:1px solid #d0d0d6;padding:4px 8px;"

    /// A full HTML document for the pasteboard. Teams and similar inputs drop `<p>` margins, so blocks are
    /// separated by an explicit `<p>&nbsp;</p>` (not after a heading, which keeps its own spacing).
    public static func document(_ markdown: String) -> String {
        var body = ""
        let blocks = MarkdownParser.blocks(markdown)
        for (i, b) in blocks.enumerated() {
            body += block(b)
            if i < blocks.count - 1 {
                if case .heading = b { continue }
                body += "<p>&nbsp;</p>"
            }
        }
        return "<html><head><meta charset=\"utf-8\"></head><body>\(body)</body></html>"
    }

    /// `web` is for a page served to a browser: mermaid blocks stay as `<pre class="mermaid">` for the page to
    /// draw, and an image whose source is a `/f/…` path on the share server is kept. `localImages` keeps any other
    /// source too (a page shown from a file next to its images).
    /// `highlight` colours a code block: it gets the fence's info string and the code and returns the HTML to put
    /// inside `<code>` (already escaped), or nil to leave the block plain. The core has no highlighter of its own.
    public typealias Colorizer = (_ info: String, _ code: String) -> String?

    public static func html(_ markdown: String, web: Bool = false, localImages: Bool = false, highlight: Colorizer? = nil) -> String {
        MarkdownParser.blocks(markdown).map { block($0, web: web, local: localImages, highlight: highlight) }.joined()
    }

    /// The fenced code blocks of a markdown text as (info string, code), in order, nested ones included.
    public static func codeBlocks(_ markdown: String) -> [(info: String, code: String)] {
        var out: [(String, String)] = []
        for b in MarkdownParser.blocks(markdown) {
            switch b {
            case .code(let info, let body): out.append((info, body))
            case .quote(let q): out += codeBlocks(q)
            default: break
            }
        }
        return out
    }

    private static func block(_ b: MarkdownBlock, web: Bool = false, local: Bool = false, highlight: Colorizer? = nil) -> String {
        switch b {
        case .paragraph(let p):
            return "<p>\(p.components(separatedBy: "\n").map(inline).joined(separator: "<br>"))</p>"
        case .heading(let level, let text):
            return "<h\(level)>\(inline(text))</h\(level)>"
        case .code(let lang, let body):
            if web, lang == "mermaid" { return "<pre class=\"mermaid\">\(escape(body))</pre>" }
            if let colored = highlight?(lang, body) { return "<pre class=\"hl\" style=\"\(preStyle)\"><code>\(colored)</code></pre>" }
            return "<pre style=\"\(preStyle)\"><code>\(escape(body))</code></pre>"
        case .rule:
            return "<hr>"
        case .image(let alt, let src):
            // Local files can't load from pasted HTML, so they stay as their alt text.
            guard src.hasPrefix("http://") || src.hasPrefix("https://") || (web && src.hasPrefix("/f/")) || (local && !src.lowercased().hasPrefix("javascript:")) else { return "<p>\(escape(alt.isEmpty ? src : alt))</p>" }
            return "<p><img src=\"\(escape(src))\" alt=\"\(escape(alt))\" style=\"max-width:100%;\"></p>"
        case .quote(let q):
            return "<blockquote style=\"margin:0 0 0 4px;padding-left:10px;border-left:3px solid #d0d0d6;color:#555;\">\(html(q, web: web, localImages: local, highlight: highlight))</blockquote>"
        case .table(let header, let rows):
            var out = "<table style=\"border-collapse:collapse;\"><tr>"
            out += header.map { "<th style=\"\(cellStyle)background-color:#f4f4f6;text-align:left;\">\(inline($0))</th>" }.joined()
            out += "</tr>"
            for r in rows {
                out += "<tr>" + (0..<header.count).map { c in
                    "<td style=\"\(cellStyle)\">\(inline(c < r.count ? r[c] : ""))</td>"
                }.joined() + "</tr>"
            }
            return out + "</table>"
        case .list(let items):
            var out = ""
            var open: [(indent: Int, tag: String)] = []
            for it in items {
                let tag = it.number == nil ? "ul" : "ol"
                while let t = open.last, t.indent > it.indent { out += "</li></\(t.tag)>"; open.removeLast() }
                if let t = open.last, t.indent == it.indent {
                    out += "</li>"
                    if t.tag != tag { out += "</\(t.tag)><\(tag)>"; open[open.count - 1].tag = tag }
                } else {
                    out += "<\(tag)>"
                    open.append((it.indent, tag))
                }
                let box = it.checked.map { $0 ? "☑ " : "☐ " } ?? ""
                out += "<li>\(box)\(inline(it.text))"
            }
            while let t = open.popLast() { out += "</li></\(t.tag)>" }
            return out
        }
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

    public static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
