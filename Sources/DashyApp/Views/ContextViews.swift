import DashyCore
import SwiftUI

private extension ContextBreakdown.Kind {
    var color: Color {
        switch self {
        case .rest: return Color.secondary.opacity(0.55)
        case .files: return Color(red: 0.36, green: 0.55, blue: 0.94)
        case .commands: return Palette.need
        case .edits: return Palette.work
        case .subagents: return Palette.done
        case .lookups: return Color(red: 0.16, green: 0.63, blue: 0.60)
        case .chat: return Palette.background
        }
    }
}

/// The context figure in the pane header ("74% context"). Clicking it shows what fills the window.
struct ContextButton: View {
    let agent: AgentSession
    let usage: UsageInfo
    var compact = false
    @ViewState private var open = false

    var body: some View {
        let hot = usage.fraction >= 0.7
        let percent = Int(usage.fraction * 100)
        Button { open = true } label: {
            Text(compact ? "\(percent)%" : "\(percent)% context")
                .foregroundStyle(hot ? Palette.need : .secondary)
                .fontWeight(hot ? .semibold : .regular)
                .fixedSize()
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(percent)% of the context window used. Click to see what fills it.")
        .popover(isPresented: $open, arrowEdge: .bottom) { ContextPopover(agent: agent, isPresented: $open) }
    }
}

/// What fills the context window: a bar and a row per kind of thing, each with its largest item (a click scrolls
/// the chat to it), and the two ways to make room. Only the total is the adapter's number; the rest is estimated.
struct ContextPopover: View {
    let agent: AgentSession
    @Binding var isPresented: Bool
    @Environment(AppModel.self) private var model
    /// Worked out when the popover opens and when the total changes, not per render: it reads the files the agent read.
    @ViewState private var breakdown: ContextBreakdown?
    @ViewState private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let b = breakdown {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(CompactionText.tokens(b.used)) of \(CompactionText.tokens(b.size))")
                        .font(Typo.ui(size: 13, weight: .semibold))
                    Spacer()
                    Text("the split is estimated").font(Typo.ui(size: 10.5)).foregroundStyle(.secondary)
                        .help("The total comes from Claude. The split is worked out from the size of the text in the chat, and of the files read as they are now, so it is approximate.")
                }
                bar(b)
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(b.rows) { row($0) }
                }
                actions(b)
            } else if loaded {
                Text("No context figures yet.").font(Typo.ui(size: 12)).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(width: 320)
        .onAppear { refresh() }
        .onChange(of: agent.usage?.used) { _, _ in refresh() }
    }

    private func refresh() {
        breakdown = agent.contextBreakdown
        loaded = true
    }

    private func bar(_ b: ContextBreakdown) -> some View {
        GeometryReader { g in
            HStack(spacing: 1) {
                ForEach(b.rows) { r in
                    Rectangle().fill(r.kind.color)
                        .frame(width: max(1, (g.size.width - CGFloat(b.rows.count - 1)) * CGFloat(r.tokens) / CGFloat(max(1, b.size))))
                }
                Spacer(minLength: 0)
            }
        }
        .frame(height: 8)
        .background(Palette.subtle)
        .clipShape(RoundedRectangle(cornerRadius: 3))
    }

    @ViewBuilder private func row(_ r: ContextBreakdown.Row) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Circle().fill(r.kind.color).frame(width: 7, height: 7)
                Text(r.count > 0 ? "\(r.kind.title) · \(r.count)" : r.kind.title).font(Typo.ui(size: 12)).lineLimit(1)
                Spacer(minLength: 6)
                Text("≈ \(CompactionText.tokens(r.tokens))").font(Typo.ui(size: 12)).monospacedDigit().foregroundStyle(.secondary)
            }
            if let top = r.top, r.count > 1 || top.tokens * 4 >= r.tokens {
                Button { jump(to: top.entryId) } label: {
                    HStack(spacing: 6) {
                        Text(top.label).font(Typo.mono(size: 11)).lineLimit(1).truncationMode(.middle)
                        if top.count > 1 { Text("\(top.count)×").font(Typo.ui(size: 11)) }
                        Spacer(minLength: 6)
                        // With one item the row above already says its size.
                        if r.count > 1 { Text("≈ \(CompactionText.tokens(top.tokens))").font(Typo.ui(size: 11)).monospacedDigit() }
                    }
                    .foregroundStyle(.secondary)
                    .padding(.leading, 13)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(top.count > 1 ? "The largest of these. Click to go to the first one in the chat." : "The largest of these. Click to go to it in the chat.")
            }
        }
    }

    @ViewBuilder private func actions(_ b: ContextBreakdown) -> some View {
        let anchor = b.suggestion.flatMap { s in agent.canSummarize(from: s.entryId) ? s : nil }
        if anchor != nil || agent.canCompactNow {
            HStack(spacing: 6) {
                if let anchor {
                    Button {
                        isPresented = false
                        model.summarize(agent, from: anchor.entryId)
                    } label: {
                        Text("Summarize from before \(anchor.label)").lineLimit(1).truncationMode(.middle)
                    }
                    .buttonStyle(.dashyProminent)
                    .help("Replace everything after the reply that came before \"\(anchor.label)\" with a summary the agent writes. The full conversation stays as an earlier version.")
                }
                if agent.canCompactNow {
                    Button("Compact all") {
                        isPresented = false
                        model.compact(agent)
                    }
                    .buttonStyle(.dashy)
                    .help("Compact the whole conversation now. It can be undone.")
                }
            }
            .controlSize(.small)
            .padding(.top, 2)
        }
    }

    private func jump(to entryId: String) {
        isPresented = false
        model.jumpInChat(agent, to: entryId)
    }
}
