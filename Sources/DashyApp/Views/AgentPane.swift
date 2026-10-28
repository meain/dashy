import DashyCore
import AppKit
import SwiftUI

/// Overview's right pane: the highlighted agent, with most of what the full-window view has —
/// controls, transcript, pending requests, composer and terminal. Double-click a card (or ⤢) for full window.
struct AgentPane: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model
    @ViewState private var showBackground = false

    var body: some View {
        VStack(spacing: 0) {
            header
            stats
            Divider()
            StatusBanner(agent: agent)
            TranscriptView(agent: agent, compact: true)
            PendingStack(agent: agent)
            ComposerView(agent: agent)
            if model.terminalOpen.contains(agent.id) && !model.poppedOut.contains(agent.id) {
                TerminalDrawer(agent: agent)
                    .frame(height: 260)
            }
        }
        .onAppear { agent.markRead() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            StateDot(state: agent.state)
            Text(agent.title).font(Typo.ui(size: 13.5, weight: .semibold)).lineLimit(1)
            if agent.record.scheduleId != nil { ScheduleBadge(scheduleId: agent.record.scheduleId) }
            if !agent.isSubagent { BookmarkStar(id: agent.id, on: agent.record.isBookmarked, always: true) }
            Spacer(minLength: 4)
            if let m = agent.modelOption { OptionMenu(agent: agent, option: m) }
            if let m = agent.modeOption { OptionMenu(agent: agent, option: m) }
            Button { model.toggleReview() } label: { Image(systemName: "plusminus") }
                .buttonStyle(.dashyBorderless).help("Review changes (⌘D)")
            Button { model.toggleTerminal(agent) } label: { Image(systemName: "terminal") }
                .buttonStyle(.dashyBorderless).help("Terminal (⌃`)")
            Button { model.expand(agent) } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                .buttonStyle(.dashyBorderless).help("Open full window (double-click the card, or space)")
        }
        .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 4)
    }

    /// The inspector's essentials, plus a second line when subagents or background shells are around.
    private var stats: some View {
        VStack(alignment: .leading, spacing: 4) {
            statsLine
            linksLine
            workLine
        }
        .font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
        .padding(.horizontal, 14).padding(.bottom, 8)
    }

    /// Links from the conversation, one menu per group (groups in the order of the rules in Settings,
    /// links in the order they appeared). Click a link to open it.
    @ViewBuilder private var linksLine: some View {
        let groups = agent.isReplaying ? [] : LinkClassifier.group(agent.links, rules: model.store.settings.effectiveLinkRules)
        if !groups.isEmpty {
            FlowRow(spacing: 10) {
                Text("🔗")
                ForEach(groups) { g in
                    Menu {
                        ForEach(g.urls, id: \.self) { u in
                            Button(LinkClassifier.label(u)) { open(u) }.help(u)
                        }
                    } label: {
                        Text("\(g.name) \(g.urls.count)")
                    }
                    .menuStyle(.button).buttonStyle(.plain).fixedSize()
                    .help(g.urls.count == 1 ? g.urls[0] : "\(g.urls.count) links")
                }
            }
        }
    }

    private func open(_ url: String) {
        if let u = URL(string: url) { NSWorkspace.shared.open(u) }
    }

    /// Subagents (a menu of their threads) and background shells and tool calls (a popover with what runs).
    @ViewBuilder private var workLine: some View {
        // A resuming session replays its history, and subagents and shells come and go meanwhile: wait for the end.
        let shells = agent.isReplaying ? [] : agent.backgroundTasks.filter { $0.kind != .subagent }
        if !agent.isReplaying, !agent.children.isEmpty || !shells.isEmpty {
            HStack(spacing: 10) {
                if !agent.children.isEmpty {
                    Menu {
                        ForEach(agent.children) { c in
                            Button("\(c.subagentLabel) (\(c.subagentStatus.label))") { model.viewedSubagent = c }
                        }
                        if !agent.runningSubagents.isEmpty {
                            Divider()
                            ForEach(agent.runningSubagents) { c in
                                Button("Stop \(c.subagentLabel)") { _ = c.cancel() }
                            }
                        }
                    } label: {
                        let running = agent.runningSubagents.count
                        Text("\(agent.children.count) subagent\(agent.children.count == 1 ? "" : "s")"
                            + (running > 0 ? " (\(running) running)" : " (done)"))
                    }
                    .menuStyle(.button).buttonStyle(.plain).fixedSize()
                    .help("View a subagent's thread")
                }
                if !shells.isEmpty {
                    Button { showBackground = true } label: {
                        Text("⟳ \(shells.count) running in background").foregroundStyle(Palette.work)
                    }
                    .buttonStyle(.plain)
                    .help("See what is running")
                    .popover(isPresented: $showBackground, arrowEdge: .bottom) { BackgroundPopover(agent: agent) }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var statsLine: some View {
        HStack(spacing: 8) {
            Text(agent.record.isolation == .sameDirectory ? agent.record.projectName : agent.record.directoryName)
                .lineLimit(1).truncationMode(.middle)
            if agent.isReplaying {
                Text("· loading session…")
            }
            if !agent.isReplaying, !agent.plan.isEmpty {
                let done = agent.plan.filter { $0.status == .completed }.count
                Text("· plan \(done)/\(agent.plan.count)")
            }
            let files = agent.isReplaying ? 0 : agent.changedFiles.count
            if files > 0 { Text("· \(files) file\(files == 1 ? "" : "s") changed") }
            if let u = agent.usage {
                Text("· \(Int(u.fraction * 100))% context").foregroundStyle(u.fraction >= 0.7 ? Palette.need : .secondary)
            }
            if agent.cost > 0 { Text("· \(Format.cost(agent.cost))") }
            let overlaps = model.store.overlaps(for: agent)
            if !overlaps.isEmpty {
                Label("\(overlaps.count) overlap", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color(red: 0.7, green: 0.45, blue: 0.05))
                    .help(overlaps.prefix(4).map { "“\($0.otherTitle)” touched \($0.path)" }.joined(separator: "\n"))
            }
            Spacer(minLength: 0)
        }
    }
}

/// What is running in the background right now: the command of each shell, how long, and its id.
struct BackgroundPopover: View {
    let agent: AgentSession

    var body: some View {
        let items = agent.backgroundTasks.filter { $0.kind != .subagent }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SectionHeader("Running in background", trailing: "\(items.count)")
                if items.filter({ $0.canStop && !$0.stopping }).count > 1 {
                    Button { agent.stopAllBackground() } label: {
                        Text("Stop all").font(Typo.ui(size: 11.5)).foregroundStyle(Palette.error)
                    }
                    .buttonStyle(.plain)
                }
            }
            if items.isEmpty {
                Text("Nothing is running any more.").font(Typo.ui(size: 12)).foregroundStyle(.secondary)
            }
            ForEach(items) { t in
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(t.title).font(Typo.mono(size: 11.5)).textSelection(.enabled).lineLimit(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            Text("\(t.kind.label) · \(Format.duration(ctx.date.timeIntervalSince(t.startedAt)))" + (t.detail.map { " · \($0)" } ?? ""))
                                .font(Typo.ui(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                    StopBackgroundButton(agent: agent, item: t)
                }
            }
        }
        .padding(14)
        .frame(width: 380)
    }
}

/// Stops one background shell, task or subagent. Nothing for items the adapter can't stop (a tool call left open).
struct StopBackgroundButton: View {
    let agent: AgentSession
    let item: BackgroundItem

    var body: some View {
        if item.stopping {
            Text("stopping…").font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
        } else if item.canStop {
            Button { agent.stopBackground(item) } label: {
                Text("Stop").font(Typo.ui(size: 11.5)).foregroundStyle(Palette.error)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Palette.error.opacity(0.4)))
            }
            .buttonStyle(.plain)
            .help(item.kind == .subagent ? "Cancel this subagent" : "Stop this background task")
        }
    }
}
