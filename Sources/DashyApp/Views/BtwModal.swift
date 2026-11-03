import AppKit
import DashyCore
import SwiftUI

/// The /btw side chat: a card centered over the agent's pane. Questions go to a throwaway fork, so
/// nothing said here reaches the agent unless "Send to agent" is pressed.
struct BtwOverlay: View {
    let agent: AgentSession
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.sideChats[agent.id] != nil || model.sideChatOpening[agent.id] != nil {
            ZStack {
                Color.black.opacity(0.18)
                    .contentShape(Rectangle())
                    .onTapGesture { model.closeSideChat(agent.id) }
                BtwCard(agent: agent, chat: model.sideChats[agent.id], opening: model.sideChatOpening[agent.id])
                    .padding(24)
            }
            .transition(.opacity)
        }
    }
}

private struct BtwCard: View {
    let agent: AgentSession
    let chat: SideChat?
    let opening: String?
    @Environment(AppModel.self) private var model
    @ViewState private var text = ""
    @ViewState private var height: CGFloat = 22

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            thread
            Divider()
            input
        }
        .frame(maxWidth: 620, maxHeight: 520)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.line, lineWidth: 1))
        .shadow(color: .black.opacity(0.25), radius: 18, y: 6)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("btw").font(Typo.ui(size: 12.5, weight: .semibold))
            Text("side question to \(agent.title)").font(Typo.ui(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            Button { copy() } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.dashyBorderless).help("Copy the thread")
                .disabled(chat?.transcript.isEmpty ?? true)
            Button("Send to agent") { sendToAgent() }
                .buttonStyle(.dashyBorderless).font(Typo.ui(size: 11.5))
                .disabled(chat?.transcript.isEmpty ?? true)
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
                    if let chat {
                        ForEach(chat.turns) { t in turn(t).id(t.id) }
                    } else if let opening {
                        if !opening.isEmpty { question(opening) }
                        Text("Forking the conversation…").font(Typo.ui(size: 12)).foregroundStyle(.secondary)
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 120)
            .onChange(of: chat?.turns.last?.answer) { _, _ in proxy.scrollTo("end") }
            .onChange(of: chat?.turns.count) { _, _ in proxy.scrollTo("end") }
        }
    }

    private func question(_ q: String) -> some View {
        Text(q).font(Typo.ui(size: 12.5, weight: .semibold)).textSelection(.enabled)
    }

    private func turn(_ t: SideChat.Turn) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            question(t.question)
            if t.answer.isEmpty && !t.finished {
                Text("Thinking…").font(Typo.ui(size: 12)).foregroundStyle(.secondary)
            } else {
                MarkdownText(text: t.answer).textSelection(.enabled)
            }
            if let e = t.error {
                Text(e).font(Typo.ui(size: 11.5)).foregroundStyle(Palette.error)
            }
        }
    }

    private var input: some View {
        VStack(alignment: .leading, spacing: 4) {
            ComposerTextView(text: $text, height: $height,
                             placeholder: placeholder,
                             focusToken: model.composerFocusToken,
                             onSubmit: { _ in submit() },
                             onEscape: {
                                 if let chat, chat.isAnswering, text.isEmpty { chat.cancel(); return true }
                                 model.closeSideChat(agent.id)
                                 return true
                             },
                             autofocus: true)
                .frame(height: min(110 * FontSettings.shared.scale, max(22 * FontSettings.shared.scale, height)))
            if let chat, chat.turns.count >= SideChat.maxTurns {
                Text("Thread limit reached. Close this and start a new /btw.")
                    .font(Typo.ui(size: 11)).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private var placeholder: String {
        guard let chat else { return "Ask a follow-up…" }
        if chat.isAnswering { return "Answering… (esc stops it)" }
        return chat.turns.isEmpty ? "Ask a side question…" : "Ask a follow-up…"
    }

    private func submit() {
        guard let chat, chat.canAsk else { return }
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        text = ""
        Task { await chat.ask(q) }
    }

    private func copy() {
        guard let t = chat?.transcript, !t.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(t, forType: .string)
    }

    private func sendToAgent() {
        guard let t = chat?.transcript, !t.isEmpty else { return }
        model.store.send("Side question thread (asked separately, for your information):\n\n\(t)", to: agent)
        model.closeSideChat(agent.id)
    }
}
