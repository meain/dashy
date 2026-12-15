import DashyCore
import SwiftUI

/// Lightweight markdown: fenced code blocks, headings, bullets and inline styling.
struct MarkdownText: View {
    let text: String
    /// While this message is read aloud: the sentence and word to highlight.
    var speech: SpeechCursor?
    /// With a prefix, each block gets the id "prefix#index" so the chat can scroll to the block being read.
    var idPrefix: String?
    /// In an agent's thread, inline-code file paths that exist in its working directory become links.
    @Environment(\.viewerAgent) private var agent
    @Environment(AppModel.self) private var model: AppModel?

    typealias Block = MarkdownBlock

    var body: some View {
        // Read here, not only inside the ForEach rows, so a path link that resolves draws this text again.
        let _ = agent != nil && text.contains("`") ? PathLinks.shared.generation : 0
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(MarkdownText.blocks(text).enumerated()), id: \.offset) { i, b in
                Group {
                switch b {
                case .paragraph(let p):
                    rich(p, size: 13, lineSpacing: 2, highlight: speech?.block == i ? speech : nil)
                case .heading(let level, let h):
                    rich(h, size: level == 1 ? 16 : level == 2 ? 14.5 : 13.5, weight: .semibold, highlight: speech?.block == i ? speech : nil)
                case .code(let lang, let body):
                    if lang.lowercased() == "mermaid", MermaidRenderer.isInstalled {
                        MermaidBlock(code: body)
                    } else {
                        CodeBlockView(code: body, language: lang)
                    }
                case .rule:
                    Palette.line.frame(height: 1).padding(.vertical, 4)
                case .image(let alt, let src):
                    MarkdownImage(alt: alt, src: src)
                case .list(let items):
                    rich(MarkdownText.flatten(items), size: 13, lineSpacing: 2, highlight: speech?.block == i ? speech : nil)
                case .quote(let q):
                    Group {
                        // One plain paragraph keeps the read-aloud highlight; anything richer nests.
                        if case .paragraph(let p)? = MarkdownText.blocks(q).first, MarkdownText.blocks(q).count == 1 {
                            rich(p, size: 13, lineSpacing: 2, highlight: speech?.block == i ? speech : nil)
                        } else {
                            MarkdownText(text: q)
                        }
                    }
                        .padding(.leading, 12)
                        .overlay(alignment: .leading) { Palette.line.frame(width: 3).clipShape(Capsule()) }
                case .table(let header, let rows):
                    // Columns size to their content; a table wider than the pane scrolls sideways.
                    ViewThatFits(in: .horizontal) {
                        tableGrid(header, rows)
                        ScrollView(.horizontal, showsIndicators: true) {
                            tableGrid(header, rows).fixedSize(horizontal: true, vertical: false).padding(.bottom, 8)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                }
                .id(idPrefix.map { "\($0)#\(i)" } ?? "block-\(i)")
            }
        }
        .environment(\.openURL, OpenURLAction { MarkdownText.open($0) })
    }

    /// Text with links is drawn by AppKit (link cursor, clicks); the rest stays SwiftUI.
    @ViewBuilder private func rich(_ s: String, size: CGFloat, weight: Font.Weight? = nil, lineSpacing: CGFloat = 0,
                                   highlight: SpeechCursor? = nil) -> some View {
        let a = withPathLinks(MarkdownText.inline(s), source: s)
        if MarkdownText.hasLink(a) || MarkdownText.hasBullet(s) {
            LinkText(text: a, size: size, weight: weight == .semibold ? .semibold : .regular, lineSpacing: lineSpacing, highlight: highlight,
                     openFile: openFile)
        } else {
            Text(MarkdownText.highlighted(MarkdownText.monoCode(a, size: size), highlight)).font(Typo.ui(size: size, weight: weight)).lineSpacing(lineSpacing).textSelection(.enabled)
        }
    }

    /// `a` with its file-path code spans linked, in an agent's thread. Text without a path-like code span returns
    /// at once and never reads the agent or the resolver, so it doesn't draw again when a path elsewhere resolves.
    private func withPathLinks(_ a: AttributedString, source s: String) -> AttributedString {
        guard let agent, model != nil else { return a }
        let refs = MarkdownText.pathRefs(s)
        guard !refs.isEmpty else { return a }
        return PathLinks.shared.linked(a, source: s, refs: refs, cwd: agent.record.cwd)
    }

    /// Opens a path link in the file popup at the line. ⌘-click goes to the agent's Review, on the Files tab
    /// (the same route as the open_file tool).
    private var openFile: ((URL) -> Void)? {
        guard let agent, let model else { return nil }
        return { url in
            guard let t = PathLinks.target(of: url) else { return }
            if NSApp.currentEvent?.modifierFlags.contains(.command) == true {
                model.store.onOpenCode?(agent, t.root, t.path, t.line, nil)
            } else {
                model.openFilePopup(model.reviewState(for: agent.parent ?? agent), repo: t.root, path: t.path, line: t.line)
            }
        }
    }

    /// Inline code spans of `s` that look like file paths, by span text. Cached by source text.
    static func pathRefs(_ s: String) -> [String: PathRef] {
        guard s.contains("`") else { return [:] }
        return MarkdownCache.pathRefs.value(s) { s in
            let a = inline(s)
            var out: [String: PathRef] = [:]
            for run in a.runs where run.link == nil && (run.inlinePresentationIntent?.contains(.code) ?? false) {
                let t = String(a[run.range].characters)
                if out[t] == nil, let ref = PathRef.parse(t) { out[t] = ref }
            }
            return out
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

    /// The sentence being read gets a soft wash and the word a solid chip. Offsets are characters of the block's plain text.
    static func highlighted(_ a: AttributedString, _ h: SpeechCursor?) -> AttributedString {
        guard let h else { return a }
        var out = a
        let n = a.characters.count
        func range(_ r: Range<Int>) -> Range<AttributedString.Index>? {
            let lo = min(max(r.lowerBound, 0), n), hi = min(max(r.upperBound, 0), n)
            guard lo < hi else { return nil }
            return out.characters.index(out.startIndex, offsetBy: lo)..<out.characters.index(out.startIndex, offsetBy: hi)
        }
        if let r = range(h.sentence) { out[r].backgroundColor = Palette.readingSentence }
        if let w = h.word, let r = range(w) {
            out[r].backgroundColor = Palette.readingWord
            out[r].foregroundColor = .white
        }
        return out
    }

    /// The message as blocks of plain text, in the same order the transcript draws them.
    static func speechBlocks(_ text: String) -> [SpeechBlock] {
        blocks(text).map { b in
            switch b {
            case .paragraph(let p): SpeechBlock(kind: .text, text: String(inline(p).characters))
            case .heading(_, let h): SpeechBlock(kind: .heading, text: String(inline(h).characters))
            case .code: SpeechBlock(kind: .code, text: "")
            case .table: SpeechBlock(kind: .table, text: "")
            case .rule: SpeechBlock(kind: .text, text: "")
            case .image(let alt, _): SpeechBlock(kind: .text, text: alt)
            case .list(let items): SpeechBlock(kind: .text, text: String(inline(flatten(items)).characters))
            case .quote(let q): SpeechBlock(kind: .text, text: String(inline(q).characters))
            }
        }
    }

    private func tableGrid(_ header: [String], _ rows: [[String]]) -> some View {
        // Subview order is what TableLayout expects: header band, header cells, then per body row a divider and its cells.
        TableLayout(cols: header.count) {
            Palette.subtle
            ForEach(Array(header.enumerated()), id: \.offset) { _, c in
                cell(c, bold: true)
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                Palette.line
                ForEach(0..<header.count, id: \.self) { i in
                    cell(i < r.count ? r[i] : "", bold: false)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.line, lineWidth: 1))
    }

    private func cell(_ s: String, bold: Bool) -> some View {
        rich(s.isEmpty ? "\u{200B}" : s, size: 12.5, weight: bold ? .semibold : nil)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(alignment: .leading)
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

    /// List lines (laid out by `flatten`) are drawn by AppKit, where a wrapped line can be
    /// indented under the text instead of under the bullet. SwiftUI's `Text` has no per-line indent.
    static func hasBullet(_ s: String) -> Bool {
        bulletRegex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }
    private static let bulletRegex = try! NSRegularExpression(pattern: #"(^|\n) *(•|☐|☑|\d{1,9}[.)]) "#)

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

    /// Set at launch: where a clicked `dashy://` link goes (`AppModel.handleLink`). Without it such links are dropped.
    nonisolated(unsafe) static var dashyLinkHandler: ((URL) -> Void)?

    static func launch(_ url: URL) -> Bool {
        if let scheme = url.scheme?.lowercased() {
            if LinkRouter.schemes.contains(scheme) {
                guard let h = dashyLinkHandler else { return false }
                h(url)
                return true
            }
            guard ["http", "https", "mailto", "file"].contains(scheme) else { return false }
            NSWorkspace.shared.open(URL(string: LinkLookup.openTarget(url.absoluteString)) ?? url)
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
        guard let (head, tail) = MarkdownSplit.stableCut(text) else { return MarkdownParser.blocks(text) }
        return MarkdownCache.blocks.value(String(head), MarkdownParser.blocks) + MarkdownParser.blocks(String(tail))
    }

    /// A list as text lines ("• ", "☐ ", "1. " markers, source indent kept) for the AppKit text view, which hangs
    /// wrapped lines under the marker. Lines under an item are indented so they read as its continuation.
    static func flatten(_ items: [MarkdownListItem]) -> String {
        items.map { it in
            let pad = String(repeating: " ", count: it.indent)
            let marker = it.checked.map { $0 ? "☑" : "☐" } ?? it.number ?? "•"
            let lines = it.text.components(separatedBy: "\n")
            return ([pad + marker + " " + lines[0]] + lines.dropFirst().map { pad + "  " + $0 }).joined(separator: "\n")
        }.joined(separator: "\n")
    }
}

/// An image block: a local path, `file://` URL or http(s) URL, scaled down to the pane and never up.
struct MarkdownImage: View {
    let alt: String
    let src: String
    @ViewState private var image: NSImage?
    @ViewState private var failed = false
    @Environment(AppModel.self) private var model: AppModel?
    @Environment(\.viewerAgent) private var agent

    init(alt: String, src: String) {
        self.alt = alt
        self.src = src
        _image = ViewState(initialValue: ViewerItem.cachedLink(src))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // The source above the picture, so it can be copied or checked.
            Text(src)
                .font(Typo.mono(size: 11)).foregroundStyle(.tertiary)
                .lineLimit(1).truncationMode(.middle)
                .textSelection(.enabled)
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
                    .frame(maxWidth: image.size.width, maxHeight: image.size.height)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .help(alt)
                    .openableImage(copy: src, open)
            } else {
                Text(failed ? "Can't load image: \(alt.isEmpty ? src : alt)" : "Loading image…")
                    .font(Typo.ui(size: 12)).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: src) {
            image = ViewerItem.cachedLink(src); failed = false
            let loaded = await ViewerItem.loadLink(src)
            if loaded == nil { failed = true } else { image = loaded }
        }
    }

    /// Opens the viewer among the thread's images when drawn in a thread, alone otherwise.
    private func open() {
        guard let model else { return }
        let id = ViewerItem.markdownId(src)
        if let agent, agent.viewerItems().contains(where: { $0.id == id }) {
            model.openImage(id, in: agent)
        } else {
            model.imageViewer = ImageViewerState(items: [.markdown(src: src, alt: alt)], index: 0)
        }
    }
}

extension MarkdownText {
    /// Flattens markdown into one styled string so a card can clamp it with `lineLimit`.
    static func preview(_ text: String, size: CGFloat) -> AttributedString {
        monoCode(previewPlain(text), size: size)
    }

    /// The flattened preview before `monoCode`, for the AppKit text view, which reads the code intent itself.
    static func previewPlain(_ text: String) -> AttributedString {
        MarkdownCache.preview.value(text, buildPreview)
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
            case .rule:
                piece = AttributedString("———")
            case .image(let alt, let src):
                piece = AttributedString("🖼 " + (alt.isEmpty ? src : alt))
            case .list(let items):
                piece = inline(flatten(items))
            case .quote(let q):
                piece = inline(q)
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
    static var pathRefs = Memo<[String: PathRef]>()
    /// Inline text with its path links, by resolver generation, working directory and source text.
    static var linked = Memo<AttributedString>()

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

/// Which inline-code paths in replies are real files, checked off the main thread and remembered, so a render
/// never touches the filesystem. Text with path-like spans reads `generation`, which goes up (batched) when a
/// check finds a file, so that text draws again with its link.
@MainActor @Observable
final class PathLinks {
    static let shared = PathLinks()
    nonisolated static let scheme = "dashy-chat-file"

    private(set) var generation = 0

    struct Target: Hashable, Sendable {
        var root: String
        var path: String
        var line: Int?
    }

    /// By "cwd \0 path": the file it resolved to, or nil with when it was checked (a missing file is checked
    /// again after a while, since the agent may write it after naming it).
    @ObservationIgnored private var known: [String: (root: String, path: String)?] = [:]
    @ObservationIgnored private var missingAt: [String: Date] = [:]
    @ObservationIgnored private var pending: Set<String> = []
    @ObservationIgnored private var bumpQueued = false

    func linked(_ a: AttributedString, source: String, refs: [String: PathRef], cwd: String) -> AttributedString {
        let gen = generation
        return MarkdownCache.linked.value("\(gen)\u{0}\(cwd)\u{0}\(source)") { _ in
            var out = a
            for run in a.runs where run.link == nil && (run.inlinePresentationIntent?.contains(.code) ?? false) {
                guard let ref = refs[String(a[run.range].characters)], let hit = lookup(ref, cwd: cwd) else { continue }
                out[run.range].link = Self.url(Target(root: hit.root, path: hit.path, line: ref.line))
            }
            return out
        }
    }

    /// The resolved file, or nil when it is missing or not checked yet (then a check is queued).
    private func lookup(_ ref: PathRef, cwd: String) -> (root: String, path: String)? {
        let key = cwd + "\u{0}" + ref.path
        if let v = known[key] {
            if v != nil { return v }
            if let at = missingAt[key], Date().timeIntervalSince(at) < 20 { return nil }
        }
        guard pending.insert(key).inserted else { return nil }
        Task.detached(priority: .utility) {
            let r = PathRef.resolve(ref, cwd: cwd)
            await self.finish(key, r)
        }
        return nil
    }

    private func finish(_ key: String, _ r: (root: String, path: String)?) {
        pending.remove(key)
        if known.count > 5000 { known = [:]; missingAt = [:] }
        known[key] = .some(r)
        if r == nil { missingAt[key] = Date(); return }
        missingAt[key] = nil
        guard !bumpQueued else { return }
        bumpQueued = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            self.bumpQueued = false
            self.generation += 1
        }
    }

    nonisolated static func url(_ t: Target) -> URL? {
        var c = URLComponents()
        c.scheme = scheme
        c.host = "open"
        c.queryItems = [URLQueryItem(name: "root", value: t.root), URLQueryItem(name: "path", value: t.path)]
            + (t.line.map { [URLQueryItem(name: "line", value: String($0))] } ?? [])
        return c.url
    }

    nonisolated static func target(of url: URL) -> Target? {
        guard url.scheme == scheme, let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        func q(_ n: String) -> String? { c.queryItems?.first { $0.name == n }?.value }
        guard let root = q("root"), let path = q("path") else { return nil }
        return Target(root: root, path: path, line: q("line").flatMap(Int.init))
    }
}

/// A card's markdown preview, clamped to `lines`. Plain text stays SwiftUI; text with bullets is drawn by AppKit
/// (clicks pass through to the card) so a wrapped bullet line hangs under its text.
struct MarkdownPreview: View {
    let text: String
    let size: CGFloat
    let lines: Int
    var secondary = false

    var body: some View {
        let plain = MarkdownText.previewPlain(text)
        if MarkdownText.hasBullet(String(plain.characters)) {
            LinkText(text: plain, size: size, maxLines: lines, color: secondary ? .secondaryLabelColor : .labelColor, passive: true)
        } else if secondary {
            Text(MarkdownText.preview(text, size: size)).font(Typo.ui(size: size)).foregroundStyle(.secondary).lineLimit(lines)
        } else {
            Text(MarkdownText.preview(text, size: size)).font(Typo.ui(size: size)).lineLimit(lines)
        }
    }
}

/// Keeps its text container as wide as the frame it is given, so the wrap always matches the size SwiftUI picked.
private final class WrappingTextView: NSTextView {
    /// A preview inside a card: it never takes the click, so the card underneath still gets it.
    var passive = false

    override func hitTest(_ point: NSPoint) -> NSView? { passive ? nil : super.hitTest(point) }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if newSize.width > 0, textContainer?.containerSize.width != newSize.width {
            textContainer?.containerSize = NSSize(width: newSize.width, height: .greatestFiniteMagnitude)
            layoutManager?.ensureLayout(for: textContainer!)
            needsDisplay = true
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
    var highlight: SpeechCursor?
    /// Zero for no limit; otherwise the text is cut with an ellipsis after this many lines.
    var maxLines = 0
    var color: NSColor = .labelColor
    var passive = false
    /// Opens a file-path link (`PathLinks`); without it those links do nothing.
    var openFile: ((URL) -> Void)?

    /// What `build()` depends on. The fonts are part of it so a change in Settings rebuilds the text.
    struct Inputs: Hashable {
        var text: AttributedString
        var size: CGFloat
        var weight: NSFont.Weight
        var lineSpacing: CGFloat
        var highlight: SpeechCursor?
        var maxLines: Int
        var color: NSColor
        var ui: NSFont
        var mono: NSFont
    }

    /// Measured heights shared by every `LinkText`: switching to an agent builds its views again, and the same
    /// text at the same width needn't be laid out a second time. Bounded; cleared when full.
    @MainActor private enum SharedHeights {
        struct Key: Hashable { let inputs: Inputs; let width: CGFloat }
        static var values: [Key: CGFloat] = [:]
        static func get(_ k: Key) -> CGFloat? { values[k] }
        static func set(_ k: Key, _ h: CGFloat) {
            if values.count >= 3000 { values.removeAll(keepingCapacity: true) }
            values[k] = h
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        /// The last built string and its inputs. SwiftUI calls `updateNSView` and `sizeThatFits` (several widths)
        /// on every layout pass, and rebuilding the string and a fresh text stack for each was a large part of
        /// a streamed update.
        var inputs: Inputs?
        var built = NSAttributedString()
        /// Measured height per proposed width, for `built`.
        var heights: [CGFloat: CGFloat] = [:]
        /// Whether `storage` holds `built`.
        var measured = false
        /// One scratch text stack for measuring, reused across widths.
        lazy var storage: NSTextStorage = {
            let s = NSTextStorage()
            s.addLayoutManager(layoutManager)
            return s
        }()
        lazy var layoutManager: NSLayoutManager = {
            let lm = NSLayoutManager()
            let c = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
            c.lineFragmentPadding = 0
            lm.addTextContainer(c)
            return lm
        }()

        var openFile: ((URL) -> Void)?

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            let url = (link as? URL) ?? (link as? String).flatMap { URL(string: $0) }
            guard let url else { return false }
            if url.scheme == PathLinks.scheme {
                openFile?(url)
                return true
            }
            return MarkdownText.launch(url)
        }
    }

    private var inputs: Inputs {
        let fs = FontSettings.shared
        return Inputs(text: text, size: size, weight: weight, lineSpacing: lineSpacing, highlight: highlight, maxLines: maxLines,
                      color: color, ui: fs.nsUI(size: size), mono: fs.nsMono(size: size - 0.5))
    }

    /// The built string, from the coordinator when the inputs haven't changed.
    private func cached(_ c: Coordinator) -> NSAttributedString {
        let now = inputs
        if c.inputs != now {
            c.inputs = now
            c.built = build()
            c.heights = [:]
            c.measured = false
        }
        return c.built
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSTextView {
        let tv = WrappingTextView(frame: .zero)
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
        tv.textContainer?.maximumNumberOfLines = maxLines
        tv.textContainer?.lineBreakMode = maxLines > 0 ? .byTruncatingTail : .byWordWrapping
        tv.isSelectable = !passive
        (tv as? WrappingTextView)?.passive = passive
        context.coordinator.openFile = openFile
        let built = cached(context.coordinator)
        if let storage = tv.textStorage, !storage.isEqual(to: built) { storage.setAttributedString(built) }
    }

    /// Measures on a scratch text stack. SwiftUI probes `sizeThatFits` with several widths, and measuring on the
    /// visible view left it wrapping at whichever width was asked last, not the one it was given. Heights are
    /// kept per width until the text changes.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView tv: NSTextView, context: Context) -> CGSize? {
        let width = max(20, proposal.width ?? 400)
        let c = context.coordinator
        let built = cached(c)
        if let h = c.heights[width] { return CGSize(width: width, height: h) }
        let sharedKey = c.inputs.map { SharedHeights.Key(inputs: $0, width: width) }
        if let k = sharedKey, let h = MainActor.assumeIsolated({ SharedHeights.get(k) }) {
            c.heights[width] = h
            return CGSize(width: width, height: h)
        }
        if !c.measured {
            c.storage.setAttributedString(built)
            c.measured = true
        }
        let lm = c.layoutManager
        guard let container = lm.textContainers.first else { return nil }
        container.size = NSSize(width: width, height: .greatestFiniteMagnitude)
        container.maximumNumberOfLines = maxLines
        container.lineBreakMode = maxLines > 0 ? .byTruncatingTail : .byWordWrapping
        lm.ensureLayout(for: container)
        let h = ceil(lm.usedRect(for: container).height)
        c.heights[width] = h
        if let k = sharedKey { MainActor.assumeIsolated { SharedHeights.set(k, h) } }
        return CGSize(width: width, height: h)
    }

    /// A wrapped bullet line starts under the bullet's text, not at the left edge, and a nested bullet starts
    /// under its parent's text. The level comes from how far the line is indented compared with the bullets
    /// above it (2 or 4 spaces both read as one level). Lines indented below a bullet are its continuation.
    private func hangBullets(in out: NSMutableAttributedString, para: NSParagraphStyle, font: NSFont) {
        let ns = out.string as NSString
        guard ns.range(of: Self.markerPattern, options: .regularExpression).location != NSNotFound else { return }
        let marker = Self.markerRegex
        let spaceWidth = (" " as NSString).size(withAttributes: [.font: font]).width
        // One entry per open nesting level: the source indent, where its marker starts and where its text starts.
        var levels: [(lead: Int, indent: CGFloat, text: CGFloat)] = []
        var textIndent: CGFloat?
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: .byLines) { line, _, enclosing, _ in
            guard let line else { return }
            let lead = line.prefix { $0 == " " }.count
            let style = para.mutableCopy() as! NSMutableParagraphStyle
            let rest = String(line.dropFirst(lead)) as NSString
            if let m = marker.firstMatch(in: rest as String, range: NSRange(location: 0, length: rest.length)) {
                let markerWidth = rest.substring(with: m.range).size(withAttributes: [.font: font]).width
                while let top = levels.last, top.lead > lead { levels.removeLast() }
                if levels.last?.lead != lead { levels.append((lead, levels.last?.text ?? 0, 0)) }
                levels[levels.count - 1].text = levels[levels.count - 1].indent + markerWidth
                let level = levels[levels.count - 1]
                textIndent = level.text
                style.firstLineHeadIndent = level.indent
                style.headIndent = level.text
            } else if lead > 0, let t = textIndent {
                style.firstLineHeadIndent = t
                style.headIndent = t
            } else {
                textIndent = nil
                levels = []
                return
            }
            out.addAttribute(.paragraphStyle, value: style, range: enclosing)
            // The source indent stays in the text (speech offsets count it) but takes no width: the level sets the indent.
            if lead > 0 { out.addAttribute(.kern, value: -spaceWidth, range: NSRange(location: enclosing.location, length: lead)) }
        }
    }

    /// A list marker at the start of a line: bullet, task box or "1." / "1)".
    private static let markerPattern = #" *(•|☐|☑|\d{1,9}[.)]) "#
    private static let markerRegex = try! NSRegularExpression(pattern: "^" + markerPattern)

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
            var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: para]
            if intent.contains(.code) { attrs[.backgroundColor] = NSColor.labelColor.withAlphaComponent(0.08) }
            if intent.contains(.strikethrough) { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link {
                attrs[.link] = link
                if let t = PathLinks.target(of: link) { attrs[.toolTip] = "Open \(t.path)\(t.line.map { ":\($0)" } ?? "") in Files" }
            }
            out.append(NSAttributedString(string: s, attributes: attrs))
        }
        hangBullets(in: out, para: para, font: fs.nsUI(size: size))
        if let h = highlight {
            // Offsets are characters; NSAttributedString counts UTF-16 units.
            let plain = out.string
            func ns(_ r: Range<Int>) -> NSRange? {
                let n = plain.count
                let lo = min(max(r.lowerBound, 0), n), hi = min(max(r.upperBound, 0), n)
                guard lo < hi else { return nil }
                let a = plain.index(plain.startIndex, offsetBy: lo), b = plain.index(plain.startIndex, offsetBy: hi)
                return NSRange(a..<b, in: plain)
            }
            if let r = ns(h.sentence) { out.addAttribute(.backgroundColor, value: NSColor(Palette.readingSentence), range: r) }
            if let w = h.word, let r = ns(w) {
                out.addAttribute(.backgroundColor, value: NSColor(Palette.readingWord), range: r)
                out.addAttribute(.foregroundColor, value: NSColor.white, range: r)
            }
        }
        return out
    }
}

/// Table layout: each column is as wide as its widest cell; when the table is given more width than that,
/// the spare width is shared out evenly between the columns. Subviews come in this order: the header band,
/// the header cells, then for every body row a divider followed by its cells.
private struct TableLayout: Layout {
    let cols: Int
    static let divider: CGFloat = 0.5

    struct Metrics { var widths: [CGFloat] = []; var heights: [CGFloat] = [] }

    private func cells(_ subviews: Subviews, row: Int) -> [LayoutSubview] {
        let start = row == 0 ? 1 : 1 + cols + (row - 1) * (cols + 1) + 1
        return Array(subviews[start..<start + cols])
    }

    private func rowCount(_ subviews: Subviews) -> Int { cols == 0 ? 0 : 1 + (subviews.count - 1 - cols) / (cols + 1) }

    /// Column widths don't depend on the proposal, and each width's metrics are asked for by both passes, so both
    /// are kept until the cells change (every cell was measured twice per pass before).
    struct Cache {
        var ideal: [CGFloat]?
        var metrics: [CGFloat: Metrics] = [:]
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func updateCache(_ cache: inout Cache, subviews: Subviews) { cache = Cache() }

    private func metrics(_ subviews: Subviews, width: CGFloat?, cache: inout Cache) -> Metrics {
        guard cols > 0 else { return Metrics() }
        let key = width ?? -1
        if let m = cache.metrics[key] { return m }
        var m = Metrics()
        let rows = rowCount(subviews)
        let ideal: [CGFloat]
        if let known = cache.ideal {
            ideal = known
        } else {
            var w = [CGFloat](repeating: 0, count: cols)
            for r in 0..<rows {
                for (c, v) in cells(subviews, row: r).enumerated() { w[c] = max(w[c], v.sizeThatFits(.unspecified).width) }
            }
            cache.ideal = w
            ideal = w
        }
        let extra = max(0, (width ?? 0) - ideal.reduce(0, +)) / CGFloat(cols)
        m.widths = ideal.map { $0 + extra }
        for r in 0..<rows {
            m.heights.append(cells(subviews, row: r).enumerated().map { c, v in v.sizeThatFits(ProposedViewSize(width: m.widths[c], height: nil)).height }.max() ?? 0)
        }
        cache.metrics[key] = m
        return m
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let m = metrics(subviews, width: proposal.width, cache: &cache)
        let natural = m.widths.reduce(0, +)
        return CGSize(width: natural, height: m.heights.reduce(0, +) + CGFloat(max(0, m.heights.count - 1)) * TableLayout.divider)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let m = metrics(subviews, width: bounds.width, cache: &cache)
        guard !m.heights.isEmpty else { return }
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: m.heights[0]))
        var y = bounds.minY
        for r in 0..<m.heights.count {
            if r > 0 {
                subviews[1 + cols + (r - 1) * (cols + 1)].place(at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(width: bounds.width, height: TableLayout.divider))
                y += TableLayout.divider
            }
            var x = bounds.minX
            for (c, v) in cells(subviews, row: r).enumerated() {
                v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: m.widths[c], height: m.heights[r]))
                x += m.widths[c]
            }
            y += m.heights[r]
        }
    }
}
