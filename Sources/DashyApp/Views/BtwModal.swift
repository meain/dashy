import AppKit
import DashyCore
import SwiftUI

/// The /btw side chat: a card centered over the agent's pane. Questions go to a throwaway fork, so
/// nothing said here reaches the agent unless "Send to agent" is pressed. Earlier chats are listed under
/// "Past" and open in the same card; asking a follow-up in one continues it.
struct BtwOverlay: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model

    var body: some View {
        if let chat = model.sideChats[agent.id] {
            ZStack {
                Color.black.opacity(0.08)
                    .contentShape(Rectangle())
                    .onTapGesture { model.closeSideChat(agent.id) }
                BtwCard(agent: agent, chat: chat).id(chat.id)
                    .padding(24)
            }
            .transition(.opacity)
        }
    }
}

private struct BtwCard: View {
    let agent: AgentSession
    let chat: SideChat
    @Environment(AppModel.self) private var model
    @ViewState private var text = ""
    @ViewState private var height: CGFloat = 22
    @ViewState private var pastOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            thread
            Divider()
            input
        }
        .frame(maxWidth: 680, maxHeight: 600)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.line, lineWidth: 1))
    }

    private var past: [SideChatRecord] {
        (agent.record.sideChats ?? []).sorted { $0.updatedAt > $1.updatedAt }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("btw").font(Typo.ui(size: 12.5, weight: .semibold))
            Text("side question to \(agent.title)").font(Typo.ui(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            if !past.isEmpty {
                Button { pastOpen.toggle() } label: {
                    HStack(spacing: 4) {
                        Text("Past (\(past.count))")
                        Image(systemName: "chevron.down").font(Typo.ui(size: 8, weight: .semibold))
                    }
                }
                .buttonStyle(.dashyBorderless).font(Typo.ui(size: 11.5))
                .popover(isPresented: $pastOpen, arrowEdge: .bottom) {
                    PastChats(agent: agent, current: chat.id, close: { pastOpen = false })
                }
            }
            IconButton("doc.on.doc", help: "Copy the thread") { copy() }
                .disabled(chat.transcript.isEmpty)
            Button("Send to agent") { sendToAgent() }
                .buttonStyle(.dashyBorderless).font(Typo.ui(size: 11.5))
                .disabled(chat.transcript.isEmpty)
            Kbd("esc")
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
    }

    private var thread: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if agent.isWorking {
                        Text("The agent is still working. Answers come from its last saved context, so the newest steps may be missing.")
                            .font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
                    }
                    if chat.turns.isEmpty {
                        Text("Ask anything about the conversation so far. It can use tools the way this agent can.")
                            .font(Typo.ui(size: 12)).foregroundStyle(.secondary)
                    }
                    ForEach(chat.turns) { t in turn(t).id(t.id) }
                    if chat.isForking {
                        Text("Forking the conversation…").font(Typo.ui(size: 12)).foregroundStyle(.secondary)
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 120)
            .onAppear { proxy.scrollTo("end") }
            .onChange(of: chat.turns.last?.answer) { _, _ in proxy.scrollTo("end") }
            .onChange(of: chat.turns.last?.tools.count) { _, _ in proxy.scrollTo("end") }
            .onChange(of: chat.turns.count) { _, _ in proxy.scrollTo("end") }
        }
    }

    private func turn(_ t: SideChat.Turn) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 0) {
                Spacer(minLength: 60)
                Text(t.question)
                    .font(Typo.ui(size: 12.5)).textSelection(.enabled)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Palette.accentSoft, in: RoundedRectangle(cornerRadius: 10))
            }
            // An approval sits in the row of the tool it is about, so the question and its answer stay together.
            let ask = t.id == chat.turns.last?.id ? chat.pendingAsk : nil
            ForEach(t.tools) { tool in
                if let ask, ask.toolCall.toolCallId == tool.id {
                    SideAskRow(chat: chat, ask: ask, cwd: agent.record.cwd)
                } else {
                    SideToolRow(tool: tool, cwd: agent.record.cwd)
                }
            }
            if let ask, !t.tools.contains(where: { $0.id == ask.toolCall.toolCallId }) {
                SideAskRow(chat: chat, ask: ask, cwd: agent.record.cwd)
            }
            if t.answer.isEmpty && !t.finished && !chat.isForking {
                Text(t.tools.isEmpty ? "Thinking…" : "Working…").font(Typo.ui(size: 12)).foregroundStyle(.secondary)
            } else if !t.answer.isEmpty {
                MarkdownText(text: t.answer).textSelection(.enabled)
            }
            if let e = t.error {
                Text(e).font(Typo.ui(size: 11.5)).foregroundStyle(Palette.error)
            }
            Text(t.askedAt, style: .time).font(Typo.ui(size: 10.5)).foregroundStyle(.tertiary)
        }
    }

    private var input: some View {
        VStack(alignment: .leading, spacing: 4) {
            ComposerTextView(text: $text, height: $height,
                             placeholder: placeholder,
                             focusToken: model.composerFocusToken,
                             onSubmit: { _ in submit() },
                             onEscape: {
                                 if chat.isAnswering, text.isEmpty { chat.cancel(); return true }
                                 model.closeSideChat(agent.id)
                                 return true
                             },
                             autofocus: true)
                .frame(height: min(110 * FontSettings.shared.scale, max(22 * FontSettings.shared.scale, height)))
            if chat.turns.count >= SideChat.maxTurns {
                Text("Thread limit reached. Open a new side chat from Past.")
                    .font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private var placeholder: String {
        if chat.isAnswering { return "Answering… (esc stops it)" }
        return chat.turns.isEmpty ? "Ask a side question…" : "Ask a follow-up…"
    }

    private func submit() {
        guard chat.canAsk else { return }
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        text = ""
        Task { await chat.ask(q) }
    }

    private func copy() {
        let t = chat.transcript
        guard !t.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(t, forType: .string)
    }

    private func sendToAgent() {
        let t = chat.transcript
        guard !t.isEmpty else { return }
        model.store.send("Side question thread (asked separately, for your information):\n\n\(t)", to: agent)
        model.closeSideChat(agent.id)
    }
}

/// A tool call that waits for approval: its row, tinted, with the command and the permission options under it.
private struct SideAskRow: View {
    let chat: SideChat
    let ask: RequestPermissionRequest
    let cwd: String

    private var command: String? { ask.toolCall.rawInput?["command"]?.stringValue }
    private var options: [PermissionOption] {
        let rank: [PermissionOption.Kind: Int] = [.allowOnce: 0, .allowAlways: 1, .rejectOnce: 2, .rejectAlways: 3]
        return ask.options.sorted { (rank[$0.kind] ?? 9) < (rank[$1.kind] ?? 9) }
    }

    /// The same short words as a compact permission card on an agent.
    private func label(_ o: PermissionOption) -> String {
        switch o.kind {
        case .allowOnce: return "Allow"
        case .allowAlways: return "Always"
        case .rejectOnce: return "Deny"
        case .rejectAlways: return "Never"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                StateDot(state: .needsYou)
                Text(command != nil ? "Run" : (ask.toolCall.title ?? "Tool")).font(Typo.ui(size: 12, weight: .semibold))
                if let command {
                    Text(command).font(Typo.ui(size: 11.5, design: .monospaced)).lineLimit(3).textSelection(.enabled)
                } else if let p = ask.toolCall.locations?.first?.path {
                    Text(Format.relative(p, to: cwd)).font(Typo.ui(size: 11.5, design: .monospaced)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                ForEach(options) { o in
                    Button { chat.answerAsk(optionId: o.optionId) } label: { Text(label(o)) }
                        .help(o.name)
                        // The same chords as a permission card on an agent: ⇧⌘↩ allows once, ⇧⌘⌫ denies once.
                        .modifier(PermissionShortcut(kind: o.kind, enabled: o.kind == .allowOnce || o.kind == .rejectOnce))
                        .buttonStyle(DashyButtonStyle(o.kind == .allowOnce ? .prominent : .standard))
                        .controlSize(.small)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 7)
        .background(Palette.needBackground, in: RoundedRectangle(cornerRadius: 7))
    }
}

/// One tool call of a side chat: a compact row. Refused ones (anything that would change something) are red.
private struct SideToolRow: View {
    let tool: SideChat.Tool
    let cwd: String

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: icon).frame(width: 14).foregroundStyle(refused || failed ? Palette.error : Color.secondary)
            Text(verb).foregroundStyle(.primary)
            Text(subject).font(Typo.ui(size: 11.5, design: .monospaced)).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 6)
            if refused {
                Text("not run").font(Typo.ui(size: 11)).foregroundStyle(Palette.error)
            } else if failed {
                Text("failed").font(Typo.ui(size: 11)).foregroundStyle(Palette.error)
            } else if tool.status == .pending || tool.status == .inProgress {
                ProgressView().controlSize(.mini)
            }
        }
        .font(Typo.ui(size: 12))
        .padding(.horizontal, 9).padding(.vertical, 4)
        .background(Palette.subtle.opacity(0.5), in: RoundedRectangle(cornerRadius: 7))
    }

    private var refused: Bool { tool.refused }
    private var failed: Bool { tool.status == .failed }

    private var icon: String {
        switch tool.kind {
        case .read: return "doc.text.magnifyingglass"
        case .edit: return "pencil"
        case .delete: return "trash"
        case .search: return "magnifyingglass"
        case .execute: return "terminal"
        case .fetch: return "globe"
        default: return "wrench.and.screwdriver"
        }
    }

    private var verb: String {
        switch tool.kind {
        case .read: return "Read"
        case .edit: return tool.name ?? "Edit"
        case .execute: return "Run"
        case .search: return "Search"
        case .fetch: return "Fetch"
        default: return tool.name ?? "Tool"
        }
    }

    private var subject: String {
        tool.subject.hasPrefix("/") ? Format.relative(tool.subject, to: cwd) : tool.subject
    }
}

/// The popover behind "Past": earlier side chats of this agent, newest first. Picking one opens it in the card.
struct PastChats: View {
    let agent: AgentSession
    let current: UUID
    let close: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        let list = (agent.record.sideChats ?? []).sorted { $0.updatedAt > $1.updatedAt }
        VStack(alignment: .leading, spacing: 2) {
            Button {
                model.openSideChat(agent)
                close()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus").frame(width: 14)
                    Text("New side chat")
                    Spacer(minLength: 0)
                }
                .font(Typo.ui(size: 12)).padding(.horizontal, 8).padding(.vertical, 5).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Divider().padding(.vertical, 3)
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(list) { r in
                        PastRow(record: r, selected: r.id == current,
                                open: { model.openSideChat(agent, resuming: r); close() },
                                delete: { model.store.deleteSideChat(r.id, for: agent) })
                    }
                }
            }
            .frame(maxHeight: 320)
        }
        .padding(8).frame(width: 340)
    }
}

struct PastRow: View {
    let record: SideChatRecord
    let selected: Bool
    let open: () -> Void
    let delete: () -> Void
    @ViewState private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Button(action: open) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(record.title).font(Typo.ui(size: 12, weight: selected ? .semibold : .regular)).lineLimit(1)
                    Text("\(record.updatedAt.formatted(.relative(presentation: .named))) · \(record.turns.count) question\(record.turns.count == 1 ? "" : "s")")
                        .font(Typo.ui(size: 10.5)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if hovering { IconButton("trash", help: "Delete this chat", action: delete) }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(selected ? Palette.accentSoft : Color.primary.opacity(hovering ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 6))
        .onHover { hovering = $0 }
    }
}
