import AppKit
import DashyCore
import SwiftUI

/// The popover behind the Session tab's "Export…" button: format, what to include, then save or copy.
struct ChatExportPopover: View {
    let agent: AgentSession
    @Binding var isPresented: Bool
    @ViewState private var options = Self.load()
    @ViewState private var note: String?

    private static let key = "chatExportOptions"

    private static func load() -> ChatExport.Options {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(ChatExport.Options.self, from: $0) } ?? ChatExport.Options()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                ChoiceChip(text: "HTML", on: options.format == .html) { options.format = .html }
                ChoiceChip(text: "Markdown", on: options.format == .markdown) { options.format = .markdown }
            }
            VStack(alignment: .leading, spacing: 2) {
                toggle("Tool calls (input and output)", \.tools)
                toggle("Truncate outputs over \(ChatExport.Options.truncateLines) lines", \.truncateOutput, indented: true, disabled: !options.tools)
                toggle("Subagent transcripts", \.subagents)
                toggle("Thinking", \.thinking)
                toggle("Edits as diffs", \.diffs)
                toggle("Redact home directory and secret-looking values", \.redact)
            }
            if options.format == .html {
                Text("The HTML has its own filters for tools, subagents and thinking, so you can hide them again when reading.")
                    .font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
            }
            HStack(spacing: 6) {
                if let note { Text(note).font(Typo.ui(size: 11)).foregroundStyle(.secondary) }
                Spacer(minLength: 0)
                Button("Copy") { copy() }
                Button("Save…") { save() }
            }
            .buttonStyle(.dashy).controlSize(.small)
        }
        .padding(14).frame(width: 340)
        .onChange(of: options) { _, new in
            if let d = try? JSONEncoder().encode(new) { UserDefaults.standard.set(d, forKey: Self.key) }
        }
    }

    private func toggle(_ text: String, _ path: WritableKeyPath<ChatExport.Options, Bool>, indented: Bool = false, disabled: Bool = false) -> some View {
        Button { options[keyPath: path].toggle() } label: {
            HStack(spacing: 7) {
                Image(systemName: options[keyPath: path] ? "checkmark.square.fill" : "square")
                    .foregroundStyle(options[keyPath: path] ? Color.accentColor : .secondary)
                Text(text).font(Typo.ui(size: 12))
                Spacer(minLength: 0)
            }
            .padding(.leading, indented ? 20 : 0).padding(.vertical, 2).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(disabled).opacity(disabled ? 0.4 : 1)
    }

    private var ext: String { options.format == .html ? "html" : "md" }

    private func save() {
        let text = ChatExport.render(agent, options: options)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = Self.fileName(agent.title) + "." + ext
        panel.canCreateDirectories = true
        // Not runModal: this runs inside a SwiftUI update, and a modal loop there leaves the panel behind.
        isPresented = false
        panel.begin { r in
            guard r == .OK, let url = panel.url else { return }
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch { NSSound.beep() }
        }
    }

    private func copy() {
        let text = ChatExport.render(agent, options: options)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        note = options.format == .html ? "Copied HTML source" : "Copied markdown"
    }

    static func fileName(_ title: String) -> String {
        let bad = CharacterSet(charactersIn: "/:\\?%*|\"<>").union(.controlCharacters)
        let clean = title.components(separatedBy: bad).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? "chat" : String(clean.prefix(80))
    }
}
