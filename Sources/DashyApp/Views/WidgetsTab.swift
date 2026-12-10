import AppKit
import DashyCore
import SwiftUI

/// The widgets an agent put up through the `dashy` MCP tools: pinned first, then in the order they were put up.
/// Each card folds to one line (title and summary); the newest and pinned ones start open. Native blocks only:
/// nothing here runs script, and a button sends its text to the agent, opens a link or copies text.
struct WidgetsTab: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(agent.record.orderedWidgets) { w in
                    WidgetCard(agent: agent, widget: w)
                }
            }
            .padding(12)
        }
    }
}

enum WidgetStyle {
    static func color(_ tone: String?) -> Color {
        switch tone {
        case "ok": Palette.work
        case "warn": Palette.need
        case "error": Palette.error
        default: .primary
        }
    }

    static func dotColor(_ tone: String?) -> Color { tone == nil ? Color.secondary.opacity(0.6) : color(tone) }
}

/// Which widget a pop-out window shows.
struct WidgetRef: Codable, Hashable {
    let agentId: UUID
    let widgetId: String
}

/// One widget in a window of its own. The Widgets tab keeps its card and both read the same record, so they stay in step.
struct WidgetWindow: View {
    let ref: WidgetRef?
    @Environment(AppModel.self) private var model
    @ViewState private var onTop = false

    var body: some View {
        Group {
            if let ref, let agent = model.store.agent(ref.agentId), let w = agent.record.orderedWidgets.first(where: { $0.id == ref.widgetId }) {
                VStack(spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            if let s = w.effectiveSummary, !s.text.isEmpty {
                                HStack(spacing: 5) {
                                    if s.tone != nil { Circle().fill(WidgetStyle.color(s.tone)).frame(width: 7, height: 7) }
                                    Text(s.text).font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
                                }
                            }
                            ForEach(Array(w.blocks.enumerated()), id: \.offset) { i, b in
                                WidgetBlockView(agent: agent, widgetId: w.id, index: i, block: b)
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    HStack(spacing: 8) {
                        Text(agent.title).font(Typo.ui(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
                        Spacer(minLength: 0)
                        IconButton(keepOnTopSymbol(onTop), help: onTop ? "Stop keeping on top" : "Keep on top", role: onTop ? .active : .muted) { onTop.toggle() }
                    }
                    .padding(.horizontal, 10).frame(height: 26)
                    .background(Palette.subtle.opacity(0.35))
                    .overlay(alignment: .top) { Rectangle().fill(Palette.line).frame(height: 1) }
                }
                .background(Palette.card)
                .navigationTitle(w.title ?? w.id)
                .background(WindowLevelSetter(onTop: onTop))
            } else {
                Text("This widget is gone").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 320, minHeight: 160)
    }
}

/// A widget shown in the chat (`widget_show`): the same blocks as the Widgets tab, always open, never stored or updated.
struct InlineWidgetView: View {
    let agent: AgentSession
    let widget: AgentWidget

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let t = widget.title, !t.isEmpty { Text(t).font(Typo.ui(size: 13, weight: .semibold)).lineLimit(2) }
            ForEach(Array(widget.blocks.enumerated()), id: \.offset) { i, b in
                WidgetBlockView(agent: agent, widgetId: widget.id, index: i, block: b, readOnly: true)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line))
    }
}

struct WidgetCard: View {
    let agent: AgentSession
    let widget: AgentWidget
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @ViewState private var armRemove = false

    private var isOpen: Bool { agent.record.isWidgetOpen(widget) }

    var body: some View {
        let open = isOpen
        VStack(alignment: .leading, spacing: 8) {
            header(open: open)
            if open {
                ForEach(Array(widget.blocks.enumerated()), id: \.offset) { i, b in
                    WidgetBlockView(agent: agent, widgetId: widget.id, index: i, block: b)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, open ? 10 : 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line))
        .contextMenu {
            Button(widget.isPinned ? "Unpin" : "Pin to the top") { model.store.setWidgetView(agent, id: widget.id, pin: !widget.isPinned) }
            Button("Open in Window") { popOut() }
            Button("Remove") { armRemoveNow() }
        }
    }

    private func armRemoveNow() {
        armRemove = true
        Task { try? await Task.sleep(for: .seconds(3)); armRemove = false }
    }

    private func popOut() { openWindow(id: "widget", value: WidgetRef(agentId: agent.id, widgetId: widget.id)) }

    private func header(open: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "chevron.right").font(Typo.ui(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 10)
            Text(widget.title ?? widget.id).font(Typo.ui(size: 13, weight: .semibold)).lineLimit(1).layoutPriority(1)
            if widget.isPinned { Image(systemName: "pin.fill").font(Typo.ui(size: 9)).foregroundStyle(.tertiary) }
            Spacer(minLength: 4)
            if let s = widget.effectiveSummary, !s.text.isEmpty {
                HStack(spacing: 5) {
                    if s.tone != nil { Circle().fill(WidgetStyle.color(s.tone)).frame(width: 7, height: 7) }
                    Text(s.text).font(Typo.ui(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            IconButton("arrow.up.forward.app", help: "Open in a window", size: .small) { popOut() }
            // Press twice, like a widget button with `confirm`: the first press arms it for 3 seconds.
            if armRemove {
                Button("Remove?") { armRemove = false; model.store.removeWidget(agent, id: widget.id) }
                    .buttonStyle(.dashyBorderless).controlSize(.small).foregroundStyle(Palette.error)
                    .help("Click again to remove this widget")
            } else {
                IconButton("xmark", help: "Remove this widget", size: .small) { armRemoveNow() }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { model.store.setWidgetView(agent, id: widget.id, open: !open) }
    }
}

struct WidgetBlockView: View {
    let agent: AgentSession
    let widgetId: String
    let index: Int
    let block: WidgetBlock
    /// Inline widgets in the chat are not stored, so their ticks do nothing.
    var readOnly = false

    var body: some View {
        switch block.type {
        case "markdown": WidgetMarkdownView(agent: agent, widgetId: widgetId, index: index, text: block.text ?? "", readOnly: readOnly)
        case "progress": progress
        case "metric": WidgetMetric(block: block)
        case "stats": stats
        case "steps": steps
        case "checklist": WidgetChecklist(agent: agent, widgetId: widgetId, index: index, block: block, readOnly: readOnly)
        case "table", "compare": WidgetTable(block: block, compare: block.type == "compare")
        case "kv": kv
        case "chips": chips
        case "callout": callout
        case "links": links
        case "code": WidgetCode(text: block.text ?? "")
        case "log": log
        case "file": FileBlockView(agent: agent, block: block)
        case "buttons": WidgetButtons(agent: agent, buttons: block.buttons ?? [])
        default: EmptyView()
        }
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                if let l = block.label { Text(l).font(Typo.ui(size: 12)).lineLimit(1) }
                Meter(fraction: block.fraction ?? 0, height: 4)
                Text("\(Int(((block.fraction ?? 0) * 100).rounded()))%").font(Typo.ui(size: 11)).foregroundStyle(.secondary)
            }
            if let d = block.detail { Text(d).font(Typo.ui(size: 11)).foregroundStyle(.secondary).lineLimit(2) }
        }
    }

    private var stats: some View {
        HStack(spacing: 6) {
            ForEach(Array((block.items ?? []).enumerated()), id: \.offset) { _, i in
                VStack(alignment: .leading, spacing: 0) {
                    Text(i.text).font(Typo.ui(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                    Text(i.value ?? "").font(Typo.mono(size: 14, weight: .semibold)).foregroundStyle(WidgetStyle.color(i.tone)).lineLimit(1)
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.subtle.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
            }
        }
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array((block.items ?? []).enumerated()), id: \.offset) { _, i in
                let known = WidgetState.classify(i.state)
                let state = known ?? (i.state?.isEmpty == false ? .running : (i.done == true ? .done : .todo))
                let note = i.note ?? (known == nil ? i.state : nil)
                HStack(spacing: 7) {
                    WidgetStateIcon(state: state).frame(width: 14)
                    Text(i.text).font(Typo.ui(size: 12.5)).lineLimit(1)
                        .foregroundStyle(state == .todo || state == .held ? Color.secondary : Color.primary)
                    Spacer(minLength: 4)
                    if let note, !note.isEmpty { Text(note).font(Typo.ui(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
                }
            }
        }
    }

    private var kv: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 2) {
            ForEach(Array((block.items ?? []).enumerated()), id: \.offset) { _, i in
                GridRow {
                    Text(i.text).font(Typo.ui(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    Text(i.value ?? "").font(Typo.mono(size: 11.5)).textSelection(.enabled).multilineTextAlignment(.trailing)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
    }

    private var chips: some View {
        FlowRow(spacing: 5) {
            ForEach(Array((block.items ?? []).enumerated()), id: \.offset) { _, i in
                Text(i.text).font(Typo.ui(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                    .padding(.horizontal, 8).padding(.vertical, 1)
                    .overlay(Capsule().strokeBorder(Palette.line))
            }
        }
    }

    private var callout: some View {
        let c = WidgetStyle.color(block.tone ?? "warn")
        return VStack(alignment: .leading, spacing: 6) {
            Text(.init(block.text ?? "")).font(Typo.ui(size: 12.5, weight: .semibold))
            if let b = block.buttons, !b.isEmpty { WidgetButtons(agent: agent, buttons: b) }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(c.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(c.opacity(0.35)))
    }

    private var links: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array((block.items ?? []).enumerated()), id: \.offset) { _, i in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let u = i.url, let url = URL(string: u), ["http", "https"].contains(url.scheme) {
                        Button { NSWorkspace.shared.open(url) } label: {
                            Text(i.text).font(Typo.ui(size: 12.5)).foregroundStyle(Color.accentColor).lineLimit(1)
                        }
                        .buttonStyle(.dashyBorderless)
                    } else {
                        Text(i.text).font(Typo.ui(size: 12.5)).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if let n = i.note { Text(n).font(Typo.ui(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
                }
            }
        }
    }

    private var log: some View {
        let all = block.lines ?? []
        let shown = Array(all.suffix(block.max ?? 8))
        return VStack(alignment: .leading, spacing: 2) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(shown.enumerated()), id: \.offset) { n, l in
                    Text(l).font(Typo.mono(size: 10.5)).lineLimit(1).truncationMode(.tail)
                        .foregroundStyle(n == shown.count - 1 ? Color.primary : Color.secondary)
                }
            }
            .textSelection(.enabled)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.subtle.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
            if all.count > shown.count {
                Text("last \(shown.count) of \(all.count)").font(Typo.ui(size: 10.5)).foregroundStyle(.secondary)
            }
        }
    }
}

/// A state as a small icon: done, running, todo, failed or held.
struct WidgetStateIcon: View {
    let state: WidgetState

    var body: some View {
        switch state {
        case .done: Image(systemName: "checkmark").font(Typo.ui(size: 10, weight: .bold)).foregroundStyle(Palette.work)
        case .running: Image(systemName: "circle.fill").font(Typo.ui(size: 8)).foregroundStyle(Palette.need)
        case .failed: Image(systemName: "xmark").font(Typo.ui(size: 10, weight: .bold)).foregroundStyle(Palette.error)
        case .held: Image(systemName: "pause.circle").font(Typo.ui(size: 11)).foregroundStyle(.secondary)
        case .todo: Image(systemName: "circle").font(Typo.ui(size: 9)).foregroundStyle(.secondary)
        }
    }
}

/// One line: tone dot, label (with detail and age), a sparkline if there is a trend, the value on the right.
struct WidgetMetric: View {
    let block: WidgetBlock

    var body: some View {
        if let since = block.since.flatMap(WidgetTime.parse) {
            TimelineView(.periodic(from: .now, by: 30)) { ctx in line(age: WidgetTime.age(from: since, now: ctx.date)) }
        } else {
            line(age: nil)
        }
    }

    private func line(age: String?) -> some View {
        let label = [block.label, block.detail, age.map { "since \($0)" }].compactMap { $0 }.joined(separator: " · ")
        return HStack(spacing: 6) {
            if block.tone != nil { Circle().fill(WidgetStyle.color(block.tone)).frame(width: 7, height: 7) }
            Text(label).font(Typo.ui(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 4)
            if let t = block.trend, t.count > 1 { WidgetSparkline(values: t, color: WidgetStyle.dotColor(block.tone)) }
            Text(block.value ?? "").font(Typo.mono(size: 12.5, weight: .semibold)).foregroundStyle(WidgetStyle.color(block.tone)).lineLimit(1)
        }
    }
}

struct WidgetSparkline: View {
    let values: [Double]
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            guard let lo = values.min(), let hi = values.max() else { return }
            let span = hi - lo
            var path = Path()
            for (i, v) in values.enumerated() {
                let x = size.width * CGFloat(i) / CGFloat(values.count - 1)
                let y = span == 0 ? size.height / 2 : size.height - size.height * CGFloat((v - lo) / span)
                if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
            ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 44, height: 14)
    }
}

/// A table whose cells wrap (no cut-off text). The first column is the row's label, the last is the "so what" in a softer
/// colour, rows are separated by hairlines, and a cell that is just a state word ("done", "failed", "held") gets its dot.
/// When the block is too narrow for long cells to share a row (the compact pane), each row is stacked as a small record:
/// the first cell as a title and the other cells as header/value lines.
struct WidgetTable: View {
    let block: WidgetBlock
    let compare: Bool
    @ViewState private var width: CGFloat = 0

    private var cols: [String] { block.columns ?? [] }
    private var rows: [[String]] { block.rows ?? [] }

    /// Stack when long cells would get too little width each; short state/number tables always stay a grid.
    private var stacked: Bool {
        guard width > 0, cols.count > 1 else { return false }
        let longest = rows.flatMap { $0 }.map(\.count).max() ?? 0
        return longest > 24 && width / CGFloat(cols.count) < 150
    }

    var body: some View {
        Group {
            if stacked { stackedRows } else { grid }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    /// Column widths: shared out by how much text each column holds (clamped), so a short label column stays narrow.
    /// Explicit widths instead of a Grid, which sizes a row from one line of text and then cuts the wrapped cell off.
    private func columnWidths() -> [CGFloat] {
        let spacing: CGFloat = 12
        let avail = max(width - spacing * CGFloat(max(cols.count - 1, 0)), 0)
        let weights = cols.indices.map { i -> CGFloat in
            let longest = rows.map { i < $0.count ? $0[i].count : 0 }.max() ?? 0
            return CGFloat(min(max(longest, cols[i].count, 8), 40))
        }
        let total = weights.reduce(0, +)
        return weights.map { floor(avail * $0 / max(total, 1)) }
    }

    private var grid: some View {
        let w = columnWidths()
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(Array(cols.enumerated()), id: \.offset) { i, c in
                    Text(c).font(Typo.ui(size: 10.5, weight: .medium)).foregroundStyle(.tertiary).lineLimit(1)
                        .frame(width: w[i], alignment: .leading)
                }
            }
            .padding(.bottom, 3)
            Divider()
            ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
                HStack(alignment: .top, spacing: 12) {
                    ForEach(0..<cols.count, id: \.self) { i in
                        cell(i < row.count ? row[i] : "", column: i)
                            .frame(width: w[i], alignment: .leading)
                    }
                }
                .padding(.vertical, 4)
                if r < rows.count - 1 { Divider().opacity(0.5) }
            }
        }
    }

    private var stackedRows: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
                VStack(alignment: .leading, spacing: 2) {
                    cell(row.first ?? "", column: 0)
                    ForEach(1..<max(cols.count, 1), id: \.self) { i in
                        let text = i < row.count ? row[i] : ""
                        if !text.isEmpty {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(cols[i]).font(Typo.ui(size: 10.5, weight: .medium)).foregroundStyle(.tertiary)
                                    .frame(width: 64, alignment: .leading)
                                cell(text, column: i)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6)
                if r < rows.count - 1 { Divider().opacity(0.5) }
            }
        }
    }

    @ViewBuilder private func cell(_ text: String, column i: Int) -> some View {
        let state = WidgetState.classify(text)
        let last = i == cols.count - 1 && cols.count > 1
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if let state {
                Circle().fill(WidgetStyle.dotColor(state.tone)).frame(width: 6, height: 6)
            }
            Text(text).font(Typo.ui(size: 12, weight: i == 0 && cols.count > 1 ? .semibold : .regular))
                .lineLimit(6)
                .foregroundStyle(state?.tone != nil ? WidgetStyle.color(state?.tone)
                                 : (last ? Color.secondary : Color.primary))
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(text)
            if compare && i == 1 { Text("→").font(Typo.ui(size: 11)).foregroundStyle(.tertiary) }
        }
    }
}

/// Rows you can tick. Done rows are dimmed (not struck through); with many done rows they fold into one line.
struct WidgetChecklist: View {
    let agent: AgentSession
    let widgetId: String
    let index: Int
    let block: WidgetBlock
    var readOnly = false
    @Environment(AppModel.self) private var model
    @ViewState private var showDone = false

    var body: some View {
        let items = Array((block.items ?? []).enumerated())
        let done = items.filter { $0.element.done == true }
        let fold = done.count > 3 && done.count < items.count && !showDone
        VStack(alignment: .leading, spacing: 3) {
            ForEach(items, id: \.offset) { n, i in
                if !(fold && i.done == true) { row(n, i) }
            }
            if fold {
                Button { showDone = true } label: {
                    Text("\(done.count) done").font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
                }
                .buttonStyle(.dashyBorderless)
            }
        }
    }

    /// Only the box ticks, so a click on a link in the row is not swallowed.
    private func row(_ n: Int, _ i: WidgetItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: i.done == true ? "checkmark.square.fill" : "square")
                .font(Typo.ui(size: 12)).foregroundStyle(i.done == true ? Palette.work.opacity(0.7) : .secondary)
                .contentShape(Rectangle())
                .onTapGesture {
                    guard !readOnly, let r = model.store.toggleWidgetItem(agent, widget: widgetId, block: index, item: n), r.notify else { return }
                    let title = agent.record.widgets?.first { $0.id == widgetId }?.title ?? widgetId
                    model.store.send("\(r.done ? "Ticked" : "Unticked") “\(r.text)” in widget “\(title)”", to: agent)
                }
            if let u = i.url, let url = URL(string: u), ["http", "https"].contains(url.scheme?.lowercased()) {
                Button { NSWorkspace.shared.open(url) } label: {
                    Text(i.text).font(Typo.ui(size: 12.5)).foregroundStyle(i.done == true ? Color.secondary : Color.accentColor).multilineTextAlignment(.leading)
                }
                .buttonStyle(.dashyBorderless)
            } else {
                Text(i.text).font(Typo.ui(size: 12.5)).foregroundStyle(i.done == true ? Color.secondary : Color.primary)
            }
            if let note = i.note, !note.isEmpty { Text(note).font(Typo.ui(size: 11)).foregroundStyle(.secondary) }
        }
    }
}

/// A markdown block. "- [ ]" lines become boxes the user can tick; everything else stays markdown.
struct WidgetMarkdownView: View {
    let agent: AgentSession
    let widgetId: String
    let index: Int
    let text: String
    var readOnly = false
    @Environment(AppModel.self) private var model

    var body: some View {
        CheckableMarkdown(text: text) { line in
            guard !readOnly else { return }
            model.store.toggleWidgetLine(agent, widget: widgetId, block: index, line: line)
        }
    }
}

/// Markdown where "- [ ]" lines are boxes that can be clicked; `onToggle` gets the line's index in the text.
struct CheckableMarkdown: View {
    let text: String
    let onToggle: (Int) -> Void

    var body: some View {
        let segments = WidgetMarkdown.segments(text)
        if segments.contains(where: { if case .check = $0 { true } else { false } }) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
                    switch seg {
                    case .text(let t): MarkdownText(text: t)
                    case .check(let line, let done, let t):
                        // Top-aligned: link text is an AppKit view with no first baseline to align the box to.
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: done ? "checkmark.square.fill" : "square")
                                .font(Typo.ui(size: 12)).foregroundStyle(done ? Palette.work.opacity(0.7) : .secondary)
                                .padding(.top, 2)
                                .contentShape(Rectangle())
                                .onTapGesture { onToggle(line) }
                            MarkdownText(text: t).opacity(done ? 0.6 : 1)
                        }
                    }
                }
            }
        } else {
            MarkdownText(text: text)
        }
    }
}

struct WidgetCode: View {
    let text: String
    @ViewState private var hover = false
    @ViewState private var copied = false

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Text(text).font(Typo.mono(size: 11.5)).textSelection(.enabled).padding(8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.subtle.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        .overlay(alignment: .topTrailing) {
            if hover {
                IconButton(copied ? "checkmark" : "doc.on.doc", help: "Copy", size: .small) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    copied = true
                    Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                }
            }
        }
        .onHover { hover = $0 }
    }
}

/// Buttons in a block or a callout. Each does one thing: send its text to the agent, open a link or copy text.
struct WidgetButtons: View {
    let agent: AgentSession
    let buttons: [WidgetButton]

    var body: some View {
        FlowRow(spacing: 6) {
            ForEach(Array(buttons.enumerated()), id: \.offset) { _, b in
                WidgetButtonView(agent: agent, button: b)
            }
        }
    }
}

struct WidgetButtonView: View {
    let agent: AgentSession
    let button: WidgetButton
    @Environment(AppModel.self) private var model
    @ViewState private var armed = false
    @ViewState private var copied = false

    private var title: String {
        if armed { return "Sure?" }
        if copied { return "Copied" }
        return button.open != nil ? "\(button.label) ↗" : button.label
    }

    private var tip: String {
        if let a = button.action { return "Sends “\(a)” to the agent" }
        if let o = button.open { return o }
        return button.markdown == true ? "Copies the markdown, and rendered HTML for rich-text fields" : "Copies “\(button.copy ?? "")”"
    }

    var body: some View {
        if button.primary == true {
            Button(title, action: tap).buttonStyle(.dashyProminent).controlSize(.small).help(tip)
        } else {
            Button(title, action: tap).buttonStyle(.dashy).controlSize(.small).help(tip)
        }
    }

    private func tap() {
        if button.confirm == true && !armed {
            armed = true
            Task { try? await Task.sleep(for: .seconds(3)); armed = false }
            return
        }
        armed = false
        if let a = button.action {
            model.store.send(a, to: agent)
        } else if let o = button.open, let url = URL(string: o), url.scheme != nil {
            NSWorkspace.shared.open(url)
        } else if let c = button.copy {
            if button.markdown == true {
                NSPasteboard.general.setMarkdown(c)
            } else {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(c, forType: .string)
            }
            copied = true
            Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
        }
    }
}

/// A local file shown inline: markdown and text rendered, images drawn, anything else as a button.
struct FileBlockView: View {
    let agent: AgentSession
    let block: WidgetBlock
    @Environment(AppModel.self) private var model
    @ViewState private var text: String?
    @ViewState private var truncated = false
    @ViewState private var image: NSImage?

    private var path: String { block.path ?? "" }
    private var ext: String { URL(fileURLWithPath: path).pathExtension.lowercased() }
    private static let textTypes: Set<String> = ["md", "markdown", "txt", "log", "json", "yml", "yaml", "toml", "csv", "swift", "go", "py", "js", "ts", "sh"]
    private static let imageTypes: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic"]
    private static let readLimit = 200_000

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(Format.relative(path, to: agent.record.cwd)).font(Typo.mono(size: 11)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.head)
                Spacer(minLength: 4)
                iconButton("arrow.up.right.square", help: "Open in your editor") { model.openInEditor(path) }
                iconButton("folder", help: "Reveal in Finder") { model.revealInFinder(path) }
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
                if truncated {
                    Text("Showing the first \(Self.readLimit / 1000) KB. Open the file for the rest.").font(Typo.ui(size: 10.5)).foregroundStyle(.secondary)
                }
            } else if ["html", "htm"].contains(ext) {
                Button("Open in browser") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }.buttonStyle(.dashy).controlSize(.small)
            }
        }
        .task(id: path) {
            let p = path, e = ext, limit = Self.readLimit
            if Self.imageTypes.contains(e) {
                image = await Task.detached { NSImage(contentsOfFile: p) }.value
            } else if Self.textTypes.contains(e) {
                // A report can be big; show the start.
                let read = await Task.detached { () -> (String, Bool)? in
                    guard let h = FileHandle(forReadingAtPath: p) else { return nil }
                    defer { try? h.close() }
                    guard let data = try? h.read(upToCount: limit) else { return nil }
                    return (String(decoding: data, as: UTF8.self), data.count >= limit)
                }.value
                text = read?.0
                truncated = read?.1 ?? false
            }
        }
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        IconButton(symbol, help: help, action: action)
    }
}

/// What the Overview card shows for an agent: an open callout (needs you), else a pinned widget's summary.
struct WidgetHighlightView: View {
    let highlight: (text: String, tone: String?, callout: Bool)

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: highlight.callout ? "exclamationmark.bubble.fill" : "square.grid.2x2")
                .font(Typo.ui(size: 9.5)).foregroundStyle(highlight.callout ? WidgetStyle.color(highlight.tone) : Color.secondary)
            Text(highlight.text).font(Typo.ui(size: 11.5, weight: highlight.callout ? .medium : .regular)).lineLimit(1)
                .foregroundStyle(highlight.callout ? Color.primary : Color.secondary)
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
