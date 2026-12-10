import Foundation
import Observation

/// A tool call of a side chat, kept with its chat.
public struct SideToolRecord: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var kind: String
    public var name: String?
    public var title: String
    /// The command, path or title shown after the verb.
    public var subject: String
    public var failed: Bool
    /// Not run (only set on chats saved before side chats could run everything).
    public var refused: Bool

    public init(id: String, kind: String, name: String?, title: String, subject: String, failed: Bool, refused: Bool) {
        self.id = id; self.kind = kind; self.name = name; self.title = title; self.subject = subject
        self.failed = failed; self.refused = refused
    }
}

public struct SideTurnRecord: Codable, Sendable, Hashable {
    public var question: String
    public var answer: String
    public var askedAt: Date
    public var error: String?
    public var tools: [SideToolRecord]

    public init(question: String, answer: String, askedAt: Date, error: String?, tools: [SideToolRecord]) {
        self.question = question; self.answer = answer; self.askedAt = askedAt; self.error = error; self.tools = tools
    }
}

/// A finished (or still open) side chat, saved on the agent so it can be read again and continued.
public struct SideChatRecord: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    /// The fork the chat last ran in. Continuing forks it again, so the old one stays as it was.
    public var sessionId: String?
    public var createdAt: Date
    public var turns: [SideTurnRecord]

    public init(id: UUID, sessionId: String?, createdAt: Date, turns: [SideTurnRecord]) {
        self.id = id; self.sessionId = sessionId; self.createdAt = createdAt; self.turns = turns
    }

    public var title: String {
        let q = turns.first?.question.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Side chat"
        return q.split(separator: "\n").first.map(String.init) ?? q
    }

    public var updatedAt: Date { turns.last?.askedAt ?? createdAt }
}

/// A /btw side conversation: a throwaway fork of an agent's session that answers questions from the
/// conversation so far. It may use any tool.
/// It has no `AgentRecord`, so it never shows up as an agent, and nothing said in it reaches the main
/// conversation unless the user sends it over. The fork is made when the first question is asked, so opening
/// the card to read an old chat costs nothing.
@MainActor
@Observable
public final class SideChat: Identifiable {
    public struct Tool: Identifiable, Sendable {
        public var id: String
        public var kind: ToolKind
        public var name: String?
        public var title: String
        public var subject: String
        public var status: ToolCallStatus
        public var refused = false
    }

    public struct Turn: Identifiable, Sendable {
        public let id = UUID()
        public var question: String
        public var answer = ""
        public var askedAt = Date()
        public var tools: [Tool] = []
        public var finished = false
        public var error: String?
    }

    public let id: UUID
    public let agentId: UUID
    public let agentTitle: String
    public let createdAt: Date
    public private(set) var turns: [Turn] = []
    public private(set) var isAnswering = false
    /// Making the fork for a question that was just asked.
    public private(set) var isForking = false
    public private(set) var isClosed = false

    /// Makes a fork to ask in: from the given session (an earlier chat's) or, with nil, from the agent's own.
    typealias Forker = @MainActor (_ from: String?) async throws -> (runtime: AgentRuntime, sessionId: String, mode: String?)

    /// The mode the fork runs in, as the adapter reported it when the fork was made (the parent's).
    public private(set) var forkMode: String?
    @ObservationIgnored private(set) var sessionId: String?
    @ObservationIgnored private weak var runtime: AgentRuntime?
    @ObservationIgnored private let fork: Forker
    @ObservationIgnored private var registered = false
    @ObservationIgnored private var promptedHere = false
    @ObservationIgnored private var states: [String: ToolCallState] = [:]
    @ObservationIgnored private var refusedIds: Set<String> = []
    @ObservationIgnored private var lastWasTool = false
    @ObservationIgnored var onChange: (@MainActor (SideChat) -> Void)?

    /// Follow-ups pile up in the fork's context, so the thread is capped.
    public static let maxTurns = 12

    init(agentId: UUID, agentTitle: String, record: SideChatRecord? = nil, fork: @escaping Forker) {
        id = record?.id ?? UUID()
        self.agentId = agentId
        self.agentTitle = agentTitle
        createdAt = record?.createdAt ?? Date()
        sessionId = record?.sessionId
        self.fork = fork
        turns = (record?.turns ?? []).map { r in
            var t = Turn(question: r.question)
            t.answer = r.answer
            t.askedAt = r.askedAt
            t.error = r.error
            t.finished = true
            t.tools = r.tools.map {
                Tool(id: $0.id, kind: ToolKind(rawValue: $0.kind) ?? .other, name: $0.name, title: $0.title, subject: $0.subject,
                     status: $0.failed ? .failed : .completed, refused: $0.refused)
            }
            return t
        }
    }

    public var canAsk: Bool { !isClosed && !isAnswering && !isForking && turns.count < Self.maxTurns }

    /// The thread as one message for the main agent.
    public var transcript: String {
        turns.filter { !$0.answer.isEmpty }
            .map { "Q: \($0.question)\nA: \($0.answer)" }
            .joined(separator: "\n\n")
    }

    public var record: SideChatRecord {
        SideChatRecord(id: id, sessionId: sessionId, createdAt: createdAt, turns: turns.map { t in
            SideTurnRecord(question: t.question, answer: t.answer, askedAt: t.askedAt, error: t.error, tools: t.tools.map {
                SideToolRecord(id: $0.id, kind: $0.kind.rawValue, name: $0.name, title: $0.title, subject: String($0.subject.prefix(300)),
                               failed: $0.status == .failed, refused: $0.refused)
            })
        })
    }

    /// Asks one question. Returns when the answer is complete (the text streams into `turns` meanwhile).
    public func ask(_ question: String) async {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canAsk, !q.isEmpty else { return }
        turns.append(Turn(question: q))
        lastWasTool = false
        states = [:]
        refusedIds = []
        if !registered {
            isForking = true
            do {
                let r: (runtime: AgentRuntime, sessionId: String, mode: String?)
                do { r = try await fork(sessionId) } catch {
                    // The earlier fork may be gone; the chat carries on from the agent's own conversation.
                    guard sessionId != nil else { throw error }
                    r = try await fork(nil)
                }
                runtime = r.runtime
                sessionId = r.sessionId
                forkMode = r.mode
                promptedHere = false
                r.runtime.register(sideChat: self)
                registered = true
            } catch {
                isForking = false
                finishLast(error: "\((error as? ControlError)?.message ?? "\(error)")")
                return
            }
            isForking = false
            if isClosed {
                finishLast(error: nil)
                return
            }
        }
        guard let rt = runtime, let sid = sessionId else { return }
        isAnswering = true
        let text = promptedHere ? q : Self.wrap(q)
        promptedHere = true
        do {
            _ = try await rt.client.prompt(sessionId: sid, [.text(text)])
            finishLast(error: nil)
        } catch {
            finishLast(error: Task.isCancelled ? nil : "\(error)")
        }
    }

    /// Stops a running answer, keeping what has streamed so far.
    public func cancel() {
        resolveAsk(.cancelled)
        guard isAnswering, let rt = runtime, let sid = sessionId else { return }
        Task { await rt.client.cancel(sessionId: sid) }
    }

    /// Ends the chat, saves it and drops the fork. Safe to call twice.
    public func close() {
        guard !isClosed else { return }
        cancel()
        isClosed = true
        if registered { runtime?.closeSideChat(self) }
        registered = false
        onChange?(self)
    }

    // MARK: Runtime hooks

    func handle(_ u: SessionUpdate) {
        // Only the answer streams in; history replayed by the fork and anything outside a turn is dropped.
        guard isAnswering, !turns.isEmpty else { return }
        switch u {
        case .agentMessageChunk(let block, _):
            guard let t = block.text else { return }
            let i = turns.count - 1
            if lastWasTool, !turns[i].answer.isEmpty { turns[i].answer += "\n\n" }
            lastWasTool = false
            turns[i].answer += t
        case .toolCall(let f), .toolCallUpdate(let f):
            merge(f)
        default:
            break
        }
    }

    private func merge(_ f: ToolCallFields) {
        var st = states[f.toolCallId] ?? ToolCallState(id: f.toolCallId)
        st.merge(f, normalizer: runtime.map { .forKind($0.provider.kind) } ?? .claude)
        states[f.toolCallId] = st
        let tool = Tool(id: st.id, kind: st.kind, name: st.toolName, title: st.title,
                        subject: st.commandLabel ?? st.paths.first ?? st.title, status: st.status,
                        refused: refusedIds.contains(st.id))
        let i = turns.count - 1
        if let j = turns[i].tools.firstIndex(where: { $0.id == tool.id }) {
            turns[i].tools[j] = tool
        } else {
            turns[i].tools.append(tool)
        }
        lastWasTool = true
    }

    /// A tool the fork wants to run that needs approval (its mode is the parent's), shown on the chat's own card.
    /// No card to answer on (`dashy-cli btw`): asks are allowed, so the call can't hang.
    @ObservationIgnored public var headless = false
    public private(set) var pendingAsk: RequestPermissionRequest?
    @ObservationIgnored private var askContinuation: CheckedContinuation<PermissionOutcome, Never>?

    /// The runtime asks before the fork runs a tool; the answer comes from the card in the chat.
    public func decide(_ r: RequestPermissionRequest) async -> PermissionOutcome {
        if headless, let o = r.options.first(where: { $0.kind == .allowOnce }) { return .selected(o.optionId) }
        resolveAsk(.cancelled)
        return await withCheckedContinuation { cont in
            askContinuation = cont
            pendingAsk = r
        }
    }

    public func answerAsk(optionId: String) { resolveAsk(.selected(optionId)) }

    private func resolveAsk(_ o: PermissionOutcome) {
        pendingAsk = nil
        let c = askContinuation
        askContinuation = nil
        c?.resume(returning: o)
    }

    private func finishLast(error: String?) {
        guard !turns.isEmpty else { return }
        turns[turns.count - 1].finished = true
        turns[turns.count - 1].error = error
        isAnswering = false
        onChange?(self)
    }

    static func wrap(_ question: String) -> String {
        """
        This is a side question, asked while the main work continues. Answer it from the conversation so far. \
        Use tools when that gives a better answer. Keep the answer short. The question:

        \(question)
        """
    }
}
