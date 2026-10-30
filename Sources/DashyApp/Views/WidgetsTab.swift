import AppKit
import DashyCore
import SwiftUI

/// The widgets an agent put up through the `dashy` MCP tools, newest change first. Native blocks only:
/// nothing here runs script, and a button just sends its text to the agent as a message.
struct WidgetsTab: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model

    var body: some View {
        let widgets = (agent.record.widgets ?? []).sorted { $0.updatedAt > $1.updatedAt }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(widgets) { w in
                    WidgetCard(agent: agent, widget: w)
                }
            }
            .padding(14)
        }
    }
}

struct WidgetCard: View {
    let agent: AgentSession
    let widget: AgentWidget
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(widget.title ?? widget.id).font(Typo.ui(size: 13, weight: .semibold)).lineLimit(1)
                Spacer()
                Button { model.store.removeWidget(agent, id: widget.id) } label: {
                    Image(systemName: "xmark").font(Typo.ui(size: 10)).foregroundStyle(.secondary)
                }
                .buttonStyle(.dashyBorderless)
                .help("Remove this widget")
            }
            ForEach(Array(widget.blocks.enumerated()), id: \.offset) { _, b in
                WidgetBlockView(agent: agent, block: b)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line))
    }
}

struct WidgetBlockView: View {
    let agent: AgentSession
    let block: WidgetBlock
    @Environment(AppModel.self) private var model

    private func tone(_ t: String?) -> Color {
        switch t {
        case "ok": Palette.work
        case "warn": Palette.need
        case "error": Palette.error
        default: .primary
        }
    }

    var body: some View {
        switch block.type {
        case "markdown": MarkdownText(text: block.text ?? "")
        case "progress": progress
        case "metric": metric
        case "checklist": checklist
        case "table": table
        case "links": links
        case "code": code(block.text ?? "")
        case "file": FileBlockView(agent: agent, block: block)
        case "buttons": buttons
        default: EmptyView()
        }
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                if let l = block.label { Text(l).font(Typo.ui(size: 12)) }
                Spacer()
                Text("\(Int(((block.fraction ?? 0) * 100).rounded()))%").font(Typo.ui(size: 11)).foregroundStyle(.secondary)
            }
            Meter(fraction: block.fraction ?? 0, height: 5)
            if let d = block.detail { Text(d).font(Typo.ui(size: 11)).foregroundStyle(.secondary) }
        }
    }

    private var metric: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let l = block.label { Text(l).font(Typo.ui(size: 11)).foregroundStyle(.secondary) }
            Text(block.value ?? "").font(Typo.ui(size: 22, weight: .semibold)).foregroundStyle(tone(block.tone))
            if let d = block.detail { Text(d).font(Typo.ui(size: 11)).foregroundStyle(.secondary) }
        }
    }

    private var checklist: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array((block.items ?? []).enumerated()), id: \.offset) { _, i in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: i.done == true ? "checkmark.square.fill" : "square")
                        .font(Typo.ui(size: 12)).foregroundStyle(i.done == true ? Palette.work : .secondary)
                    Text(i.text).font(Typo.ui(size: 12.5)).strikethrough(i.done == true).foregroundStyle(i.done == true ? .secondary : .primary)
                }
            }
        }
    }

    private var table: some View {
        let cols = block.columns ?? []
        return ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
                GridRow {
                    ForEach(Array(cols.enumerated()), id: \.offset) { _, c in
                        Text(c).font(Typo.ui(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    }
                }
                Divider().gridCellUnsizedAxes(.horizontal)
                ForEach(Array((block.rows ?? []).enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(0..<cols.count, id: \.self) { i in
                            Text(i < row.count ? row[i] : "").font(Typo.ui(size: 12)).textSelection(.enabled)
                        }
                    }
                }
            }
        }
    }

    private var links: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array((block.items ?? []).enumerated()), id: \.offset) { _, i in
                VStack(alignment: .leading, spacing: 0) {
                    if let u = i.url, let url = URL(string: u), ["http", "https"].contains(url.scheme) {
                        Button { NSWorkspace.shared.open(url) } label: {
                            Text(i.text).font(Typo.ui(size: 12.5)).foregroundStyle(Color.accentColor).lineLimit(1)
                        }
                        .buttonStyle(.dashyBorderless)
                    } else {
                        Text(i.text).font(Typo.ui(size: 12.5)).lineLimit(1)
                    }
                    if let n = i.note { Text(n).font(Typo.ui(size: 11)).foregroundStyle(.secondary) }
                }
            }
        }
    }

    private func code(_ text: String) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Text(text).font(Typo.mono(size: 11.5)).textSelection(.enabled).padding(8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.subtle.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
    }

    private var buttons: some View {
        FlowRow(spacing: 6) {
            ForEach(Array((block.buttons ?? []).enumerated()), id: \.offset) { _, b in
                Button(b.label) { model.store.send(b.action, to: agent) }
                    .buttonStyle(.dashy).controlSize(.small)
                    .help("Sends “\(b.action)” to the agent")
            }
        }
    }
}

/// A local file shown inline: markdown and text rendered, images drawn, anything else as a button.
struct FileBlockView: View {
    let agent: AgentSession
    let block: WidgetBlock
    @Environment(AppModel.self) private var model
    @ViewState private var text: String?
    @ViewState private var image: NSImage?

    private var path: String { block.path ?? "" }
    private var ext: String { URL(fileURLWithPath: path).pathExtension.lowercased() }
    private static let textTypes: Set<String> = ["md", "markdown", "txt", "log", "json", "yml", "yaml", "toml", "csv", "swift", "go", "py", "js", "ts", "sh"]
    private static let imageTypes: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic"]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(Format.relative(path, to: agent.record.cwd)).font(Typo.mono(size: 11)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.head)
                Spacer()
                Button("Open") { model.openInEditor(path) }.buttonStyle(.dashy).controlSize(.small)
                Button("Reveal") { model.revealInFinder(path) }.buttonStyle(.dashy).controlSize(.small)
            }
            if let image {
                Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, alignment: .leading)
            } else if let text {
                if ["md", "markdown"].contains(ext) {
                    MarkdownText(text: text)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(text).font(Typo.mono(size: 11.5)).textSelection(.enabled).padding(8)
                    }
                    .background(Palette.subtle.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                }
            } else if ["html", "htm"].contains(ext) {
                Text("HTML report. Open it in the browser to read it.").font(Typo.ui(size: 12)).foregroundStyle(.secondary)
                Button("Open in browser") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }.buttonStyle(.dashy).controlSize(.small)
            }
        }
        .task(id: path) {
            let p = path, e = ext
            if Self.imageTypes.contains(e) {
                image = await Task.detached { NSImage(contentsOfFile: p) }.value
            } else if Self.textTypes.contains(e) {
                // A report can be big; show the start.
                text = await Task.detached { () -> String? in
                    guard let h = FileHandle(forReadingAtPath: p) else { return nil }
                    defer { try? h.close() }
                    return (try? h.read(upToCount: 200_000)).map { String(decoding: $0, as: UTF8.self) }
                }.value
            }
        }
    }
}

/// The agent's live status line: a short text and an optional progress bar.
struct AgentStatusView: View {
    let status: AgentStatusLine

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Image(systemName: "waveform").font(Typo.ui(size: 9, weight: .semibold))
                Text(status.text).lineLimit(1)
                if let p = status.progress { Text("\(Int((p * 100).rounded()))%").foregroundStyle(.secondary) }
            }
            .font(Typo.ui(size: 11.5, weight: .medium))
            if let p = status.progress { Meter(fraction: p, height: 3) }
        }
    }
}
