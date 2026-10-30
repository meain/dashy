import DashyCore
import SwiftUI

struct InspectorView: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if !agent.isReplaying, !agent.plan.isEmpty { plan }
                changes
                let overlaps = model.store.overlaps(for: agent)
                if !overlaps.isEmpty { overlapBox(overlaps) }
                if !agent.children.isEmpty { subagents }
                let background = agent.backgroundTasks
                if !background.isEmpty { backgroundSection(background) }
                session
            }
            .padding(16)
            // Clears the title bar area, so it lines up with the chat header.
            .padding(.top, 40 * max(1, FontSettings.shared.scale))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var plan: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader("Plan", trailing: "\(agent.plan.filter { $0.status == .completed }.count)/\(agent.plan.count)")
            ForEach(Array(agent.plan.enumerated()), id: \.offset) { _, e in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Group {
                        switch e.status {
                        case .completed: Text("✓").foregroundStyle(Palette.work)
                        case .inProgress: Text("◐").foregroundStyle(.primary)
                        case .pending: Text("○").foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 14)
                    Text(e.content)
                        .font(Typo.ui(size: 12.5, weight: e.status == .inProgress ? .semibold : .regular))
                        .foregroundStyle(e.status == .pending ? .secondary : .primary)
                }
                .font(Typo.ui(size: 11))
            }
        }
    }

    private var changes: some View {
        let files = agent.isReplaying ? [] : agent.changedFiles
        return VStack(alignment: .leading, spacing: 6) {
            SectionHeader("Changes", trailing: files.isEmpty ? nil : "\(files.count) file\(files.count == 1 ? "" : "s")")
            if files.isEmpty {
                Text(agent.isReplaying ? "Loading session…" : "No edits yet").font(Typo.ui(size: 12)).foregroundStyle(.tertiary)
            }
            ForEach(files) { f in
                HStack {
                    Text(Format.relative(f.path, to: agent.record.cwd))
                        .font(Typo.ui(size: 11.5, design: .monospaced)).lineLimit(1).truncationMode(.head)
                    Spacer()
                    if f.isNew {
                        Text("+\(f.added)").foregroundStyle(Palette.added)
                    } else {
                        Text("+\(f.added)").foregroundStyle(Palette.added)
                        Text("−\(f.removed)").foregroundStyle(Palette.removed)
                    }
                }
                .font(Typo.ui(size: 11.5, design: .monospaced))
            }
            Button { model.reviewOpen = true } label: {
                HStack(spacing: 6) { Text("Review"); Kbd("⌘D") }
            }
            .padding(.top, 4)
        }
    }

    private func overlapBox(_ overlaps: [Overlap]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Overlap", systemImage: "exclamationmark.triangle.fill").font(Typo.ui(size: 12, weight: .semibold))
                .foregroundStyle(Color(red: 0.7, green: 0.45, blue: 0.05))
            ForEach(overlaps.prefix(4)) { o in
                (Text("“\(o.otherTitle)” touched ") + Text(o.path).font(Typo.ui(size: 11.5, design: .monospaced))
                    + Text(Format.ago(o.date) == "now" ? " just now" : " \(Format.ago(o.date)) ago"))
                    .font(Typo.ui(size: 12))
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(red: 1, green: 0.973, blue: 0.9), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(red: 0.95, green: 0.86, blue: 0.6)))
    }

    private var subagents: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader("Subagents", trailing: "\(agent.children.count)")
            ForEach(agent.children.reversed()) { c in
                Button { model.viewedSubagent = c } label: {
                    HStack(spacing: 8) {
                        StateDot(state: c.state, size: 6)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(c.subagentLabel).font(Typo.ui(size: 12.5)).lineLimit(2)
                            if let n = c.subagentName { Text(n).font(Typo.ui(size: 11)).foregroundStyle(.secondary) }
                        }
                        Spacer(minLength: 0)
                        Pill(text: c.subagentStatus.label, style: c.subagentStatus == .running ? .accent : .plain)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("View thread")
                .contextMenu {
                    if c.subagentStatus == .running { Button("Stop subagent") { _ = c.cancel() } }
                }
            }
        }
    }

    private func backgroundSection(_ tasks: [BackgroundItem]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                SectionHeader("Running in background", trailing: "\(tasks.count)")
                if tasks.filter({ $0.canStop && !$0.stopping }).count > 1 {
                    Button { agent.stopAllBackground() } label: {
                        Text("Stop all").font(Typo.ui(size: 11.5)).foregroundStyle(Palette.error)
                    }
                    .buttonStyle(.plain)
                }
            }
            ForEach(tasks.reversed()) { t in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    ProgressView().controlSize(.mini)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(t.title).font(Typo.ui(size: 12.5)).lineLimit(2)
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            Text("\(t.kind.label) · \(Format.duration(ctx.date.timeIntervalSince(t.startedAt)))")
                                .font(Typo.ui(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    StopBackgroundButton(agent: agent, item: t)
                }
            }
        }
    }

    private var session: some View {
        VStack(alignment: .leading, spacing: 7) {
            SectionHeader("Session")
            if let u = agent.usage {
                row("Context", "\(Format.tokens(u.used)) / \(Format.tokens(u.size))")
                Meter(fraction: u.fraction, height: 4).padding(.bottom, 4)
            }
            row("Cost", Format.cost(agent.cost))
            if let start = agent.turnStartedAt {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    row("Turn time", Format.duration(ctx.date.timeIntervalSince(start)))
                }
            }
            row("Turns", "\(agent.turn)")
            row("Directory", Format.tildify(agent.record.cwd))
            if let sid = agent.sessionId { row("Session", String(sid.prefix(8))) }
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(k).foregroundStyle(.secondary)
            Spacer()
            Text(v).lineLimit(1).truncationMode(.head).textSelection(.enabled)
        }
        .font(Typo.ui(size: 12))
    }
}

/// A subagent's own transcript, read-only, in a sheet over the window.
struct SubagentSheet: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                StateDot(state: agent.state, size: 7)
                VStack(alignment: .leading, spacing: 1) {
                    Text(agent.subagentLabel).font(Typo.ui(size: 14, weight: .semibold)).lineLimit(1)
                    if let n = agent.subagentName {
                        Text(n).font(Typo.ui(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
                if agent.subagentState != nil {
                    Pill(text: agent.subagentStatus.label, style: agent.subagentStatus == .running ? .accent : .plain)
                }
                Button("Done") { model.viewedSubagent = nil }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20).padding(.vertical, 10)
            Divider()
            if agent.entries.isEmpty {
                Text("No messages yet").font(Typo.ui(size: 12)).foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                TranscriptView(agent: agent)
            }
        }
        .frame(minWidth: 640, idealWidth: 760, minHeight: 480, idealHeight: 640)
    }
}
