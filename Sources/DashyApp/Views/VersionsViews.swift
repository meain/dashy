import DashyCore
import SwiftUI

/// The branch icon in the pane header. Click it for the card's versions: every rewind, edit, summary, compaction
/// undo and fork inside the card keeps what it cut as a version, listed here as an outline. It is always there so
/// the first fork has somewhere to start; it counts the versions once there are two.
struct VersionsButton: View {
    let agent: AgentSession
    @ViewState private var open = false
    @ViewState private var hovering = false

    var body: some View {
        let count = agent.record.shownVersions.count
        let has = count > 1
        Button { open.toggle() } label: {
            HStack(spacing: 3) {
                Image(systemName: "arrow.triangle.branch").font(Typo.ui(size: 11.5, weight: .medium))
                if has { Text("\(count)").font(Typo.ui(size: 10.5, weight: .semibold)) }
            }
            .foregroundStyle(has ? Color.accentColor : (hovering ? Color.primary : Color.secondary))
            .padding(.horizontal, has ? 6 : 4).padding(.vertical, 2)
            .background(has ? Palette.accentSoft : Color.primary.opacity(hovering ? 0.07 : 0), in: Capsule())
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(has ? "\(count) versions of this conversation" : "Versions: fork or rewind and keep both")
        .popover(isPresented: $open, arrowEdge: .bottom) { VersionsPanel(agent: agent, close: { open = false }) }
    }
}

/// The outline: the versions as a tree, indented by what each came from, the one on screen marked. Click a row to
/// show it; the ⋯ on a row renames or hides it. Below it, the cards forked from this one, and the fork button.
struct VersionsPanel: View {
    let agent: AgentSession
    var close: () -> Void = {}
    @Environment(AppModel.self) private var model
    @ViewState private var editing: String?
    @ViewState private var draft = ""

    var body: some View {
        let record = agent.record
        let rows = record.versionOutline()
        let kids = model.store.agents.filter { $0.record.forkedFrom?.agentId == agent.id }
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader("Versions", trailing: rows.count > 1 ? "\(rows.count)" : nil)
            if let from = record.forkedFrom { forkedFromRow(from) }
            if rows.isEmpty {
                // Nothing branched yet: the card is its own only version.
                HStack(spacing: 8) {
                    Circle().fill(Color.accentColor).frame(width: 7, height: 7)
                    Text(record.title).font(Typo.ui(size: 12.5, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 6)
                    Text("live").font(Typo.ui(size: 11)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 6).padding(.vertical, 4)
                Text("Rewind to an earlier message, or fork from here, and what you leave stays here to come back to.")
                    .font(Typo.ui(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(rows) { row in
                        VersionRowView(agent: agent, row: row, editing: $editing, draft: $draft)
                    }
                }
            }
            if !kids.isEmpty {
                Divider()
                SectionHeader("Forked to new cards")
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(kids) { k in cardRow(k) }
                }
            }
            Divider()
            HStack(spacing: 8) {
                Button { model.branchAtEnd(agent) } label: { Label("Fork from here", systemImage: "arrow.triangle.branch") }
                    .buttonStyle(.dashyBorderless)
                    .disabled(!agent.canBranchAtEnd)
                    .help(agent.canBranchAtEnd ? "A new version of this conversation, as it is now, to take another way. This one stays in the list."
                                                : "Forking needs a running agent with nothing in progress and at least one reply.")
                Spacer()
                if agent.isRewinding || agent.isReplaying {
                    ProgressView().controlSize(.small)
                }
            }
        }
        .padding(12)
        .frame(width: 340)
    }

    private func forkedFromRow(_ from: ForkOrigin) -> some View {
        let parent = model.store.agents.first { $0.id == from.agentId }
        return HStack(spacing: 6) {
            Image(systemName: "arrow.turn.up.left").font(Typo.ui(size: 10.5)).foregroundStyle(.secondary)
            Text("Forked from").foregroundStyle(.secondary)
            if let parent {
                Button { close(); model.select(parent.id) } label: {
                    Text(parent.title).lineLimit(1).foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
            } else {
                Text(from.title).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .font(Typo.ui(size: 11.5))
        .padding(.horizontal, 6)
    }

    private func cardRow(_ k: AgentSession) -> some View {
        Button { close(); model.select(k.id) } label: {
            HStack(spacing: 8) {
                StateDot(state: k.state, size: 7)
                Text(k.title).font(Typo.ui(size: 12)).lineLimit(1)
                Spacer(minLength: 6)
                Image(systemName: "arrow.up.right").font(Typo.ui(size: 10)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open this card")
    }
}

/// One version in the outline.
private struct VersionRowView: View {
    let agent: AgentSession
    let row: VersionRow
    @Binding var editing: String?
    @Binding var draft: String
    @Environment(AppModel.self) private var model
    @ViewState private var hovering = false

    var body: some View {
        let v = row.version
        let label = agent.record.displayLabel(v)
        let canSwitch = agent.canSwitchVersion(v.id)
        HStack(spacing: 8) {
            Circle()
                .fill(row.isCurrent ? Color.accentColor : (v.isGone ? Color.clear : Color.secondary.opacity(0.45)))
                .overlay(Circle().strokeBorder(v.isGone ? Color.secondary.opacity(0.4) : .clear, lineWidth: 1))
                .frame(width: 7, height: 7)
            if editing == v.id {
                TextField("Name", text: $draft)
                    .textFieldStyle(.plain)
                    .font(Typo.ui(size: 12.5))
                    .onSubmit { agent.renameVersion(v.id, to: draft); editing = nil }
                    .onExitCommand { editing = nil }
            } else {
                Text(label)
                    .font(Typo.ui(size: 12.5, weight: row.isCurrent ? .semibold : .regular))
                    .foregroundStyle(v.isGone ? .secondary : .primary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                if hovering {
                    menu(v)
                } else {
                    Text(meta(v)).font(Typo.ui(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .padding(.leading, 6 + CGFloat(row.depth) * 14).padding(.trailing, 6).padding(.vertical, 4)
        .background(row.isCurrent ? Palette.accentSoft : (hovering && canSwitch ? Color.primary.opacity(0.05) : .clear),
                    in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { if canSwitch, editing == nil { model.switchVersion(agent, id: v.id) } }
        .contextMenu { menuItems(v) }
        .help(help(v, canSwitch: canSwitch))
    }

    private func meta(_ v: AgentVersion) -> String {
        if v.isGone { return "log gone" }
        let turns = row.isCurrent ? agent.entries.filter { $0.kind == .user }.count : v.turns
        let n = turns.map { "\($0) \($0 == 1 ? "turn" : "turns")" }
        if row.isCurrent { return (["live"] + [n].compactMap { $0 }).joined(separator: " · ") }
        return ([n, Format.ago(v.lastActiveAt)].compactMap { $0 }).joined(separator: " · ")
    }

    private func help(_ v: AgentVersion, canSwitch: Bool) -> String {
        if row.isCurrent { return "This is the version on screen" }
        if v.isGone { return "Claude Code no longer has this version's session log, so it can't be opened." }
        if !canSwitch { return "Wait for the agent to finish before switching." }
        let how: String
        switch v.kind {
        case .original: how = "The conversation before the first change"
        case .rewind: how = "Made by going back to an earlier reply"
        case .edit: how = "Made by editing an earlier message"
        case .fork: how = "Made by forking the conversation"
        case .summary: how = "Made by summarizing from a message"
        case .compaction: how = "The history from before a compaction"
        }
        return how + ". Click to show it."
    }

    private func menu(_ v: AgentVersion) -> some View {
        Menu { menuItems(v) } label: {
            Icon("ellipsis", size: .small).contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    @ViewBuilder private func menuItems(_ v: AgentVersion) -> some View {
        Button("Show This Version") { model.switchVersion(agent, id: v.id) }
            .disabled(!agent.canSwitchVersion(v.id))
        Button("Rename…") { draft = agent.record.displayLabel(v); editing = v.id }
        if !row.isCurrent {
            Button("Hide from List") { agent.archiveVersion(v.id) }
        }
    }
}
