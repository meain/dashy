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
struct CodeBlockView: View {
    let code: String
    @ViewState private var hovering = false
    @ViewState private var copied = false

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Text(code)
                .font(Typo.ui(size: 12, design: .monospaced))
                .textSelection(.enabled)
                .padding(10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.subtle.opacity(0.55), in: RoundedRectangle(cornerRadius: 6))
        .overlay(alignment: .topTrailing) {
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(code, forType: .string)
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc").frame(width: 22, height: 22)
            }
            .buttonStyle(.dashyBorderless)
            .controlSize(.small)
            .foregroundStyle(.secondary)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 5))
            .padding(4)
            .help("Copy code")
            .opacity(hovering || copied ? 1 : 0)
            .allowsHitTesting(hovering || copied)
        }
        .onHover { hovering = $0 }
    }
}
