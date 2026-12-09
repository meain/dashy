import SwiftUI
import DashyCore

/// Chat cards for what Dashy itself sends: a review prompt (one card per comment, with a way back to it) and
/// messages between agents. Text that doesn't parse keeps the plain bubble.
@MainActor
enum ChatCardLookup {
    /// The agent whose id starts with `prefix` (the 8 characters agents quote to each other).
    static func agent(_ prefix: String, in model: AppModel) -> AgentSession? {
        let p = prefix.lowercased()
        guard p.count >= 4 else { return nil }
        return model.store.agents.first { $0.id.uuidString.lowercased().hasPrefix(p) }
    }

    /// Show an agent in Overview, the way a click on its card does.
    static func open(_ a: AgentSession, in model: AppModel) {
        model.reveal(a)
        model.select(a.id)
    }
}

struct SentReviewCard: View {
    let agent: AgentSession
    let comments: [SentComment]
    @Environment(AppModel.self) private var model

    private func open(_ c: SentComment) {
        let base = c.repo.flatMap { $0.hasPrefix("/") ? $0 : nil } ?? agent.record.cwd
        let root = VCSDetector.root(of: base)?.root ?? base
        model.store.onOpenCode?(agent, root, c.path, c.startLine, c.endLine)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "text.bubble").font(Typo.ui(size: 11)).foregroundStyle(.secondary)
                Text("You sent a review").font(Typo.ui(size: 12, weight: .semibold))
                Text("\(comments.count) comment\(comments.count == 1 ? "" : "s")").font(Typo.ui(size: 12)).foregroundStyle(.secondary)
            }
            ForEach(Array(comments.enumerated()), id: \.offset) { _, c in
                SentCommentCard(c: c, open: { open(c) })
            }
        }
    }
}

/// One comment of a sent review. A follow-up leads with the new message; the thread before it folds away.
private struct SentCommentCard: View {
    let c: SentComment
    let open: () -> Void
    @ViewState private var showEarlier = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Button(action: open) {
                    Text(c.fileLabel).font(Typo.ui(size: 11.5, design: .monospaced)).foregroundStyle(Color.accentColor)
                        .lineLimit(1).truncationMode(.middle)
                }
                .buttonStyle(.plain)
                .help("Open \(c.path) at \(c.lineLabel)")
                if let r = c.repo { Pill(text: (r as NSString).lastPathComponent).help(r) }
                if let ch = c.commit { Pill(text: ch).help(c.commitSubject ?? ch) }
                if !c.earlier.isEmpty { Pill(text: "follow-up", style: .done) }
                Spacer(minLength: 4)
                Button(action: open) {
                    HStack(spacing: 3) { Text("Open"); Image(systemName: "arrow.up.right") }
                        .font(Typo.ui(size: 11)).foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain).fixedSize()
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Palette.subtle.opacity(0.6))
            if let s = c.selected {
                Text("“\(s)”").font(Typo.ui(size: 11.5)).foregroundStyle(.secondary).lineLimit(2)
                    .padding(.horizontal, 10).padding(.top, 6)
            } else if !c.code.isEmpty {
                Text(c.code.prefix(2).joined(separator: "\n") + (c.code.count > 2 ? "\n…" : ""))
                    .font(Typo.ui(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(3)
                    .padding(.leading, 6)
                    .overlay(alignment: .leading) { Rectangle().fill(Palette.line).frame(width: 2) }
                    .padding(.horizontal, 10).padding(.top, 6)
            }
            if !c.earlier.isEmpty {
                Button { showEarlier.toggle() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: showEarlier ? "chevron.down" : "chevron.right").font(Typo.ui(size: 9))
                        Text("\(c.earlier.count) earlier message\(c.earlier.count == 1 ? "" : "s")").font(Typo.ui(size: 11.5))
                        Spacer()
                    }
                    .foregroundStyle(.secondary).padding(.horizontal, 10).padding(.vertical, 5).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if showEarlier {
                    ForEach(Array(c.earlier.enumerated()), id: \.offset) { _, m in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(m.isYou ? "You" : m.author).font(Typo.ui(size: 11, weight: .semibold))
                                .foregroundStyle(m.isYou ? Color.secondary : Palette.done)
                            MarkdownText(text: m.text).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10).padding(.bottom, 4)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 1) {
                if !c.earlier.isEmpty {
                    Text("You, new").font(Typo.ui(size: 11, weight: .semibold)).foregroundStyle(Color.accentColor)
                }
                MarkdownText(text: c.body)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(c.earlier.isEmpty ? Color.clear : Color.accentColor.opacity(0.07))
        }
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.line))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// A message another agent sent, on the receiving side.
struct AgentMessageCard: View {
    let message: ChatCards.AgentMessage
    @Environment(AppModel.self) private var model

    var body: some View {
        let from = ChatCardLookup.agent(message.fromId, in: model)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "bubble.left.and.bubble.right").font(Typo.ui(size: 11)).foregroundStyle(Palette.done)
                Text(from?.title ?? "Another agent").font(Typo.ui(size: 12, weight: .semibold)).foregroundStyle(Palette.done).lineLimit(1)
                Text("→ you").font(Typo.ui(size: 12)).foregroundStyle(.secondary)
                Pill(text: message.fromId)
                Spacer(minLength: 4)
                if let from {
                    Button { ChatCardLookup.open(from, in: model) } label: {
                        HStack(spacing: 3) { Text("Open"); Image(systemName: "arrow.up.right") }
                            .font(Typo.ui(size: 11)).foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain).fixedSize()
                }
            }
            MarkdownText(text: message.text)
        }
        .padding(.leading, 9)
        .overlay(alignment: .leading) { Rectangle().fill(Palette.done).frame(width: 3) }
    }
}

/// The agent's `send_agent_message` call, on the sending side.
struct AgentSentCard: View {
    let agent: AgentSession
    let tool: ToolCallState
    @Environment(AppModel.self) private var model

    var body: some View {
        let ref = tool.rawInput?["agent"]?.stringValue ?? ""
        let text = tool.rawInput?["text"]?.stringValue ?? ""
        let to = ChatCardLookup.agent(ref, in: model)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "bubble.left.and.bubble.right").font(Typo.ui(size: 11)).foregroundStyle(Palette.work)
                Text("you →").font(Typo.ui(size: 12)).foregroundStyle(.secondary)
                Text(to?.title ?? ref).font(Typo.ui(size: 12, weight: .semibold)).foregroundStyle(Palette.work).lineLimit(1)
                if tool.status == .failed { Pill(text: "failed", style: .need) } else if !tool.isRunning { Pill(text: "delivered") }
                Spacer(minLength: 4)
                if let to {
                    Button { ChatCardLookup.open(to, in: model) } label: {
                        HStack(spacing: 3) { Text("Open"); Image(systemName: "arrow.up.right") }
                            .font(Typo.ui(size: 11)).foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain).fixedSize()
                }
            }
            MarkdownText(text: text)
        }
        .padding(.leading, 9)
        .overlay(alignment: .leading) { Rectangle().fill(Palette.work).frame(width: 3) }
    }
}

/// The agent's `reply_to_comment` call: a reply to one of your comments, with a link to it.
struct CommentReplyCard: View {
    let agent: AgentSession
    let tool: ToolCallState
    @Environment(AppModel.self) private var model

    var body: some View {
        let id = tool.rawInput?["id"]?.stringValue ?? ""
        let text = tool.rawInput?["text"]?.stringValue ?? ""
        let c = model.store.comments(for: agent.id).first { $0.shortId == id.lowercased() || $0.id.uuidString.lowercased().hasPrefix(id.lowercased()) }
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "arrowshape.turn.up.left").font(Typo.ui(size: 11)).foregroundStyle(Palette.done)
                Text("Replied to").font(Typo.ui(size: 12)).foregroundStyle(.secondary)
                if let c {
                    Button {
                        let root = c.anchor.repoRoot ?? VCSDetector.root(of: agent.record.cwd)?.root ?? agent.record.cwd
                        model.store.onOpenCode?(agent, root, c.anchor.path, c.anchor.startLine, c.anchor.endLine)
                    } label: {
                        Text((c.anchor.path as NSString).lastPathComponent + ":\(c.anchor.startLine)")
                            .font(Typo.ui(size: 11.5, design: .monospaced)).foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                } else {
                    Pill(text: "comment \(id)")
                }
            }
            MarkdownText(text: text)
        }
        .padding(.leading, 9)
        .overlay(alignment: .leading) { Rectangle().fill(Palette.done).frame(width: 3) }
    }
}
