import DashyCore
import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @FocusState private var filterFocused: Bool

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.tertiary)
                TextField("Filter agents", text: $model.filter).textFieldStyle(.plain)
                    .focused($filterFocused)
                    .onChange(of: model.filterFocusToken) { _, _ in filterFocused = true }
                    .onSubmit {
                        if let first = model.filteredGroups.first?.1.first { model.select(first.id); model.composerFocusToken += 1 }
                    }
                Kbd("⌘K")
            }
            .font(Typo.ui(size: 12.5))
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(Palette.subtle, in: RoundedRectangle(cornerRadius: 7))
            .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 6)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1, pinnedViews: []) {
                    ForEach(model.filteredGroups, id: \.0) { group, agents in
                        HStack {
                            Text(group.rawValue.uppercased()).kerning(0.3)
                            Spacer()
                            Text("\(agents.count)")
                        }
                        .font(Typo.ui(size: 10.5, weight: .semibold))
                        .foregroundStyle(group == .needsYou ? Palette.need : .secondary)
                        .padding(.horizontal, 10).padding(.top, 12).padding(.bottom, 4)
                        ForEach(agents) { a in
                            AgentRow(agent: a, selected: model.store.selectedId == a.id)
                                .contentShape(Rectangle())
                                .onTapGesture { model.mode = .focus; model.select(a.id) }
                                .contextMenu { AgentContextMenu(agent: a) }
                            ForEach(a.children) { c in
                                ChildRow(agent: c)
                                    .contentShape(Rectangle())
                                    .onTapGesture { model.mode = .focus; model.select(a.id) }
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }
            .overlay {
                if model.store.agents.isEmpty {
                    VStack(spacing: 8) {
                        Text("No agents yet").foregroundStyle(.secondary)
                        Button("New Agent…") { model.showNewAgent = true }
                    }
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.5))
    }
}

struct AgentRow: View {
    let agent: AgentSession
    var selected = false
    @Environment(AppModel.self) private var model

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { ctx in
            HStack(alignment: .top, spacing: 9) {
                StateDot(state: agent.state).padding(.top, 5)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(agent.title).font(Typo.ui(size: 13, weight: .medium)).lineLimit(1)
                        Spacer(minLength: 4)
                        if model.terminalOpen.contains(agent.id) {
                            Image(systemName: "terminal").font(Typo.ui(size: 10)).foregroundStyle(.secondary)
                        }
                        Text(Format.ago(agent.record.lastActivityAt, now: ctx.date))
                            .font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
                    }
                    Text(subtitle)
                        .font(Typo.ui(size: 11.5))
                        .foregroundStyle(agent.state == .needsYou ? Palette.need.opacity(0.9) : .secondary)
                        .lineLimit(1)
                    if let u = agent.usage, u.fraction >= 0.5 {
                        Meter(fraction: u.fraction).padding(.top, 3)
                    }
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(selected ? Color(nsColor: .selectedContentBackgroundColor).opacity(0.16) : .clear,
                        in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private var subtitle: String {
        let place = agent.record.isolation == .sameDirectory ? agent.record.projectName : agent.record.directoryName
        return "\(place) · \(agent.activityLine)"
    }
}

struct ChildRow: View {
    let agent: AgentSession
    var body: some View {
        HStack(spacing: 8) {
            StateDot(state: agent.state, size: 6)
            Text("↳ \(agent.subagentName ?? "Subagent")")
                .font(Typo.ui(size: 12)).foregroundStyle(.secondary)
            if let t = agent.subagentTask {
                Text(t).font(Typo.ui(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
            }
            Spacer()
        }
        .padding(.leading, 28).padding(.vertical, 3)
    }
}

struct AgentContextMenu: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model

    var body: some View {
        Button("Review Changes") { model.mode = .focus; model.select(agent.id); model.reviewOpen = true }
        Button("Toggle Terminal") { model.select(agent.id); model.toggleTerminal(agent) }
        Button("Open in Terminal App") { model.openInTerminalApp(agent) }
        Button("Reveal in Finder") { model.revealInFinder(agent.record.cwd) }
        Button("Open Log") { model.openLog(agent) }
        Divider()
        if agent.isWorking { Button("Cancel Turn") { agent.cancel() } }
        Button("Restart") { model.store.restart(agent) }
        Divider()
        Button("Archive") { model.archive(agent, removeWorkspace: false) }
        if agent.record.isolation != .sameDirectory {
            Button("Archive and Remove Workspace") { model.archive(agent, removeWorkspace: true) }
        }
    }
}
