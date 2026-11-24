import Foundation
import Testing
@testable import DashyCore

// Live chunks and tool updates are buffered and applied together (`AgentSession.flushChunks`), and the
// running tool and changed files are tracked incrementally instead of walking every tool.

@MainActor
private func live() -> AgentSession {
    AgentSession.fixture(record: rec(), updates: [], prompts: ["hi"], working: true)
}

private func bash(_ id: String, _ command: String, status: ToolCallStatus = .inProgress) -> SessionUpdate {
    .toolCall(ToolCallFields(toolCallId: id, title: "Bash", kind: .execute, status: status,
                             rawInput: ["command": .string(command)]))
}

private func output(_ id: String, _ text: String) -> SessionUpdate {
    var f = ToolCallFields(toolCallId: id)
    f._meta = ["terminal_output_delta": ["data": .string(text)]]
    return .toolCallUpdate(f)
}

private func edit(_ id: String, _ path: String, status: ToolCallStatus = .completed) -> SessionUpdate {
    .toolCall(ToolCallFields(toolCallId: id, title: "Edit", kind: .edit, status: status,
                             content: [.diff(path: path, oldText: "a\n", newText: "b\n")]))
}

@MainActor
private func shape(_ s: AgentSession) -> [String] {
    s.entries.map { e in
        switch e.kind {
        case .user: return "user:\(e.text)"
        case .agent: return "agent:\(e.text)"
        case .tool(let id): return "tool:\(id)"
        case .turnEnd: return "end"
        default: return "other"
        }
    }
}

@MainActor
@Test func liveTextAndToolUpdatesKeepTheirOrderWhenCoalesced() async throws {
    let s = live()
    s.handle(chunk("agent_message_chunk", "A", "m1"))
    s.handle(bash("t1", "ls"))
    s.handle(chunk("agent_message_chunk", "B", "m2"))
    s.handle(output("t1", "out1\n"))
    s.handle(.toolCallUpdate(ToolCallFields(toolCallId: "t1", status: .completed)))
    s.handle(chunk("agent_message_chunk", "C", "m3"))
    s.handle(edit("t2", "/tmp/p/a.go"))
    // Nothing reaches the transcript or the tools until the flush.
    #expect(s.hasBufferedUpdates)
    #expect(shape(s) == ["user:hi"])
    #expect(s.tools.isEmpty)
    // The flush timer applies them all at once, in arrival order.
    for _ in 0..<50 where s.hasBufferedUpdates { try await Task.sleep(for: .milliseconds(50)) }
    #expect(!s.hasBufferedUpdates)
    #expect(shape(s) == ["user:hi", "agent:A", "tool:t1", "agent:B", "agent:C", "tool:t2"])
    #expect(s.tools["t1"]?.terminalOutput == "out1\n")
    #expect(s.tools["t1"]?.status == .completed)
    #expect(s.toolOrder == ["t1", "t2"])
}

@MainActor
@Test func bufferedToolUpdatesFlushBeforeOtherUpdatesRequestsAndTurnEnd() async throws {
    // Any other update flushes first.
    let s = live()
    s.handle(bash("t1", "ls"))
    #expect(s.tools["t1"] == nil)
    s.handle(.plan([]))
    #expect(s.tools["t1"] != nil)
    #expect(!s.hasBufferedUpdates)

    // A request shows the tool it asks about.
    s.handle(bash("t2", "rm -rf build"))
    #expect(s.tools["t2"] == nil)
    let wait = Task { await s.waitFor(.url(message: "open", url: "https://example.com"), toolCallId: "t2") }
    for _ in 0..<50 where s.pending.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    #expect(s.pending.count == 1)
    #expect(s.tools["t2"] != nil)
    #expect(shape(s).last == "tool:t2")
    s.cancelElicitation(s.pending[0].id)
    _ = await wait.value

    // The turn end lands after the buffered output, not before it.
    s.handle(chunk("agent_message_chunk", "done", "m9"))
    s.handle(.toolCallUpdate(ToolCallFields(toolCallId: "t2", status: .completed)))
    s.finishPrompt(.endTurn, turn: s.turn)
    #expect(!s.hasBufferedUpdates)
    #expect(Array(shape(s).suffix(2)) == ["agent:done", "end"])
    #expect(s.tools["t2"]?.status == .completed)
    #expect(s.runningTool?.id == "t1")  // t1 never finished
}

@MainActor
@Test func replayedToolUpdatesApplyImmediately() {
    let s = live()
    let saved = s.beginReplay()
    s.handle(bash("t1", "ls", status: .completed))
    s.handle(chunk("agent_message_chunk", "after", "m1"))
    #expect(!s.hasBufferedUpdates)
    #expect(s.tools["t1"] != nil)
    #expect(s.entries.map(\.toolCallId).compactMap { $0 } == ["t1"])
    s.endReplay(saved, failed: false)
}

@MainActor
@Test func runningToolIsTrackedAsToolsStartAndFinish() {
    let s = live()
    #expect(s.runningTool == nil)
    #expect(s.activityLine == "Working…")
    s.handle(bash("t1", "make build"))
    s.flushChunks()
    #expect(s.runningToolId == "t1")
    #expect(s.activityLine == "Running make build")

    s.handle(bash("t2", "make test"))
    s.flushChunks()
    #expect(s.runningTool?.id == "t2")
    #expect(s.activityLine == "Running make test")

    // Output doesn't change which tool runs or what the line says.
    s.handle(output("t2", "ok\n"))
    s.flushChunks()
    #expect(s.runningToolLabel == "Running make test")

    // A later description replaces the command in the label.
    s.handle(.toolCallUpdate(ToolCallFields(toolCallId: "t2", rawInput: ["command": "make test", "description": "Run tests"])))
    s.flushChunks()
    #expect(s.activityLine == "Running Run tests")

    // The newest running tool wins; finishing it falls back to the older one, then to nothing.
    s.handle(.toolCallUpdate(ToolCallFields(toolCallId: "t2", status: .completed)))
    s.flushChunks()
    #expect(s.runningToolId == "t1")
    #expect(s.activityLine == "Running make build")
    s.handle(.toolCallUpdate(ToolCallFields(toolCallId: "t1", status: .failed)))
    s.flushChunks()
    #expect(s.runningToolId == nil)
    #expect(s.runningToolLabel == nil)
    #expect(s.activityLine == "Working…")

    // A tool that starts out finished never counts as running.
    s.handle(bash("t3", "true", status: .completed))
    s.flushChunks()
    #expect(s.runningTool == nil)
}

@MainActor
@Test func runningToolResetsWithTheTranscript() {
    // A log preview marks tools that never got a result as finished.
    let p = SessionPreview(sessionId: "s1", title: nil, updates: [bash("t1", "sleep 100")], lastActivity: nil, turns: 1)
    let s = AgentSession(record: rec())
    s.applyPreview(p)
    #expect(s.tools["t1"]?.status == .completed)
    #expect(s.runningToolId == nil)
}

@MainActor
@Test func changedFilesAreCachedUntilAnEditLands() {
    let s = live()
    s.handle(edit("e1", "/tmp/p/a.go"))
    s.flushChunks()
    let v0 = s.changedFilesVersion
    #expect(s.changedFiles.map(\.path) == ["/tmp/p/a.go"])
    #expect(s.changedFiles.map(\.path) == ["/tmp/p/a.go"])
    #expect(s.changedFilesWalks == 1)

    // Streaming a command's output doesn't touch the cache.
    s.handle(bash("b1", "make"))
    for i in 0..<20 { s.handle(output("b1", "line \(i)\n")) }
    s.handle(.toolCallUpdate(ToolCallFields(toolCallId: "b1", status: .completed)))
    s.flushChunks()
    #expect(s.changedFilesVersion == v0)
    _ = s.changedFiles
    #expect(s.changedFilesWalks == 1)

    // A new edit does.
    s.handle(edit("e2", "/tmp/p/b.go", status: .inProgress))
    s.flushChunks()
    #expect(s.changedFilesVersion != v0)
    #expect(s.changedFiles.map(\.path) == ["/tmp/p/a.go", "/tmp/p/b.go"])
    #expect(s.changedFilesWalks == 2)

    // So does an edit failing (failed edits don't count).
    s.handle(.toolCallUpdate(ToolCallFields(toolCallId: "e2", status: .failed)))
    s.flushChunks()
    #expect(s.changedFiles.map(\.path) == ["/tmp/p/a.go"])
    #expect(s.changedFilesWalks == 3)
}
