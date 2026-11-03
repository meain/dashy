import Foundation
import Observation

/// A /btw side conversation: a throwaway fork of an agent's session that answers questions from the
/// conversation so far, with no tools. It has no `AgentRecord`, so it never shows up as an agent, and
/// nothing said in it reaches the main conversation unless the user sends it over.
@MainActor
@Observable
public final class SideChat: Identifiable {
    public struct Turn: Identifiable, Sendable {
        public let id = UUID()
        public var question: String
        public var answer = ""
        public var finished = false
        public var error: String?
    }

    public let id = UUID()
    public let agentId: UUID
    public let agentTitle: String
    public private(set) var turns: [Turn] = []
    public private(set) var isAnswering = false
    public private(set) var isClosed = false

    @ObservationIgnored let sessionId: String
    @ObservationIgnored private weak var runtime: AgentRuntime?
    @ObservationIgnored private var promptTask: Task<Void, Never>?

    /// Follow-ups pile up in the fork's context, so the thread is capped.
    public static let maxTurns = 12

    init(agentId: UUID, agentTitle: String, sessionId: String, runtime: AgentRuntime) {
        self.agentId = agentId
        self.agentTitle = agentTitle
        self.sessionId = sessionId
        self.runtime = runtime
    }

    public var canAsk: Bool { !isClosed && !isAnswering && turns.count < Self.maxTurns }

    /// The thread as one message for the main agent.
    public var transcript: String {
        turns.filter { !$0.answer.isEmpty }
            .map { "Q: \($0.question)\nA: \($0.answer)" }
            .joined(separator: "\n\n")
    }

    /// Asks one question. Returns when the answer is complete (the text streams into `turns` meanwhile).
    public func ask(_ question: String) async {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canAsk, !q.isEmpty, let rt = runtime else { return }
        let first = turns.isEmpty
        turns.append(Turn(question: q))
        isAnswering = true
        let text = first ? Self.wrap(q) : q
        let sid = sessionId
        let task = Task { @MainActor in
            do {
                _ = try await rt.client.prompt(sessionId: sid, [.text(text)])
                finishLast(error: nil)
            } catch {
                finishLast(error: Task.isCancelled ? nil : "\(error)")
            }
        }
        promptTask = task
        await task.value
    }

    /// Stops a running answer, keeping what has streamed so far.
    public func cancel() {
        guard isAnswering, let rt = runtime else { return }
        let sid = sessionId
        Task { await rt.client.cancel(sessionId: sid) }
    }

    /// Ends the chat and drops the fork. Safe to call twice.
    public func close() {
        guard !isClosed else { return }
        cancel()
        isClosed = true
        runtime?.closeSideChat(self)
    }

    // MARK: Runtime hooks

    func handle(_ u: SessionUpdate) {
        // Only the answer streams in; history replayed by the fork and anything outside a turn is dropped.
        guard isAnswering, !turns.isEmpty else { return }
        if case .agentMessageChunk(let block, _) = u, let t = block.text {
            turns[turns.count - 1].answer += t
        }
    }

    private func finishLast(error: String?) {
        guard !turns.isEmpty else { return }
        turns[turns.count - 1].finished = true
        turns[turns.count - 1].error = error
        isAnswering = false
    }

    static func wrap(_ question: String) -> String {
        """
        This is a side question, asked while the main work continues. Answer it from the conversation so far. \
        Do not use any tools, do not change files, and keep the answer short. The question:

        \(question)
        """
    }
}
