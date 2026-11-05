import DashyCore
import SwiftUI

/// The chat row for a compaction: what happened, how much it freed, the summary, and Undo or Redo.
struct CompactionRow: View {
    let agent: AgentSession
    let entry: TranscriptEntry
    @Environment(AppModel.self) private var model
    @ViewState private var showSummary = false
    @ViewState private var armed = false

    private var mark: CompactionMark? { agent.compactionMark(entry.compactionId) }
    private var inProgress: Bool { entry.text.hasPrefix("Compacting") }
    private var restoredRow: Bool { entry.text.hasPrefix("Restored") }

    var body: some View {
        if let mark, !inProgress, entry.compactionId != nil {
            card(mark)
        } else {
            Label(entry.text, systemImage: "rectangle.compress.vertical")
                .font(Typo.ui(size: 12)).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func card(_ mark: CompactionMark) -> some View {
        let tone = restoredRow ? Color.accentColor : Palette.done
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: restoredRow ? "arrow.uturn.backward" : "rectangle.compress.vertical").foregroundStyle(tone)
                Text(restoredRow ? "Restored the full history" : "Compacted \(mark.triggerLabel)")
                    .font(Typo.ui(size: 12, weight: .semibold)).foregroundStyle(tone)
                if !restoredRow, let sizes = CompactionText.sizes(before: mark.tokensBefore, after: mark.tokensAfter) {
                    Text(sizes).font(Typo.mono(size: 11)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if !restoredRow, mark.summary != nil {
                    Button(showSummary ? "Summary ▴" : "Summary ▾") { showSummary.toggle() }
                        .buttonStyle(.dashyBorderless).controlSize(.small).foregroundStyle(.secondary)
                }
                actionButton(mark)
            }
            if restoredRow {
                Text(agent.canRedoCompaction(mark.id)
                     ? "The next message rereads all of it, uncached. Redo goes back to the compacted conversation until then."
                     : "The next message rereads all of it, uncached.")
                    .font(Typo.ui(size: 11)).foregroundStyle(.secondary)
            } else if showSummary, let summary = mark.summary {
                Divider()
                MarkdownText(text: summary).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(tone.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(tone.opacity(0.25)))
    }

    @ViewBuilder private func actionButton(_ mark: CompactionMark) -> some View {
        if restoredRow {
            if agent.canRedoCompaction(mark.id) {
                Button("Redo compaction") { model.redoCompaction(agent, id: mark.id) }
                    .buttonStyle(.dashyBorderless).controlSize(.small)
            }
        } else if agent.canUndoCompaction(mark.id) {
            // Undoing cuts the messages sent since, so that asks for a second click.
            let later = armed ? agent.messagesAfterCompaction(mark.id) : 0
            Button {
                if armed || agent.messagesAfterCompaction(mark.id) == 0 {
                    armed = false
                    model.undoCompaction(agent, id: mark.id)
                } else {
                    armed = true
                }
            } label: {
                Text(armed ? "Drop \(later) later message\(later == 1 ? "" : "s")? Click again" : "Undo")
            }
            .buttonStyle(.dashyBorderless).controlSize(.small)
            .foregroundStyle(armed ? Palette.error : Color.primary)
            .help("Brings the full conversation back in a new session. Files are untouched, and the next message rereads the history uncached.")
        }
    }
}

/// The small chip on an agent card: the countdown while it is about to be compacted while idle, "compacting"
/// while it runs, then "compacted · Undo" (or "restored · Redo") until the next message.
struct CompactionChip: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            chip(now: ctx.date)
        }
    }

    @ViewBuilder private func chip(now: Date) -> some View {
        if agent.isCompacting {
            label("compacting…", tint: Color.accentColor)
        } else if let mark = agent.record.compactions?.last, let kind = after(mark) {
            switch kind {
            case .undo:
                HStack(spacing: 3) {
                    Text("compacted ·")
                    Button("Undo") { model.undoCompaction(agent, id: mark.id) }.buttonStyle(.plain).underline()
                }
                .modifier(ChipStyle(tint: Palette.done))
                .help("Compacted \(mark.triggerLabel), \(CompactionText.sizes(before: mark.tokensBefore, after: mark.tokensAfter) ?? ""). Undo brings the full conversation back in a new session.")
            case .redo:
                HStack(spacing: 3) {
                    Text("restored ·")
                    Button("Redo") { model.redoCompaction(agent, id: mark.id) }.buttonStyle(.plain).underline()
                }
                .modifier(ChipStyle(tint: Color.accentColor))
            }
        } else if agent.idleCompactionConfig().countdown, case .wait(let at) = agent.idleCompactionVerdict(now: now),
                  at.timeIntervalSince(now) <= IdleCompaction.countdownWindow
        {
            let left = max(1, Int((at.timeIntervalSince(now) / 60).rounded(.up)))
            label("compacts in \(left)m", tint: Color.accentColor)
                .help("This agent's prompt cache expires soon. Dashy compacts it first so your next message is cheaper. Undo is available. Turn it off for this agent in its menu.")
        }
    }

    private enum After { case undo, redo }

    /// A compaction only shows until the next message: a silent one doesn't move `lastActivityAt`, a message does.
    private func after(_ mark: CompactionMark) -> After? {
        if mark.isRestored { return agent.canRedoCompaction(mark.id) ? .redo : nil }
        guard mark.at > agent.record.lastActivityAt, agent.canUndoCompaction(mark.id) else { return nil }
        return .undo
    }

    private func label(_ text: String, tint: Color) -> some View {
        Text(text).modifier(ChipStyle(tint: tint))
    }
}

private struct ChipStyle: ViewModifier {
    let tint: Color
    func body(content: Content) -> some View {
        content
            .font(Typo.ui(size: 10.5)).lineLimit(1).fixedSize()
            .padding(.horizontal, 7).padding(.vertical, 1)
            .foregroundStyle(tint)
            .background(tint.opacity(0.12), in: Capsule())
    }
}
