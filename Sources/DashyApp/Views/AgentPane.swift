import DashyCore
import AppKit
import SwiftUI

/// Overview's right pane: the highlighted agent, with most of what the full-window view has —
/// controls, tabs (thread, background processes, subagents, files, links), pending requests, composer
/// and terminal. Double-click a card (or ⤢) for full window.
struct AgentPane: View {
    /// Where the pane sits. Review and the pop-out window each draw things the pane would otherwise repeat.
    enum Context { case overview, review, window }

    let agent: AgentSession
    var context: Context = .overview
    /// Set in the pop-out window: toggles keeping the window above others.
    var onTop: Binding<Bool>? = nil
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @ViewState private var isDropTargeted = false

    /// A shell view lives in one place only: Review draws its own full-width drawer, and a chat window
    /// takes the drawer from the pane while it is open.
    private var showsTerminal: Bool {
        switch context {
        case .review: return false
        case .overview: return !model.poppedChats.contains(agent.id)
        case .window: return true
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            stats
            Divider()
            StatusBanner(agent: agent)
            AgentTabBar(agent: agent)
            AgentTabContent(agent: agent, compact: true)
            PendingStack(agent: agent)
            ListenPill(agent: agent)
            ComposerView(agent: agent)
            if showsTerminal && model.terminalOpen.contains(agent.id) && !model.poppedOut.contains(agent.id) {
                TerminalDrawer(agent: agent)
                    .frame(height: model.terminalHeight)
            }
        }
        .overlay { BtwOverlay(agent: agent) }
        // Files and images dropped anywhere on the pane become attachments, not just on the input box.
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 2).padding(2)
            .opacity(isDropTargeted ? 1 : 0).allowsHitTesting(false))
        .dropDestination(for: URL.self) { urls, _ in
            let found = urls.compactMap(Attachment.from(url:))
            guard !found.isEmpty else { return false }
            model.attachments[agent.id, default: []] += found
            return true
        } isTargeted: { isDropTargeted = $0 }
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
            if let m = agent.effortOption { OptionMenu(agent: agent, option: m, prefix: "effort: ") }
            if let m = agent.modeOption { OptionMenu(agent: agent, option: m) }
            if context != .review {
                Button { model.toggleReview() } label: { Image(systemName: "plusminus") }
                    .buttonStyle(.dashyBorderless).help("Review changes (⌘D)")
            }
            Button { model.toggleTerminal(agent) } label: { Image(systemName: "terminal") }
                .buttonStyle(.dashyBorderless).help("Terminal (⌃`)")
            if let onTop {
                Button { onTop.wrappedValue.toggle() } label: { Image(systemName: onTop.wrappedValue ? "rectangle.on.rectangle.fill" : "rectangle.on.rectangle") }
                    .buttonStyle(.dashyBorderless).help("Keep this window above others")
            }
            if context != .window {
                Button { openWindow(id: "chat", value: agent.id) } label: { Image(systemName: "rectangle.portrait.on.rectangle.portrait") }
                    .buttonStyle(.dashyBorderless).help("Pop out chat (⌥⇧⌘↩)")
            }
        }
        .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 4)
    }

    /// What the agent is about: directory, plan, context and cost. What it has going on is in the tabs below.
    private var stats: some View {
        statsLine
            .font(Typo.ui(size: 11.5)).foregroundStyle(.secondary)
            .padding(.horizontal, 14).padding(.bottom, 8)
    }

    private var statsLine: some View {
        HStack(spacing: 8) {
            Image(systemName: "folder").font(Typo.ui(size: 10.5))
            Text(agent.record.isolation == .sameDirectory ? agent.record.projectName : agent.record.directoryName)
                .lineLimit(1).truncationMode(.middle)
            if agent.isReplaying {
                Text("· loading session…")
            }
            if !agent.isReplaying, !agent.plan.isEmpty {
                let done = agent.plan.filter { $0.status == .completed }.count
                Text("· plan \(done)/\(agent.plan.count)")
            }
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

/// Pop-out window mirroring the right pane for one agent: the same chat, tabs and controls.
struct ChatWindow: View {
    let agentId: UUID?
    @Environment(AppModel.self) private var model
    @ViewState private var onTop = false

    var body: some View {
        if let a = model.store.agent(agentId) {
            AgentPane(agent: a, context: .window, onTop: $onTop)
                .navigationTitle(a.title)
                .background(WindowLevelSetter(onTop: onTop))
                .frame(minWidth: 420, minHeight: 400)
                .background(Color(nsColor: .textBackgroundColor))
                // While the window is open the pane hides its terminal drawer, so a shell view is only ever in one place.
                .onAppear { model.poppedChats.insert(a.id) }
                .onDisappear { model.poppedChats.remove(a.id) }
        } else {
            Text("Agent not found").foregroundStyle(.secondary).frame(minWidth: 400, minHeight: 200)
        }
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
