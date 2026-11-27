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
            AgentHeader(agent: agent, context: context, onTop: onTop)
            ContextGauge(agent: agent)
            VersionNudge(agent: agent)
            StatusBanner(agent: agent, compact: true)
            AgentTabBar(agent: agent)
            AgentTabContent(agent: agent, compact: true)
            PendingStack(agent: agent, compact: true)
            ListenPill(agent: agent)
            ComposerView(agent: agent, compact: true)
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

/// Stops one background shell or task. Nothing for items the adapter can't stop (a tool call left open).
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
            .help("Stop this background task")
        }
    }
}
