import DashyCore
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
                    rich(p, size: 13, lineSpacing: 2)
                case .heading(let level, let h):
                    rich(h, size: level == 1 ? 16 : level == 2 ? 14.5 : 13.5, weight: .semibold)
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
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.line, lineWidth: 1))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
        }
        .environment(\.openURL, OpenURLAction { MarkdownText.open($0) })
    }

    /// Text with links is drawn by AppKit (link cursor, clicks); the rest stays SwiftUI.
    @ViewBuilder private func rich(_ s: String, size: CGFloat, weight: Font.Weight? = nil, lineSpacing: CGFloat = 0) -> some View {
        let a = MarkdownText.inline(s)
        if MarkdownText.hasLink(a) {
            LinkText(text: a, size: size, weight: weight == .semibold ? .semibold : .regular, lineSpacing: lineSpacing)
        } else {
            Text(MarkdownText.monoCode(a, size: size)).font(Typo.ui(size: size, weight: weight)).lineSpacing(lineSpacing).textSelection(.enabled)
        }
    }

    /// SwiftUI draws inline code in the system monospace; give those runs the mono font from Settings.
    /// The code intent is dropped from those runs because Text lets it override the font attribute.
    static func monoCode(_ a: AttributedString, size: CGFloat) -> AttributedString {
        var out = a
        for run in a.runs {
            guard var intent = run.inlinePresentationIntent, intent.contains(.code) else { continue }
            intent.remove(.code)
            out[run.range].inlinePresentationIntent = intent.isEmpty ? nil : intent
            out[run.range].font = Typo.mono(size: size - 0.5)
            out[run.range].backgroundColor = Palette.codeBackground
        }
        return out
    }

    private func cell(_ s: String, bold: Bool) -> some View {
        rich(s, size: 12.5, weight: bold ? .semibold : nil)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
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
            var a = (try? AttributedString(markdown: $0, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                ?? AttributedString($0)
            autolink(&a)
            return a
        }
    }

    static func hasLink(_ a: AttributedString) -> Bool {
        a.runs.contains { $0.link != nil }
    }

    private static let urlDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// Bare URLs in the text aren't links after markdown parsing, so mark them.
    private static func autolink(_ a: inout AttributedString) {
        let plain = String(a.characters)
        guard plain.contains("://") || plain.contains("mailto:"), let det = urlDetector else { return }
        let ns = plain as NSString
        for m in det.matches(in: plain, range: NSRange(location: 0, length: ns.length)) {
            guard let url = m.url, let sr = Range(m.range, in: plain),
                  let lo = AttributedString.Index(sr.lowerBound, within: a),
                  let hi = AttributedString.Index(sr.upperBound, within: a),
                  a[lo..<hi].link == nil else { continue }
            a[lo..<hi].link = url
        }
    }

    /// Web links go to the default browser and absolute paths to their default app. Anything else
    /// (relative paths, odd schemes) is dropped instead of being handed to the system, which does nothing.
    static func open(_ url: URL) -> OpenURLAction.Result { launch(url) ? .handled : .discarded }

    static func launch(_ url: URL) -> Bool {
        if let scheme = url.scheme?.lowercased() {
            guard ["http", "https", "mailto", "file"].contains(scheme) else { return false }
            NSWorkspace.shared.open(url)
            return true
        }
        guard url.path.hasPrefix("/") else { return false }
        NSWorkspace.shared.open(URL(fileURLWithPath: url.path))
        return true
    }

    /// Only the text up to the last blank line is cached: while a reply streams, that part stays the same
    /// and the rest (usually one paragraph) is all that gets parsed again. Caching the whole text missed
    /// on every chunk and re-parsed the full message.
    static func blocks(_ text: String) -> [Block] {
        guard let (head, tail) = MarkdownSplit.stableCut(text) else { return parseBlocks(text) }
        return MarkdownCache.blocks.value(String(head), parseBlocks) + parseBlocks(String(tail))
    }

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
    static func preview(_ text: String, size: CGFloat) -> AttributedString {
        monoCode(MarkdownCache.preview.value(text, buildPreview), size: size)
    }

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

    /// Two generations instead of recency tracking: when the current one is full it becomes the old one,
    /// and anything still in use moves back on its next hit. Wiping everything at once made every message
    /// on screen re-parse in the same frame. Bounded by key size too, since a long reply can be most of it.
    struct Memo<Value> {
        private var current: [String: Value] = [:]
        private var previous: [String: Value] = [:]
        private var currentBytes = 0
        private let limit = 2000
        private let byteLimit = 4 << 20

        mutating func value(_ key: String, _ make: (String) -> Value) -> Value {
            if let v = current[key] { return v }
            let v = previous.removeValue(forKey: key) ?? make(key)
            if current.count >= limit || currentBytes >= byteLimit {
                previous = current
                current = [:]
                currentBytes = 0
            }
            current[key] = v
            currentBytes += key.utf8.count
            return v
        }
    }
}

/// Text with links, drawn by AppKit so it gets the pointing-hand cursor over links, click handling and selection.
/// SwiftUI's `Text` can't show the link cursor while selection is on.
private struct LinkText: NSViewRepresentable {
    let text: AttributedString
    let size: CGFloat
    var weight: NSFont.Weight = .regular
    var lineSpacing: CGFloat = 0

    final class Coordinator: NSObject, NSTextViewDelegate {
        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            let url = (link as? URL) ?? (link as? String).flatMap { URL(string: $0) }
            guard let url else { return false }
            return MarkdownText.launch(url)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSTextView {
        let tv = NSTextView(frame: .zero)
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = false
        tv.isVerticallyResizable = false
        tv.isHorizontallyResizable = false
        tv.delegate = context.coordinator
        tv.linkTextAttributes = [.foregroundColor: NSColor.controlAccentColor, .cursor: NSCursor.pointingHand]
        return tv
    }

    func updateNSView(_ tv: NSTextView, context: Context) {
        tv.textStorage?.setAttributedString(build())
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView tv: NSTextView, context: Context) -> CGSize? {
        let width = max(20, proposal.width ?? 400)
        guard let container = tv.textContainer, let lm = tv.layoutManager else { return nil }
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        lm.ensureLayout(for: container)
        return CGSize(width: width, height: ceil(lm.usedRect(for: container).height))
    }

    private func build() -> NSAttributedString {
        let out = NSMutableAttributedString()
        let para = NSMutableParagraphStyle()
        para.lineSpacing = lineSpacing
        let fs = FontSettings.shared
        for run in text.runs {
            let s = String(text[run.range].characters)
            let intent = run.inlinePresentationIntent ?? []
            var font: NSFont = intent.contains(.code) ? fs.nsMono(size: size - 0.5) : fs.nsUI(size: size)
            var traits: NSFontTraitMask = []
            if intent.contains(.stronglyEmphasized) || weight >= .semibold { traits.insert(.boldFontMask) }
            if intent.contains(.emphasized) { traits.insert(.italicFontMask) }
            if !traits.isEmpty { font = NSFontManager.shared.convert(font, toHaveTrait: traits) }
            var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: para]
            if intent.contains(.code) { attrs[.backgroundColor] = NSColor(Palette.codeBackground) }
            if intent.contains(.strikethrough) { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link { attrs[.link] = link }
            out.append(NSAttributedString(string: s, attributes: attrs))
        }
        return out
    }
}
