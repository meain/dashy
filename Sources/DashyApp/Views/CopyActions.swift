import AppKit
import DashyCore
import SwiftUI

extension NSPasteboard {
    /// Markdown as plain text, plus the same message as HTML and RTF for apps that paste rich text.
    /// The plain text and HTML are set now. The RTF is promised and only built when an app asks for it: turning
    /// HTML into rich text goes through a synchronous call to a system service that has taken seconds on a busy
    /// Mac, and doing it here froze the window on every Copy.
    func setMarkdown(_ markdown: String) {
        clearContents()
        let item = NSPasteboardItem()
        item.setString(markdown, forType: .string)
        if let data = MarkdownHTML.document(markdown).data(using: .utf8) {
            item.setData(data, forType: .html)
            let provider = LazyRTF(html: data)
            LazyRTF.current = provider
            item.setDataProvider(provider, forTypes: [.rtf])
        }
        writeObjects([item])
    }
}

/// Builds the RTF flavour of a copied message when something pastes it, then caches it.
final class LazyRTF: NSObject, NSPasteboardItemDataProvider {
    /// The pasteboard doesn't keep a provider alive.
    nonisolated(unsafe) static var current: LazyRTF?
    private let html: Data
    private var rtf: Data?

    init(html: Data) { self.html = html }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        guard type == .rtf else { return }
        if rtf == nil {
            // The HTML importer has to run on the main thread.
            let html = html
            rtf = Thread.isMainThread ? Self.rtf(fromHTML: html) : DispatchQueue.main.sync { Self.rtf(fromHTML: html) }
        }
        if let rtf { item.setData(rtf, forType: .rtf) }
    }

    func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) {
        if LazyRTF.current === self { LazyRTF.current = nil }
    }

    static func rtf(fromHTML data: Data) -> Data? {
        guard let parsed = NSAttributedString(html: data, documentAttributes: nil) else { return nil }
        // AppKit turns <br> into U+2028, which Teams and others show as a space. Use real paragraph breaks.
        let rich = NSMutableAttributedString(attributedString: parsed)
        // Some inputs ignore RTF paragraph spacing, so add a blank line (a non-breaking space, so it isn't dropped as empty) between blocks, not between list items.
        let ns = rich.string as NSString
        var gaps: [Int] = []
        var loc = 0
        while loc < ns.length {
            let pr = ns.paragraphRange(for: NSRange(location: loc, length: 0))
            let next = NSMaxRange(pr)
            if next < ns.length {
                func isList(_ at: Int) -> Bool {
                    ((rich.attribute(.paragraphStyle, at: at, effectiveRange: nil) as? NSParagraphStyle)?.textLists.isEmpty) == false
                }
                if !(isList(pr.location) && isList(next)) { gaps.append(next) }
            }
            loc = next
        }
        for g in gaps.reversed() { rich.insert(NSAttributedString(string: "\u{00A0}\n"), at: g) }
        let sep = "\u{2028}"
        var r = (rich.string as NSString).range(of: sep)
        while r.location != NSNotFound {
            rich.replaceCharacters(in: r, with: "\n")
            r = (rich.string as NSString).range(of: sep)
        }
        return try? rich.data(from: NSRange(location: 0, length: rich.length),
                              documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
    }
}

/// A "Copy" that turns into "Copied" for a moment.
struct CopyButton: View {
    var label = "Copy"
    var help: String
    let action: () -> Void
    @ViewState private var done = false

    var body: some View {
        Button {
            action()
            done = true
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                done = false
            }
        } label: {
            Label(done ? "Copied" : label, systemImage: done ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(.dashyBorderless)
        .controlSize(.small)
        .foregroundStyle(.secondary)
        .help(help)
    }
}

/// A code block with a copy icon in its corner on hover. Copies only the code, as plain text.
/// With a fence language the highlighter knows, the code is coloured off the main thread (plain until then; same
/// font, so nothing moves). While a block streams in, colouring waits until the code stops changing for a moment.
/// Horizontal scroll state of a code block: where it is and how much it overflows.
struct CodeScrollMetrics: Equatable {
    var offset: CGFloat = 0
    var content: CGFloat = 0
    var container: CGFloat = 0
    var overflows: Bool { content > container + 1 }
    var canScrollBack: Bool { offset > 1 }
    var canScrollForward: Bool { offset < content - container - 1 }
}

struct CodeBlockView: View {
    let code: String
    /// The fence's info string ("swift", "ts {1,3}"); empty for none.
    var language = ""
    @ViewState private var hovering = false
    @ViewState private var copied = false
    @ViewState private var colored: AttributedString?
    @ViewState private var coloredKey: ChatCodeColors.Key?
    /// The code this view last asked colours for, to tell a block that is streaming in from one drawn once.
    @ViewState private var askedCode: String?
    @ViewState private var scrollPos = ScrollPosition()
    @ViewState private var xMetrics = CodeScrollMetrics()
    @Environment(\.colorScheme) private var scheme

    private var key: ChatCodeColors.Key? {
        CodeFence.highlightPath(language).map { ChatCodeColors.Key(path: $0, dark: scheme == .dark, code: code) }
    }

    /// A thin bar along the bottom edge while the pointer is over a block that overflows; drag it to scroll.
    @ViewBuilder private var scrollBar: some View {
        if xMetrics.overflows {
            GeometryReader { geo in
                let track = max(1, geo.size.width - 20)
                let thumb = max(24, track * xMetrics.container / xMetrics.content)
                let maxOffset = max(1, xMetrics.content - xMetrics.container)
                let x = 10 + (track - thumb) * min(1, max(0, xMetrics.offset / maxOffset))
                Capsule()
                    .fill(Color.primary.opacity(0.35))
                    .frame(width: thumb, height: 4)
                    .offset(x: x, y: geo.size.height - 7)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("codebar"))
                        .onChanged { g in
                            let frac = (g.location.x - 10 - thumb / 2) / max(1, track - thumb)
                            scrollPos.scrollTo(x: min(1, max(0, frac)) * maxOffset)
                        })
            }
            .coordinateSpace(name: "codebar")
            .opacity(hovering ? 1 : 0)
            .allowsHitTesting(hovering)
            .animation(.easeOut(duration: 0.15), value: hovering)
        }
    }

    var body: some View {
        let label = CodeFence.label(language)
        let k = key
        // The colours for exactly this code, from this view or the shared cache (a block drawn again, scrolled back).
        let shown: AttributedString? = k.flatMap { k in coloredKey == k ? colored : ChatCodeColors.cached(k) ?? nil }
        VStack(alignment: .leading, spacing: 0) {
            if !label.isEmpty {
                Text(label)
                    .font(Typo.mono(size: 10))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 10)
                    .padding(.top, 6)
                    .padding(.bottom, -4)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                Group {
                    if let shown { Text(shown) } else { Text(code) }
                }
                .font(Typo.ui(size: 12, design: .monospaced))
                .textSelection(.enabled)
                .padding(10)
            }
            .scrollPosition($scrollPos)
            .onScrollGeometryChange(for: CodeScrollMetrics.self) {
                CodeScrollMetrics(offset: $0.contentOffset.x, content: $0.contentSize.width, container: $0.containerSize.width)
            } action: { _, m in xMetrics = m }
            // A fade on each clipped edge says there is more that way.
            .mask {
                HStack(spacing: 0) {
                    LinearGradient(colors: [.black.opacity(xMetrics.canScrollBack ? 0 : 1), .black], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 22)
                    Rectangle()
                    LinearGradient(colors: [.black, .black.opacity(xMetrics.canScrollForward ? 0 : 1)], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 22)
                }
            }
            .overlay(alignment: .bottom) { scrollBar }
        }
        .task(id: k) {
            guard let k, coloredKey != k else { return }
            if ChatCodeColors.cached(k) == nil, let asked = askedCode, asked != k.code {
                // Still streaming: colour once the code has been still for a moment, not on every chunk.
                askedCode = k.code
                try? await Task.sleep(for: .milliseconds(400))
                if Task.isCancelled { return }
            }
            askedCode = k.code
            let c = await ChatCodeColors.colored(k)
            if Task.isCancelled { return }
            colored = c
            coloredKey = k
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.subtle.opacity(0.55), in: RoundedRectangle(cornerRadius: 6))
        .overlay(alignment: .topTrailing) {
            IconButton(copied ? "checkmark" : "doc.on.doc", help: "Copy code") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(code, forType: .string)
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            }
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 5))
            .padding(4)
            .opacity(hovering || copied ? 1 : 0)
            .allowsHitTesting(hovering || copied)
        }
        .onHover { hovering = $0 }
    }
}
