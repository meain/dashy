import Foundation
import Testing
@testable import DashyCore

/// A Claude Code session log in a temporary CLAUDE_CONFIG_DIR-style layout.
func writeLog(cwd: String, sessionId: String, lines: [JSONValue]) throws -> URL {
    let root = URL(fileURLWithPath: tempDir("claude"))
    let dir = root.appendingPathComponent("projects").appendingPathComponent(SessionLog.encode(cwd))
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let body = try lines.map { String(decoding: try $0.jsonData(), as: UTF8.self) }.joined(separator: "\n")
    try body.write(to: dir.appendingPathComponent("\(sessionId).jsonl"), atomically: true, encoding: .utf8)
    return root
}

@Test func encodesProjectDirectoryLikeClaudeCode() {
    #expect(SessionLog.encode("/Users/me/dev/src/dashy") == "-Users-me-dev-src-dashy")
    #expect(SessionLog.encode("/Users/me/.dotfiles") == "-Users-me--dotfiles")
}

@MainActor
@Test func previewFromSessionLog() throws {
    let cwd = "/tmp/proj"
    let lines: [JSONValue] = [
        ["type": "queue-operation", "operation": "enqueue"],
        ["type": "user", "uuid": "u1", "timestamp": "2026-10-21T09:33:04.077Z",
         "message": ["role": "user", "content": [["type": "text", "text": "fix the bug"]]]],
        ["type": "user", "isMeta": true, "message": ["role": "user", "content": "<system-reminder>x</system-reminder>"]],
        ["type": "assistant", "timestamp": "2026-10-21T09:33:06.000Z",
         "message": ["id": "m1", "role": "assistant", "content": [
             ["type": "thinking", "thinking": "hmm"],
             ["type": "text", "text": "Looking."],
             ["type": "tool_use", "id": "t1", "name": "Bash", "input": ["command": "ls"]],
             ["type": "tool_use", "id": "t2", "name": "Edit",
              "input": ["file_path": "/tmp/proj/a.go", "old_string": "a", "new_string": "b\nc"]],
         ]]],
        ["type": "user", "message": ["role": "user", "content": [
            ["type": "tool_result", "tool_use_id": "t1", "content": "a.go\nb.go"],
            ["type": "tool_result", "tool_use_id": "t2", "is_error": true, "content": "nope"],
        ]]],
        ["type": "assistant", "isSidechain": true, "message": ["id": "s", "content": [["type": "text", "text": "subagent chatter"]]]],
        ["type": "assistant", "message": ["id": "m2", "content": [["type": "text", "text": "Done."]]]],
        ["type": "ai-title", "aiTitle": "Fix the bug", "sessionId": "s1"],
    ]
    let root = try writeLog(cwd: cwd, sessionId: "s1", lines: lines)
    setenv("CLAUDE_CONFIG_DIR", root.path, 1)
    defer { unsetenv("CLAUDE_CONFIG_DIR") }

    let p = try #require(SessionLog.preview(sessionId: "s1", cwd: cwd))
    #expect(p.title == "Fix the bug")
    #expect(p.turns == 1)
    #expect(p.lines.map(\.text) == ["fix the bug", "Looking.", "Done."])

    let s = AgentSession(record: AgentRecord(title: "New agent", cwd: cwd, projectPath: cwd))
    s.applyPreview(p)
    #expect(s.isPreview)
    #expect(s.title == "Fix the bug")
    #expect(s.entries.map(\.kind).contains(.user))
    #expect(s.tools["t1"]?.terminalOutput == "a.go\nb.go")
    #expect(s.tools["t1"]?.status == .completed)
    #expect(s.tools["t2"]?.status == .failed)
    #expect(s.changedFiles.isEmpty) // failed edits don't count
    #expect(!s.entries.contains { $0.text.contains("subagent chatter") })
    #expect(s.state == .idle)
}

@MainActor
@Test func previewKeepsImagesTheUserSent() throws {
    let cwd = "/tmp/proj-img"
    let root = try writeLog(cwd: cwd, sessionId: "s1", lines: [
        ["type": "user", "uuid": "u1", "message": ["role": "user", "content": [
            ["type": "text", "text": "look"],
            ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": "AAAA"]],
        ]]],
        ["type": "user", "uuid": "u2", "message": ["role": "user", "content": [
            ["type": "tool_result", "tool_use_id": "t1", "content": [["type": "image", "source": ["type": "base64", "data": "BBBB"]]]],
        ]]],
    ])
    setenv("CLAUDE_CONFIG_DIR", root.path, 1)
    defer { unsetenv("CLAUDE_CONFIG_DIR") }
    let p = try #require(SessionLog.preview(sessionId: "s1", cwd: cwd))
    let s = AgentSession(record: AgentRecord(title: "New agent", cwd: cwd, projectPath: cwd))
    s.applyPreview(p)
    let user = try #require(s.entries.first { $0.kind == .user })
    #expect(user.text == "look")
    #expect(user.images.count == 1)
    #expect(user.images.first?.base64 == "AAAA")
    #expect(user.images.first?.mimeType == "image/jpeg")
    #expect(s.entries.filter { $0.kind == .user }.count == 1)
}

@Test func sessionStatsCountUsagePerMessageOnce() throws {
    let cwd = "/tmp/stats"
    func assistant(_ id: String, input: Int, out: Int, read: Int, write: Int) -> JSONValue {
        ["type": "assistant", "version": "2.4.1", "message": ["id": .string(id), "role": "assistant", "content": [],
            "usage": ["input_tokens": .int(input), "output_tokens": .int(out), "cache_read_input_tokens": .int(read),
                      "cache_creation_input_tokens": .int(write), "speed": "standard", "service_tier": "default"]]]
    }
    let root = try writeLog(cwd: cwd, sessionId: "s1", lines: [
        assistant("m1", input: 10, out: 1, read: 100, write: 0),
        assistant("m1", input: 10, out: 5, read: 100, write: 0), // second line of the same response
        assistant("m2", input: 20, out: 7, read: 200, write: 50),
        ["type": "user", "thinkingDurationMs": 4000, "attributionSkill": "jira"],
    ])
    let url = root.appendingPathComponent("projects").appendingPathComponent(SessionLog.encode(cwd)).appendingPathComponent("s1.jsonl")
    let s = SessionStatsReader.read(url)
    #expect(s.inputTokens == 30 && s.outputTokens == 12 && s.cacheRead == 300 && s.cacheWrite == 50)
    #expect(s.context == [110, 270])
    #expect(s.thinkingSeconds == 4 && s.skills == ["jira": 1] && s.version == "2.4.1" && s.speed == "standard")
    #expect(abs((s.cacheHit ?? 0) - 300.0 / 380.0) < 0.001)
}

@Test func sessionStatsSplitTokensPerPromptTurn() throws {
    func assistant(_ id: String, read: Int) -> JSONValue {
        ["type": "assistant", "message": ["id": .string(id), "content": [],
            "usage": ["input_tokens": 10, "output_tokens": 2, "cache_read_input_tokens": .int(read), "cache_creation_input_tokens": 0]]]
    }
    let cwd = "/tmp/stats-turns"
    let root = try writeLog(cwd: cwd, sessionId: "s2", lines: [
        ["type": "user", "message": ["role": "user", "content": "first"]],
        assistant("a", read: 100),
        ["type": "user", "message": ["role": "user", "content": [["type": "tool_result", "content": "x"]]]],
        assistant("b", read: 200),
        ["type": "user", "message": ["role": "user", "content": "second"]],
        assistant("c", read: 400),
    ])
    let url = root.appendingPathComponent("projects").appendingPathComponent(SessionLog.encode(cwd)).appendingPathComponent("s2.jsonl")
    let s = SessionStatsReader.read(url)
    #expect(s.turns.map(\.cacheRead) == [300, 400])
    let shares = try #require(s.turns[0].costShares)
    #expect(abs(shares.read + shares.write + shares.normal - 1) < 0.0001)
}

@Test func thinningKeepsTheLastValueOfEachBucket() {
    #expect(SessionStatsReader.thin([1, 2, 3, 4], to: 2) == [2, 4])
    #expect(SessionStatsReader.thin([1, 2], to: 5) == [1, 2])
}

@Test func toolStatsCountKindsMcpAndSkills() {
    var read = ToolCallState(id: "1", kind: .read, status: .completed)
    read.toolName = "Read"
    var mcp = ToolCallState(id: "2", kind: .other, status: .failed)
    mcp.toolName = "mcp__dashy__set_status"
    var skill = ToolCallState(id: "3", kind: .other, status: .completed)
    skill.toolName = "Skill"
    skill.rawInput = ["skill": "jira"]
    skill.finishedAt = skill.startedAt.addingTimeInterval(9)
    let s = ToolStats.scan([read, mcp, skill])
    #expect(s.total == 3 && s.failed == 1)
    #expect(s.byKind.first?.kind == .read && s.byKind.first?.count == 1)
    #expect(s.mcp.first?.server == "dashy" && s.mcp.first?.count == 1)
    #expect(s.skills == ["jira": 1])
    #expect(s.slowest.first?.seconds == 9)
}

@Test func fastDateMatchesTheFormatter() {
    let f = ISO8601DateFormatter.acp
    for s in ["2025-01-02T03:04:05.678Z", "2024-02-29T23:59:59.999Z", "1999-12-31T00:00:00.000Z",
              "2026-12-10T04:12:42.5Z", "2023-03-01T12:00:00.123456Z"] {
        let a = SessionLog.fastDate(s)?.timeIntervalSince1970, b = f.date(from: s)?.timeIntervalSince1970
        #expect(a != nil && b != nil && abs(a! - b!) < 0.001, "\(s)")
    }
    let plain = ISO8601DateFormatter().date(from: "2025-06-07T08:09:10Z")!
    #expect(SessionLog.fastDate("2025-06-07T08:09:10Z") == plain)
    #expect(SessionLog.fastDate("2025-06-07 08:09:10Z") == nil)
    #expect(SessionLog.fastDate("2025-06-07T08:09:10+02:00") == nil)
    #expect(SessionLog.fastDate("nonsense") == nil)
}

@Test func mayMatterSkipsOnlyKnownIrrelevantTypes() {
    func m(_ s: String) -> Bool { SessionLog.mayMatter(Data(s.utf8)) }
    #expect(m(#"{"type":"user","message":{}}"#))
    #expect(m(#"{"parentUuid":null,"type":"assistant"}"#))
    #expect(m(#"{"type":"ai-title","aiTitle":"x"}"#))
    #expect(m(#"{"type":"summary","summary":"x"}"#))
    #expect(!m(#"{"type":"file-history-snapshot","snapshot":{}}"#))
    #expect(!m(#"{"type":"queue-operation","operation":"enqueue"}"#))
    #expect(m(#"{ "type" : "system" }"#))  // other layout: parse anyway
}

@Test func countNewlinesCounts() {
    #expect(SessionLog.countNewlines(Data("a\nb\n\nc".utf8)) == 3)
    #expect(SessionLog.countNewlines(Data()) == 0)
}
