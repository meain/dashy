import AppKit
import DashyCore
import SwiftUI

extension NSPasteboard {
    /// Markdown as plain text, plus the same message as HTML and RTF for apps that paste rich text.
    func setMarkdown(_ markdown: String) {
        clearContents()
        setString(markdown, forType: .string)
        let html = MarkdownHTML.document(markdown)
        guard let data = html.data(using: .utf8) else { return }
        setData(data, forType: .html)
        if let rich = NSAttributedString(html: data, documentAttributes: nil),
           let rtf = try? rich.data(from: NSRange(location: 0, length: rich.length),
                                    documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]) {
            setData(rtf, forType: .rtf)
        }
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
    @Environment(\.colorScheme) private var scheme

    private var key: ChatCodeColors.Key? {
        CodeFence.highlightPath(language).map { ChatCodeColors.Key(path: $0, dark: scheme == .dark, code: code) }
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
            .wheelScrollsHorizontally()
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
