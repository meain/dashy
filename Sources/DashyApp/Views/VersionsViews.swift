import DashyCore
import SwiftUI

/// The branch icon in the pane header. Click it for the card's versions: every rewind, edit, summary, compaction
/// undo and fork inside the card is a version, and they run side by side. The icon is always there so the first fork has
/// somewhere to start; it counts the versions once there are two, and shows what the *other* versions are doing: a
/// spinner while one works, an amber mark when one needs you, a purple one when one finished.
struct VersionsButton: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model
    @ViewState private var open = false
    @ViewState private var hovering = false

    var body: some View {
        let count = agent.record.shownVersions.count
        let has = count > 1
        let others = model.store.detachedSessions(of: agent.id)
        let activity = VersionActivity.combined(others.map(\.activity))
        Button { open.toggle() } label: {
            HStack(spacing: 3) {
                if activity.isWorking {
                    ProgressView().controlSize(.mini).frame(width: 12, height: 12)
                } else {
                    Image(systemName: "arrow.triangle.branch").font(Typo.ui(size: 11.5, weight: .medium))
                }
                if has { Text("\(count)").font(Typo.ui(size: 10.5, weight: .semibold)) }
            }
            .foregroundStyle(has ? Color.accentColor : (hovering ? Color.primary : Color.secondary))
            .padding(.horizontal, has ? 6 : 4).padding(.vertical, 2)
            .background(has ? Palette.accentSoft : Color.primary.opacity(hovering ? 0.07 : 0), in: Capsule())
            .overlay(alignment: .topTrailing) {
                if let mark = markColor(activity) { Circle().fill(mark).frame(width: 8, height: 8).overlay(Circle().strokeBorder(Palette.card, lineWidth: 1.5)).offset(x: 2, y: -2) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(tooltip(count: count, others: others))
        .popover(isPresented: $open, arrowEdge: .bottom) { VersionsPanel(agent: agent, close: { open = false }) }
    }

    private func markColor(_ a: VersionActivity) -> Color? {
        switch a {
        case .needsYou: return Palette.need
        case .error: return Palette.error
        case .finished: return Palette.done
        default: return nil
        }
    }

    private func tooltip(count: Int, others: [AgentSession]) -> String {
        let busy = others.compactMap { s -> String? in
            guard let word = s.activity.word(), let v = s.ownVersion else { return nil }
            return "\(agent.cardRecord.displayLabel(v)): \(word)"
        }
        if !busy.isEmpty { return busy.joined(separator: "\n") }
        return count > 1 ? "\(count) versions of this conversation" : "Versions: fork or rewind and keep both"
    }
}

/// The outline: the versions as a tree, indented by what each came from, the one on screen marked, each with what it is
/// doing. Click a line to show it. Below it, the cards forked from this one, and two buttons to fork.
struct VersionsPanel: View {
    let agent: AgentSession
    var close: () -> Void = {}
    @Environment(AppModel.self) private var model
    @ViewState private var editing: String?
    @ViewState private var draft = ""
    /// Why the last click did nothing (the agent is loading, the log is gone).
    @ViewState private var note: String?
    /// The row whose Rename and Hide are showing (the ⋯ was clicked).
    @ViewState private var actionsFor: String?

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
                Text("Rewind to an earlier message, or fork, and what you leave stays here and keeps running.")
                    .font(Typo.ui(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(rows) { row in
                        VersionRowView(agent: agent, row: row, editing: $editing, draft: $draft, note: $note, actionsFor: $actionsFor)
                    }
                }
            }
            if let note {
                Text(note).font(Typo.ui(size: 11)).foregroundStyle(Palette.need).padding(.horizontal, 6)
            }
            if !kids.isEmpty {
                Divider()
                SectionHeader("Forked to new cards")
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(kids) { k in cardRow(k) }
                }
            }
            Divider()
            forkButtons
        }
        .padding(12)
        .frame(width: 350)
    }

    /// Fork: a new version here, as the conversation is now. Fork to new card: a new card, and this one stays as it is.
    private var forkButtons: some View {
        let canFork = agent.canBranchAtEnd
        let canCopy = !agent.isSubagent && agent.record.plannedPrompt == nil
        return HStack(alignment: .top, spacing: 8) {
            forkButton(symbol: "arrow.triangle.branch", title: "Fork", caption: "New version here",
                       enabled: canFork, help: canFork ? "A new version of this conversation to take another way. The current one stays in the list and keeps running."
                                                        : "Forking needs a running agent and at least one reply.") { model.branchAtEnd(agent) }
            forkButton(symbol: "rectangle.on.rectangle", title: "Fork to new card", caption: "Card stays as it is",
                       enabled: canCopy, help: "A new card with a copy of this conversation.") { close(); model.fork(agent) }
            if agent.isRewinding || agent.isReplaying { ProgressView().controlSize(.small) }
        }
    }

    private func forkButton(symbol: String, title: String, caption: String, enabled: Bool, help: String,
                            _ action: @escaping () -> Void) -> some View
    {
        Button(action: action) {
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: symbol).font(Typo.ui(size: 11, weight: .semibold))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(Typo.ui(size: 11.5, weight: .semibold))
                    Text(caption).font(Typo.ui(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.line))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .help(help)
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

/// One version in the outline, on one line: a mark, its name, and on the right what it is doing (or its turns and age
/// when it is quiet). What it is waiting for or working on is the tooltip. Click the line to show it; the ⋯ renames or
/// hides it.
private struct VersionRowView: View {
    let agent: AgentSession
    let row: VersionRow
    @Binding var editing: String?
    @Binding var draft: String
    @Binding var note: String?
    @Binding var actionsFor: String?
    @Environment(AppModel.self) private var model
    @ViewState private var hovering = false

    var body: some View {
        let v = row.version
        let label = agent.record.displayLabel(v)
        let activity = model.store.activity(of: v.id, in: agent)
        let blocked = row.isCurrent ? nil : agent.switchBlockedReason(v.id)
        HStack(spacing: 8) {
            mark(v, activity)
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
                if actionsFor == v.id {
                    actions(v)
                } else {
                    // The ⋯ is a plain button that stays in the row (only its look follows the pointer). It used to be a
                    // menu, which closed as soon as it opened: the pointer leaves the row for the menu, and the click also
                    // reached the row's own.
                    ZStack(alignment: .trailing) {
                        right(v, activity).opacity(hovering ? 0 : 1)
                        Button { actionsFor = v.id } label: { Icon("ellipsis", size: .small).contentShape(Rectangle()) }
                            .buttonStyle(.plain)
                            .opacity(hovering ? 1 : 0)
                            .help("Rename or hide this version")
                    }
                }
            }
        }
        .padding(.leading, 6 + CGFloat(row.depth) * 14).padding(.trailing, 6).padding(.vertical, 4)
        .background(row.isCurrent ? Palette.accentSoft : (hovering && blocked == nil ? Color.primary.opacity(0.05) : .clear),
                    in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture {
            guard editing == nil, actionsFor == nil, !row.isCurrent else { return }
            if let blocked { note = blocked } else { note = nil; model.switchVersion(agent, id: v.id) }
        }
        .contextMenu { menuItems(v) }
        .help(help(v, activity: activity, blocked: blocked))
    }

    @ViewBuilder private func mark(_ v: AgentVersion, _ a: VersionActivity?) -> some View {
        Group {
            switch a {
            case .working: ProgressView().controlSize(.mini).frame(width: 9, height: 9)
            case .needsYou: Circle().fill(Palette.need).frame(width: 7, height: 7).background(Circle().fill(Palette.need.opacity(0.22)).frame(width: 13, height: 13))
            case .finished: Circle().fill(Palette.done).frame(width: 7, height: 7)
            case .error: Circle().fill(Palette.error).frame(width: 7, height: 7)
            default:
                Circle().fill(row.isCurrent ? Color.accentColor : (v.isGone ? Color.clear : Color.secondary.opacity(0.45)))
                    .overlay(Circle().strokeBorder(v.isGone ? Color.secondary.opacity(0.4) : .clear, lineWidth: 1))
                    .frame(width: 7, height: 7)
            }
        }
        .frame(width: 13, height: 13)
    }

    /// The state word in color, else turns and age (the live version says "live").
    @ViewBuilder private func right(_ v: AgentVersion, _ a: VersionActivity?) -> some View {
        if let a, a.word() != nil {
            Ticking(interval: 10) { now in
                Text((row.isCurrent ? "live · " : "") + (a.word(now: now) ?? ""))
                    .font(Typo.ui(size: 11, weight: .semibold)).foregroundStyle(color(a)).lineLimit(1)
            }
        } else {
            Text(meta(v)).font(Typo.ui(size: 11)).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private func color(_ a: VersionActivity) -> Color {
        switch a {
        case .working: return Palette.work
        case .needsYou: return Palette.need
        case .finished: return Palette.done
        case .error: return Palette.error
        case .idle: return .secondary
        }
    }

    private func meta(_ v: AgentVersion) -> String {
        if v.isGone { return "log gone" }
        let turns = row.isCurrent ? agent.entries.filter { $0.kind == .user }.count : v.turns
        let n = turns.map { "\($0) \($0 == 1 ? "turn" : "turns")" }
        if row.isCurrent { return (["live"] + [n].compactMap { $0 }).joined(separator: " · ") }
        return ([n, Format.ago(v.lastActiveAt)].compactMap { $0 }).joined(separator: " · ")
    }

    private func help(_ v: AgentVersion, activity: VersionActivity?, blocked: String?) -> String {
        if row.isCurrent { return "This is the version on screen" }
        if let blocked { return blocked }
        var lines: [String] = []
        if let a = activity {
            if let d = a.detail { lines.append(d) }
            if a.isWorking, let s = model.store.versionSessions[agent.id]?[v.id] { lines.append(s.activityLine) }
        }
        lines.append(kindText(v.kind))
        lines.append(activity?.needsYou == true ? "Click to switch and answer." : "Click to show it.")
        return lines.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private func kindText(_ k: AgentVersion.Kind) -> String {
        switch k {
        case .original: return "The conversation before the first change."
        case .rewind: return "Made by going back to an earlier reply."
        case .edit: return "Made by editing an earlier message."
        case .fork: return "Made by forking the conversation."
        case .summary: return "Made by summarizing from a message."
        case .compaction: return "The history from before a compaction."
        }
    }

    /// Rename and Hide, in the row where the ⋯ was.
    private func actions(_ v: AgentVersion) -> some View {
        HStack(spacing: 10) {
            Button("Rename") { draft = agent.record.displayLabel(v); editing = v.id; actionsFor = nil }
            if !row.isCurrent { Button("Hide") { agent.archiveVersion(v.id); actionsFor = nil } }
            Button { actionsFor = nil } label: { Icon("xmark", size: .small).contentShape(Rectangle()) }
                .buttonStyle(.plain)
        }
        .buttonStyle(.dashyBorderless)
        .controlSize(.small)
        .font(Typo.ui(size: 11.5))
    }

    @ViewBuilder private func menuItems(_ v: AgentVersion) -> some View {
        Button("Rename…") { draft = agent.record.displayLabel(v); editing = v.id }
        if !row.isCurrent {
            Button("Hide from List") { agent.archiveVersion(v.id) }
        }
    }
}

/// On an Overview card: what the card's other versions are doing, when it matters: the one that needs you (click to go
/// to it), how many are working, or that one finished.
struct VersionsCardChip: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model

    var body: some View {
        let others = model.store.detachedSessions(of: agent.id)
        if !others.isEmpty {
            if let n = others.first(where: { $0.activity.needsYou }), let v = n.ownVersion {
                Button {
                    model.select(agent.id)
                    model.switchVersion(agent, id: v.id)
                } label: {
                    chip("\(agent.cardRecord.displayLabel(v)) needs you", fg: Palette.need, bg: Palette.needBackground)
                }
                .buttonStyle(.plain)
                .help("A version of this agent is waiting for you. Click to switch to it.")
            } else if case let working = others.filter({ $0.activity.isWorking }).count, working > 0 {
                chip("\(working) \(working == 1 ? "version" : "versions") working", fg: Palette.work, bg: Palette.work.opacity(0.12))
            } else if others.contains(where: { $0.activity.isFinished }) {
                chip("a version finished", fg: Palette.done, bg: Palette.done.opacity(0.12))
            }
        }
    }

    private func chip(_ text: String, fg: Color, bg: Color) -> some View {
        Text(text).font(Typo.ui(size: 10.5, weight: .semibold)).foregroundStyle(fg)
            .padding(.horizontal, 7).background(bg, in: Capsule()).lineLimit(1)
    }
}

/// A strip under the pane header when another version of the card is waiting for you, so a prompt that only shows once
/// you switch to that version can't sit unnoticed.
struct VersionNudge: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model

    var body: some View {
        if let s = model.store.detachedSessions(of: agent.id).first(where: { $0.activity.needsYou }), let v = s.ownVersion {
            HStack(spacing: 8) {
                Circle().fill(Palette.need).frame(width: 7, height: 7)
                Text("\(agent.cardRecord.displayLabel(v)) needs you").font(Typo.ui(size: 11.5)).lineLimit(1)
                Spacer(minLength: 6)
                Button { model.switchVersion(agent, id: v.id) } label: {
                    Text("Switch ›").font(Typo.ui(size: 11.5, weight: .semibold)).foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14).padding(.vertical, 5)
            .background(Palette.needBackground)
            .help(s.activity.detail ?? "Another version of this agent is waiting for you.")
        }
    }
}
