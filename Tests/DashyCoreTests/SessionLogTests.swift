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
