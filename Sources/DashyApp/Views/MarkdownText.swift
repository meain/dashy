import SwiftUI

/// Lightweight markdown: fenced code blocks, headings, bullets and inline styling.
struct MarkdownText: View {
    let text: String

    enum Block: Hashable {
        case paragraph(String)
        case heading(Int, String)
        case code(lang: String, body: String)
        case table(header: [String], rows: [[String]])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(MarkdownText.blocks(text).enumerated()), id: \.offset) { _, b in
                switch b {
                case .paragraph(let p):
                    Text(MarkdownText.inline(p))
                        .font(Typo.ui(size: 13))
                        .lineSpacing(2)
                        .textSelection(.enabled)
                case .heading(let level, let h):
                    Text(MarkdownText.inline(h))
                        .font(Typo.ui(size: level == 1 ? 16 : level == 2 ? 14.5 : 13.5, weight: .semibold))
                        .textSelection(.enabled)
                case .code(_, let body):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(body)
                            .font(Typo.ui(size: 12, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(10)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.subtle.opacity(0.55), in: RoundedRectangle(cornerRadius: 6))
                case .table(let header, let rows):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                            GridRow {
                                ForEach(Array(header.enumerated()), id: \.offset) { _, c in
                                    cell(c, bold: true).background(Palette.subtle)
                                }
                            }
                            ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                                GridRow {
                                    ForEach(0..<header.count, id: \.self) { i in
                                        cell(i < r.count ? r[i] : "", bold: false)
                                    }
                                }
                            }
                        }
                    }
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.line, lineWidth: 1))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
        }
    }

    private func cell(_ s: String, bold: Bool) -> some View {
        Text(MarkdownText.inline(s))
            .font(Typo.ui(size: 12.5, weight: bold ? .semibold : .regular))
            .textSelection(.enabled)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: 360, alignment: .leading)
            .overlay(alignment: .bottom) { Rectangle().fill(Palette.line).frame(height: 0.5) }
    }

    static func splitRow(_ line: String) -> [String] {
        var t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|") && !t.hasSuffix("\\|") { t.removeLast() }
        return t.replacingOccurrences(of: "\\|", with: "\u{1}")
            .components(separatedBy: "|")
            .map { $0.replacingOccurrences(of: "\u{1}", with: "|").trimmingCharacters(in: .whitespaces) }
    }

    static func isSeparator(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.contains("-"), t.contains("|") || t.hasPrefix(":") else { return false }
        return splitRow(t).allSatisfy { $0.range(of: #"^:?-+:?$"#, options: .regularExpression) != nil }
    }

    static func inline(_ s: String) -> AttributedString {
        MarkdownCache.inline.value(s) {
            (try? AttributedString(markdown: $0, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                ?? AttributedString($0)
        }
    }

    static func blocks(_ text: String) -> [Block] { MarkdownCache.blocks.value(text, parseBlocks) }

    private static func parseBlocks(_ text: String) -> [Block] {
        var out: [Block] = []
        var para: [String] = []
        var code: [String]?
        var lang = ""
        func flush() {
            let p = para.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !p.isEmpty { out.append(.paragraph(p)) }
            para = []
        }
        let lines = text.components(separatedBy: "\n")
        var i = 0
        while i < lines.count {
            let line = lines[i]
            i += 1
            if code == nil, line.contains("|"), i < lines.count, isSeparator(lines[i]) {
                flush()
                let header = splitRow(line)
                var rows: [[String]] = []
                i += 1
                while i < lines.count, lines[i].contains("|"),
                      !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                    rows.append(splitRow(lines[i]))
                    i += 1
                }
                out.append(.table(header: header, rows: rows))
                continue
            }
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                if let c = code {
                    out.append(.code(lang: lang, body: c.joined(separator: "\n")))
                    code = nil
                } else {
                    flush()
                    lang = String(line.trimmingCharacters(in: .whitespaces).dropFirst(3))
                    code = []
                }
                continue
            }
            if code != nil { code!.append(line); continue }
            if line.hasPrefix("#") {
                let level = line.prefix { $0 == "#" }.count
                if level <= 4, line.dropFirst(level).hasPrefix(" ") {
                    flush()
                    out.append(.heading(level, String(line.dropFirst(level + 1))))
                    continue
                }
            }
            if line.trimmingCharacters(in: .whitespaces).isEmpty { flush(); continue }
            // Bullets render as "•" so they read well without full list layout.
            var l = line
            if let r = l.range(of: #"^(\s*)[-*] "#, options: .regularExpression) {
                let indent = l[r].prefix { $0 == " " }
                l = indent + "• " + l[r.upperBound...]
            }
            para.append(l)
        }
        if let c = code { out.append(.code(lang: lang, body: c.joined(separator: "\n"))) }
        flush()
        return out
    }
}

extension MarkdownText {
    /// Flattens markdown into one styled string so a card can clamp it with `lineLimit`.
    static func preview(_ text: String) -> AttributedString { MarkdownCache.preview.value(text, buildPreview) }

    private static func buildPreview(_ text: String) -> AttributedString {
        var out = AttributedString()
        for b in blocks(text) {
            var piece: AttributedString
            switch b {
            case .paragraph(let p):
                piece = inline(p)
            case .heading(_, let h):
                piece = inline("**\(h)**")
            case .code(_, let body):
                piece = AttributedString(body)
                piece.inlinePresentationIntent = .code
            case .table(let header, let rows):
                piece = inline(([header] + rows).map { $0.joined(separator: " · ") }.joined(separator: "\n"))
            }
            if !out.characters.isEmpty { out += AttributedString("\n") }
            out += piece
        }
        return out
    }
}

/// Parsed markdown by source text. Views re-render often (cards tick every few seconds, the pane on every
/// selection) and `AttributedString(markdown:)` is slow, while the texts themselves rarely change.
@MainActor
enum MarkdownCache {
    static var inline = Memo<AttributedString>()
    static var blocks = Memo<[MarkdownText.Block]>()
    static var preview = Memo<AttributedString>()

    struct Memo<Value> {
        private var values: [String: Value] = [:]
        /// Plenty for every message on screen; past it, start over rather than track recency.
        private let limit = 4000

        mutating func value(_ key: String, _ make: (String) -> Value) -> Value {
            if let v = values[key] { return v }
            let v = make(key)
            if values.count >= limit { values.removeAll(keepingCapacity: true) }
            values[key] = v
            return v
        }
    }
}
