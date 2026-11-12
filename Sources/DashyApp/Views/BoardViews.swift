import AppKit
import DashyCore
import SwiftUI

/// The tint of an entry's kind: decisions and alerts ask for more attention than a briefing.
private func boardTone(_ kind: String) -> Color {
    switch kind {
    case "alert": return Palette.error
    case "decision": return Palette.need
    case "result": return Palette.work
    default: return Color.accentColor
    }
}

/// "Today", "Yesterday" or the date, for the list's group headings.
private func dayLabel(_ d: Date) -> String {
    let cal = Calendar.current
    if cal.isDateInToday(d) { return "Today" }
    if cal.isDateInYesterday(d) { return "Yesterday" }
    return d.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
}

/// The Board tab's list: entries from background agents, newest activity first, grouped by day.
struct BoardList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let entries = model.boardVisible
        let groups = Dictionary(grouping: entries) { Calendar.current.startOfDay(for: $0.lastActivity) }
        VStack(alignment: .leading, spacing: 0) {
            ForEach(groups.keys.sorted(by: >), id: \.self) { day in
                SectionHeader(dayLabel(day)).padding(.top, 6).padding(.bottom, 6)
                VStack(spacing: 0) {
                    let rows = groups[day] ?? []
                    ForEach(rows) { e in
                        BoardRow(entry: e, selected: model.selectedBoardId == e.id)
                            .onTapGesture { model.selectedBoardId = e.id }
                        if e.id != rows.last?.id { Rectangle().fill(Palette.line).frame(height: 1) }
                    }
                }
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.line))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .padding(.bottom, 8)
            }
        }
        .padding(.bottom, 20)
        .overlay {
            if entries.isEmpty {
                Text(model.store.board.isEmpty ? "Nothing posted yet. Background and scheduled agents post here with board_post."
                                               : "Nothing matches these filters")
                    .foregroundStyle(.secondary).padding(.top, 60)
            }
        }
    }
}

private struct BoardRow: View {
    let entry: BoardEntry
    var selected: Bool
    @Environment(AppModel.self) private var model
    @ViewState private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Circle().fill(entry.unread && !entry.done ? Color.accentColor : .clear).frame(width: 8, height: 8).padding(.top, 5)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title).font(Typo.ui(size: 13, weight: entry.unread && !entry.done ? .semibold : .regular)).lineLimit(1)
                    .foregroundStyle(entry.done ? .secondary : .primary)
                Text(entry.summary).font(Typo.ui(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                HStack(spacing: 6) {
                    BoardChip(text: entry.agentTitle.components(separatedBy: " · ").first ?? entry.agentTitle, color: .secondary)
                    if entry.kind == "decision" || entry.kind == "alert" { BoardChip(text: entry.kind == "alert" ? "alert" : "needs a decision", color: boardTone(entry.kind)) }
                    if !entry.replies.isEmpty { BoardChip(text: entry.replies.count == 1 ? "1 reply" : "\(entry.replies.count) replies", color: Palette.need) }
                    if entry.done { BoardChip(text: "done", color: Palette.work) }
                }
                .padding(.top, 1)
            }
            Spacer(minLength: 6)
            Text(Format.ago(entry.lastActivity)).font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? Color.accentColor.opacity(0.1) : .clear)
        .overlay(alignment: .topTrailing) { if hovering { hoverActions } }
        .onHover { hovering = $0 }
        .contentShape(Rectangle())
    }

    /// Done and read toggles, shown over the age while the pointer is on the row.
    private var hoverActions: some View {
        let isUnread = entry.unread && !entry.done
        return HStack(spacing: 2) {
            Button { model.store.markBoard(entry.id, unread: false, done: !entry.done) } label: {
                Image(systemName: entry.done ? "arrow.uturn.backward" : "checkmark").frame(width: 22, height: 22)
            }
            .foregroundStyle(entry.done ? Color.secondary : Palette.work)
            .help(entry.done ? "Reopen" : "Mark done")
            Button { model.store.markBoard(entry.id, unread: !entry.unread) } label: {
                Image(systemName: isUnread ? "circle.fill" : "circle").frame(width: 22, height: 22)
            }
            .foregroundStyle(isUnread ? Color.accentColor : Color.secondary)
            .help(isUnread ? "Mark read" : "Mark unread")
        }
        .buttonStyle(.dashyBorderless).controlSize(.small)
        .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 4)
        .background(LinearGradient(colors: [.clear, Palette.card], startPoint: .leading, endPoint: UnitPoint(x: 0.25, y: 0.5)))
    }
}

struct BoardChip: View {
    let text: String
    var color: Color

    var body: some View {
        Text(text).font(Typo.ui(size: 10.5, weight: .semibold)).lineLimit(1)
            .padding(.horizontal, 7).padding(.vertical, 1)
            .foregroundStyle(color)
            .background(color.opacity(0.12), in: Capsule())
    }
}

/// One entry in the right pane: the post, its buttons, the thread and a reply box. A reply wakes the agent
/// that posted (bringing it back from the archive if needed).
struct BoardReaderPane: View {
    let entryId: UUID
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @ViewState private var draft = ""
    @FocusState private var replyFocused: Bool

    private var entry: BoardEntry? { model.store.board.first { $0.id == entryId } }

    var body: some View {
        if let e = entry {
            VStack(spacing: 0) {
                header(e)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        CheckableMarkdown(text: e.body) { model.store.toggleBoardLine(e.id, line: $0) }.textSelection(.enabled)
                        if !e.links.isEmpty { links(e) }
                        if !e.buttons.isEmpty { buttons(e) }
                        if !e.replies.isEmpty || waiting(e) { thread(e) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20).padding(.vertical, 14)
                }
                composer(e)
            }
            // Reading it, including a reply that arrives while it's open, clears the dot.
            .task(id: e.replies.count) { model.store.markBoard(e.id, unread: false) }
        } else {
            Text("Select an entry").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The agent that posted, if it is still around.
    private func poster(_ e: BoardEntry) -> (session: AgentSession?, archived: Bool) {
        (model.store.agent(e.agentId), model.store.archived.contains { $0.id == e.agentId })
    }

    private func waiting(_ e: BoardEntry) -> Bool { e.replies.last?.isUser == true && poster(e).session != nil }

    private func header(_ e: BoardEntry) -> some View {
        let p = poster(e)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle().fill(boardTone(e.kind)).frame(width: 9, height: 9)
                Text(e.title).font(Typo.ui(size: 14, weight: .semibold)).lineLimit(2)
                Spacer()
                Button { openWindow(id: "board", value: e.id) } label: { Image(systemName: "arrow.up.forward.app") }
                    .buttonStyle(.dashyBorderless).help("Pop out the content")
            }
            Text("\(e.agentTitle) · posted \(Format.agoPhrase(e.createdAt))\(p.session == nil ? (p.archived ? " · agent archived" : " · agent gone") : "")")
                .font(Typo.ui(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
            HStack(spacing: 6) {
                Button(e.done ? "Reopen" : "Done") { model.store.markBoard(e.id, unread: false, done: !e.done) }
                    .buttonStyle(e.done ? .dashy : .dashyProminent).controlSize(.small)
                if let s = p.session {
                    Button("Open chat") { model.overviewMode = .agents; model.focus(s) }.buttonStyle(.dashy).controlSize(.small)
                } else if p.archived {
                    Button("Restore chat") {
                        model.store.unarchive(e.agentId)
                        if let s = model.store.agent(e.agentId) { model.overviewMode = .agents; model.focus(s) }
                    }.buttonStyle(.dashy).controlSize(.small)
                }
                Button("Fork") { model.store.startFollowUp(e, text: nil); model.overviewMode = .agents }
                    .buttonStyle(.dashy).controlSize(.small)
                    .help("Start a new agent with this entry and its thread as context")
                Button("Mark unread") { model.store.markBoard(e.id, unread: true) }.buttonStyle(.dashyBorderless).controlSize(.small)
                Spacer()
                Button("Delete") { model.store.removeBoard(e.id); model.selectedBoardId = model.boardVisible.first?.id }
                    .buttonStyle(.dashyBorderless).controlSize(.small).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
    }

    private func links(_ e: BoardEntry) -> some View {
        FlowRow(spacing: 6) {
            ForEach(e.links, id: \.self) { l in
                Button { if let u = URL(string: l) { NSWorkspace.shared.open(u) } } label: {
                    Text(l.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: ""))
                        .font(Typo.mono(size: 11)).lineLimit(1)
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .foregroundStyle(Color.accentColor).background(Palette.accentSoft, in: Capsule())
                }.buttonStyle(.plain)
            }
        }
    }

    private func buttons(_ e: BoardEntry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                ForEach(Array(e.buttons.enumerated()), id: \.offset) { i, b in
                    Button(b.label) { send(b.text, e) }.buttonStyle(i == 0 ? .dashyProminent : .dashy).controlSize(.small)
                }
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.needBackground, in: RoundedRectangle(cornerRadius: 10))
    }

    private func thread(_ e: BoardEntry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader("Thread", trailing: "\(e.replies.count)")
            ForEach(e.replies) { r in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(r.isUser ? "You" : (r.agentTitle ?? "Agent")).font(Typo.ui(size: 11, weight: .semibold)).foregroundStyle(.secondary).lineLimit(1)
                        Text(r.date.formatted(date: .omitted, time: .shortened)).font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
                    }
                    MarkdownText(text: r.text).textSelection(.enabled)
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(r.isUser ? Palette.accentSoft : Palette.subtle, in: RoundedRectangle(cornerRadius: 10))
            }
            if waiting(e) {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("\(e.agentTitle.components(separatedBy: " · ").first ?? e.agentTitle) is answering…").font(Typo.ui(size: 11.5)).foregroundStyle(Palette.need)
                }
            }
        }
    }

    private func composer(_ e: BoardEntry) -> some View {
        let p = poster(e)
        return VStack(alignment: .leading, spacing: 6) {
            TextField("", text: $draft, prompt: Text(p.session == nil && !p.archived ? "Reply (starts a new agent from this entry)…" : "Reply to the agent\(p.archived ? ", it wakes from the archive" : "")…"), axis: .vertical)
                .textFieldStyle(.plain).font(Typo.ui(size: 13)).lineLimit(1...6)
                .focused($replyFocused)
                .onSubmit { send(draft, e) }
            HStack {
                Text("↩ send").font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
                Spacer()
                Button("Send") { send(draft, e) }.buttonStyle(.dashyProminent).controlSize(.small)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(10)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line))
        .padding(.horizontal, 14).padding(.bottom, 12).padding(.top, 4)
    }

    private func send(_ text: String, _ e: BoardEntry) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        if let err = model.store.replyToBoard(e.id, text: t) { model.store.lastError = err } else {
            draft = ""
            if poster(e).session == nil, !poster(e).archived { model.overviewMode = .agents }
        }
    }
}

/// Just an entry's content in a window of its own (title and body, checklists tickable), with a keep-on-top
/// toggle and a button that shows the entry in the Board tab of the main window. Reading it clears the unread dot.
struct BoardWindow: View {
    let entryId: UUID?
    @Environment(AppModel.self) private var model
    @ViewState private var onTop = false

    var body: some View {
        Group {
            if let entryId, let e = model.store.board.first(where: { $0.id == entryId }) {
                VStack(spacing: 0) {
                    ScrollView {
                        CheckableMarkdown(text: e.body) { model.store.toggleBoardLine(e.id, line: $0) }
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                    }
                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        Button {
                            model.showTab(.board)
                            model.selectedBoardId = e.id
                            model.openMainWindow?()
                            NSApp.activate(ignoringOtherApps: true)
                        } label: {
                            Image(systemName: "arrow.down.right.and.arrow.up.left").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.dashyBorderless).help("Open in Board")
                        Button { onTop.toggle() } label: {
                            Image(systemName: onTop ? "pin.fill" : "pin")
                                .foregroundStyle(onTop ? Color.accentColor : Color.secondary)
                        }
                        .buttonStyle(.dashyBorderless).help(onTop ? "Stop keeping on top" : "Keep on top")
                    }
                    .padding(.horizontal, 10).frame(height: 26)
                    .background(Palette.subtle.opacity(0.35))
                    .overlay(alignment: .top) { Rectangle().fill(Palette.line).frame(height: 1) }
                }
                .background(Color(nsColor: .textBackgroundColor))
                .navigationTitle(e.title)
                .background(WindowLevelSetter(onTop: onTop))
                .task(id: e.id) { model.store.markBoard(e.id, unread: false) }
            } else {
                Text("This entry is gone").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 400, minHeight: 360)
    }
}
