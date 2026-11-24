import Foundation
import Testing
@testable import DashyCore

private func update(_ json: String) -> SessionUpdate {
    SessionUpdate(json: try! JSONValue.parse(Data(json.utf8)))
}

@MainActor private func session(sessionId: String = "s1") -> AgentSession {
    var rec = AgentRecord(title: "a", cwd: "/tmp/a", projectPath: "/tmp/a")
    rec.sessionId = sessionId
    return AgentSession.fixture(record: rec, updates: [])
}

private func completed(_ id: String, summary: String? = nil, pre: Int? = nil, post: Int? = nil) -> SessionUpdate {
    var parts = ["\"sessionUpdate\":\"compaction_update\"", "\"compactionId\":\"\(id)\"", "\"status\":\"completed\""]
    if let summary { parts.append("\"summary\":[{\"type\":\"text\",\"text\":\"\(summary)\"}]") }
    if let pre, let post {
        parts.append("\"_meta\":{\"jetbrains\":{\"air\":{\"contextCompaction\":{\"trigger\":\"manual\",\"preTokens\":\(pre),\"postTokens\":\(post)}}}}")
    }
    return update("{" + parts.joined(separator: ",") + "}")
}

private let started = update(#"{"sessionUpdate":"compaction_update","compactionId":"c1","status":"in_progress"}"#)

@MainActor
@Test
func compactionFramesCarryTheSummaryAndTokenCounts() {
    guard case .compaction(let id, let status, _, let summary, let pre, let post) = completed("c1", summary: "Did X.", pre: 46300, post: 13305)
    else { Issue.record("not a compaction update"); return }
    #expect(id == "c1" && status == "completed")
    #expect(summary == "Did X.")
    #expect(pre == 46300 && post == 13305)
    guard case .compaction(_, _, _, let none, let preNone, _) = started else { Issue.record("not a compaction update"); return }
    #expect(none == nil && preNone == nil)
}

@MainActor
@Test
func aCompactionMakesAMarkAndTheTwoCompletedFramesMergeIntoIt() {
    let s = session()
    s.handle(.agentMessageChunk(.text("All done."), messageId: "msg_1"))
    s.handle(.usage(UsageInfo(used: 46300, size: 1_000_000, cost: nil)))
    s.handle(started)
    #expect(s.record.compactions?.count == 1)
    var m = s.record.compactions![0]
    #expect(m.id == "c1" && m.sessionId == "s1")
    #expect(m.lastMessageId == "msg_1")
    #expect(m.tokensBefore == 46300)
    #expect(m.trigger == .auto)
    // The adapter sends `completed` twice: the summary on one frame, the counts on the other.
    s.handle(completed("c1", summary: "Did X."))
    s.handle(completed("c1", pre: 46300, post: 13305))
    #expect(s.record.compactions?.count == 1)
    m = s.record.compactions![0]
    #expect(m.summary == "Did X." && m.tokensAfter == 13305 && m.tokensBefore == 46300)
    #expect(m.canUndo)
    let rows = s.entries.filter { $0.kind == .compaction }
    #expect(rows.count == 1 && rows[0].compactionId == "c1" && rows[0].text == "Conversation compacted")
}

@MainActor
@Test
func aFailedCompactionLeavesNothingToUndo() {
    let s = session()
    s.handle(.agentMessageChunk(.text("hi"), messageId: "msg_1"))
    s.handle(started)
    s.handle(update(#"{"sessionUpdate":"compaction_update","compactionId":"c1","status":"failed","error":"boom"}"#))
    #expect(s.record.compactions?.isEmpty ?? true)
    #expect(s.entries.last { $0.kind == .compaction }?.text == "Compaction failed: boom")
}

@MainActor
@Test
func theTriggerComesFromWhoAskedForIt() {
    var rec = AgentRecord(title: "a", cwd: "/tmp/a", projectPath: "/tmp/a")
    rec.sessionId = "s1"
    // The message you typed is added locally, the way `send` does it.
    let typed = AgentSession.fixture(record: rec, updates: [], prompts: ["/compact keep the tests"])
    typed.handle(.agentMessageChunk(.text("ok"), messageId: "msg_1"))
    typed.handle(started)
    #expect(typed.record.compactions?.last?.trigger == .manual)
    let other = session()
    other.handle(.agentMessageChunk(.text("ok"), messageId: "msg_1"))
    other.handle(started)
    #expect(other.record.compactions?.last?.trigger == .auto)
}

@MainActor
@Test
func undoAndRedoAreOfferedOnlyWhenTheyMakeSense() {
    let s = session()
    s.handle(.agentMessageChunk(.text("ok"), messageId: "msg_1"))
    s.handle(started)
    s.handle(completed("c1", summary: "S", pre: 100, post: 10))
    // The reply above came with no prompt in flight, so it counts as a turn the agent started: let it end.
    #expect(!s.canUndoCompaction("c1"))
    s.checkUnsolicitedTurn(now: Date().addingTimeInterval(120))
    #expect(s.canUndoCompaction("c1"))
    #expect(!s.canRedoCompaction("c1"))
    // After an undo the mark points at the restored session, and redo is open until the next message.
    s.record.sessionId = "s2"
    s.record.compactions = s.record.compactions?.map { var m = $0; m.restoredSessionId = "s2"; m.restoredAtTurn = s.turn; return m }
    #expect(!s.canUndoCompaction("c1"))
    #expect(s.canRedoCompaction("c1"))
    // A message after the undo (the turn count moved on) closes the redo.
    s.record.compactions = s.record.compactions?.map { var m = $0; m.restoredAtTurn = s.turn - 1; return m }
    #expect(!s.canRedoCompaction("c1"))
}

@Test
func aCompactionWithoutAMessageToForkAtCantBeUndone() {
    var m = CompactionMark(id: "c", trigger: .auto, sessionId: "s", lastMessageId: nil)
    #expect(!m.canUndo)
    m.lastMessageId = "msg_1"
    #expect(m.canUndo)
    m.restoredSessionId = "s2"
    #expect(!m.canUndo)
}

@MainActor
@Test
func theContinuationMessageBecomesACompactionRowJoinedToTheNewestMark() {
    // A session that isn't running shows its log; the continuation message arrives as a user message.
    var rec = AgentRecord(title: "a", cwd: "/tmp/a", projectPath: "/tmp/a")
    rec.sessionId = "s1"
    let s = AgentSession(record: rec)
    var old = CompactionMark(id: "c0", at: Date(timeIntervalSince1970: 100), trigger: .manual, sessionId: "s1", lastMessageId: "m0")
    old.summary = "older"
    let new = CompactionMark(id: "c1", at: Date(timeIntervalSince1970: 200), trigger: .idle, sessionId: "s1", lastMessageId: "m1")
    s.record.compactions = [old, new]
    let continuation = "This session is being continued from a previous conversation that ran out of context. The summary below covers the earlier portion of the conversation.\n\nSummary:\n1. Primary Request: fix the race.\n\nIf you need specific details from before compaction, read the transcript at /x.jsonl"
    s.applyPreview(SessionPreview(sessionId: "s1", title: nil, updates: [
        .userMessageChunk(.text(continuation), messageId: "u1"),
        .userMessageChunk(.text("and then?"), messageId: "u2"),
    ], lastActivity: nil, turns: 2))
    #expect(s.entries.map(\.kind) == [.compaction, .user])
    #expect(s.entries[0].compactionId == "c1")
    #expect(s.record.compactions?.last?.summary == "1. Primary Request: fix the race.")
    #expect(s.entries[1].text == "and then?")
}

@Test
func sizesAndTokensReadWell() {
    #expect(CompactionText.tokens(980) == "980")
    #expect(CompactionText.tokens(13_305) == "13K")
    #expect(CompactionText.tokens(152_300) == "152K")
    #expect(CompactionText.tokens(1_240_000) == "1.2M")
    #expect(CompactionText.sizes(before: 152_300, after: 13_305) == "152K → 13K")
    #expect(CompactionText.sizes(before: 46_300, after: nil) == "46K")
    #expect(CompactionText.sizes(before: nil, after: 5) == nil)
}

@Test
func marksSurviveTheStateFileAndOlderFilesStillLoad() throws {
    var rec = AgentRecord(title: "a", cwd: "/tmp/a", projectPath: "/tmp/a")
    rec.compactions = [CompactionMark(id: "c1", trigger: .idle, sessionId: "s1", lastMessageId: "m", tokensBefore: 9)]
    let data = try JSONEncoder().encode(rec)
    let back = try JSONDecoder().decode(AgentRecord.self, from: data)
    #expect(back.compactions == rec.compactions)
    var json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    json.removeValue(forKey: "compactions")
    json.removeValue(forKey: "noIdleCompaction")
    let old = try JSONDecoder().decode(AgentRecord.self, from: JSONSerialization.data(withJSONObject: json))
    #expect(old.compactions == nil && old.noIdleCompaction == nil)
}
