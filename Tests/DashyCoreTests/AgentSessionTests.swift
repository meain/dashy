import Foundation
import Testing
@testable import DashyCore

func rec(_ title: String = "t") -> AgentRecord {
    AgentRecord(title: title, cwd: "/tmp/p", projectPath: "/tmp/p")
}

func chunk(_ kind: String, _ text: String, _ mid: String? = nil) -> SessionUpdate {
    var v: JSONValue = ["sessionUpdate": .string(kind), "content": ["type": "text", "text": .string(text)]]
    if let mid { v = v.setting("messageId", .string(mid)) }
    return SessionUpdate(json: v)
}

@MainActor
@Test func mergesChunksIntoEntries() {
    let s = AgentSession.fixture(record: rec(), updates: [
        chunk("agent_thought_chunk", "think "), chunk("agent_thought_chunk", "more"),
        chunk("agent_message_chunk", "Hel", "m1"), chunk("agent_message_chunk", "lo", "m1"),
        chunk("agent_message_chunk", "Second", "m2"),
        chunk("user_message_chunk", "ignored outside replay"),
    ], prompts: ["hi"])
    #expect(s.entries.map(\.kind) == [.user, .thought, .agent, .agent])
    #expect(s.entries[1].text == "think more")
    #expect(s.entries[2].text == "Hello")
    #expect(s.entries[3].text == "Second")
}

@MainActor
@Test func cardTextIsThrottled() async throws {
    let s = AgentSession.fixture(record: rec(), updates: [chunk("agent_message_chunk", "Hello", "m1")], prompts: ["hi"])
    #expect(s.cardText.user == "hi")
    #expect(s.cardText.agent == "Hello")
    s.handle(chunk("agent_message_chunk", " world", "m1"))
    s.flushChunks()
    #expect(s.entries.last?.text == "Hello world")
    #expect(s.cardText.agent == "Hello")
    // Other main-actor tests run alongside, so allow for a late wake-up.
    for _ in 0..<50 where s.cardText.agent != "Hello world" { try await Task.sleep(for: .milliseconds(100)) }
    #expect(s.cardText.agent == "Hello world")
}

@MainActor
@Test func toolCallsMergeAndTrackFiles() {
    let s = AgentSession.fixture(record: rec(), updates: [
        .toolCall(ToolCallFields(toolCallId: "t1", title: "Edit", kind: .edit, status: .pending)),
        .toolCallUpdate(ToolCallFields(toolCallId: "t1", status: .completed,
                                       content: [.diff(path: "/tmp/p/a.go", oldText: "a\nb\n", newText: "a\nc\nd\n")])),
        .toolCall(ToolCallFields(toolCallId: "t2", title: "Write new", kind: .edit, status: .completed,
                                 content: [.diff(path: "/tmp/p/n.go", oldText: nil, newText: "x\ny\n")])),
        .toolCall(ToolCallFields(toolCallId: "t3", title: "Read", kind: .read, status: .completed,
                                 locations: [ToolCallLocation(path: "/tmp/p/r.go", line: 1)])),
    ])
    #expect(s.entries.count == 3)
    #expect(s.tools["t1"]?.status == .completed)
    #expect(s.tools["t1"]?.title == "Edit")
    let changed = s.changedFiles
    #expect(changed.map(\.path) == ["/tmp/p/a.go", "/tmp/p/n.go"])
    #expect(changed[0].added == 2 && changed[0].removed == 1)
    #expect(changed[1].isNew)
    #expect(s.touched["/tmp/p/r.go"] != nil)
}

@MainActor
@Test func changedFileDiffMergesEdits() {
    let s = AgentSession.fixture(record: rec(), updates: [
        .toolCall(ToolCallFields(toolCallId: "t1", title: "Edit", kind: .edit, status: .completed,
                                 content: [.diff(path: "/tmp/p/a.go", oldText: "a\nb\n", newText: "a\nc\n")])),
        .toolCall(ToolCallFields(toolCallId: "t2", title: "Edit", kind: .edit, status: .completed,
                                 content: [.diff(path: "/tmp/p/a.go", oldText: "a\nc\n", newText: "a\nc\nd\n")])),
        .toolCall(ToolCallFields(toolCallId: "t3", title: "Edit", kind: .edit, status: .failed,
                                 content: [.diff(path: "/tmp/p/a.go", oldText: "a\nc\nd\n", newText: "zzz\n")])),
        .toolCall(ToolCallFields(toolCallId: "t4", title: "Write", kind: .edit, status: .completed,
                                 content: [.diff(path: "/tmp/p/n.go", oldText: nil, newText: "x\n")])),
    ])
    let a = s.changedFileDiff(path: "/tmp/p/a.go")
    #expect(a?.added == 2 && a?.removed == 1)
    #expect(s.changedFileDiff(path: "/tmp/p/n.go")?.status == .added)
    #expect(s.changedFileDiff(path: "/tmp/p/none.go") == nil)
}

@MainActor
@Test func terminalMetaOnToolCalls() {
    var f = ToolCallFields(toolCallId: "b1", title: "ls", kind: .execute, status: .inProgress)
    f._meta = ["claudeCode": ["toolName": "Bash"], "terminal_output": ["terminal_id": "b1", "data": "a\nb"]]
    var done = ToolCallFields(toolCallId: "b1", status: .completed)
    done._meta = ["terminal_exit": ["terminal_id": "b1", "exit_code": 2]]
    let s = AgentSession.fixture(record: rec(), updates: [.toolCall(f), .toolCallUpdate(done)])
    let t = s.tools["b1"]!
    #expect(t.toolName == "Bash")
    #expect(t.terminalOutput == "a\nb")
    #expect(t.exitCode == 2)
}

@MainActor
@Test func stateDerivation() {
    let idle = AgentSession.fixture(record: rec(), updates: [])
    #expect(idle.state == .idle)
    let working = AgentSession.fixture(record: rec(), updates: [], working: true)
    #expect(working.state == .working)
    let unread = AgentSession.fixture(record: rec(), updates: [], unread: true)
    #expect(unread.state == .unread)
    unread.addFixturePending(.permission(RequestPermissionRequest(
        sessionId: "s", toolCall: ToolCallFields(toolCallId: "x", title: "Run"), options: [])))
    #expect(unread.state == .needsYou)
    unread.setFixtureStatus(.failed("boom"))
    #expect(unread.state == .needsYou) // a pending request still wins
    idle.setFixtureStatus(.failed("boom"))
    #expect(idle.state == .error)
    #expect([AgentState.idle, .needsYou, .working].sorted() == [.needsYou, .working, .idle])
}

@MainActor
@Test func pendingPermissionResolves() async {
    let s = AgentSession.fixture(record: rec(), updates: [])
    let req = RequestPermissionRequest(sessionId: "s", toolCall: ToolCallFields(toolCallId: "x", title: "Run ls"),
                                       options: [PermissionOption(optionId: "ok", name: "Allow", kind: .allowOnce),
                                                 PermissionOption(optionId: "no", name: "Reject", kind: .rejectOnce)])
    var seen: PendingRequest?
    s.onPending = { _, p in seen = p }
    let task = Task { await s.waitFor(.permission(req), toolCallId: "x") }
    while seen == nil { await Task.yield() }
    #expect(s.state == .needsYou)
    #expect(seen?.summary == "Run ls")
    s.rejectPermission(seen!.id)
    let r = await task.value
    if case .permission(.selected(let id)) = r { #expect(id == "no") } else { Issue.record("expected selection") }
    #expect(s.pending.isEmpty)
}

@MainActor
@Test func planAndUsageAndMode() {
    let s = AgentSession.fixture(record: rec(), updates: [
        SessionUpdate(json: ["sessionUpdate": "plan", "entries": [
            ["content": "a", "priority": "high", "status": "completed"],
            ["content": "b", "priority": "low", "status": "in_progress"],
        ]]),
        SessionUpdate(json: ["sessionUpdate": "usage_update", "used": 50, "size": 200, "cost": ["amount": 1.25, "currency": "USD"]]),
        SessionUpdate(json: ["sessionUpdate": "current_mode_update", "currentModeId": "plan"]),
        SessionUpdate(json: ["sessionUpdate": "session_info_update", "title": "Better title"]),
    ])
    #expect(s.plan.count == 2)
    #expect(s.usage?.fraction == 0.25)
    #expect(s.cost == 1.25)
    #expect(s.currentModeId == "plan")
    #expect(s.title == "Better title")
}

@MainActor
@Test func resumedSubagentKeepsItsRow() {
    let s = AgentSession.fixture(record: rec(), updates: [
        SessionUpdate(json: ["sessionUpdate": "subagent_update", "sessionId": "abc", "title": "Explore",
                             "description": "list files", "state": ["state": "idle", "stopReason": "end_turn"]]),
    ])
    #expect(s.children.count == 1)
    s.handle(SessionUpdate(json: ["sessionUpdate": "subagent_update", "sessionId": "abc:generation:2",
                                  "title": "Explore", "description": "now count them",
                                  "state": ["state": "running"]]))
    #expect(s.children.count == 1)
    #expect(s.children[0].sessionId == "abc:generation:2")
    #expect(s.children[0].subagentTask == "now count them")
    #expect(s.children[0].isWorking)
    s.handle(SessionUpdate(json: ["sessionUpdate": "subagent_update", "sessionId": "abc:generation:2",
                                  "state": ["state": "idle", "stopReason": "end_turn"]]))
    #expect(s.children.count == 1)
    #expect(!s.children[0].isWorking)
}

@MainActor
@Test func subagentUpdateWireFormat() {
    let s = AgentSession.fixture(record: rec(), updates: [
        SessionUpdate(json: ["sessionUpdate": "subagent_update", "sessionId": "c1", "title": "Explore",
                             "description": "list files", "state": ["state": "running"]]),
    ])
    #expect(s.children.count == 1)
    #expect(s.children[0].subagentTask == "list files")
    #expect(s.children[0].isWorking)
    s.handle(SessionUpdate(json: ["sessionUpdate": "subagent_update", "sessionId": "c1", "title": "Explore",
                                  "state": ["state": "idle", "stopReason": "end_turn"]]))
    #expect(s.children.count == 1)
    #expect(s.children[0].subagentState == "idle")
    #expect(!s.children[0].isWorking)
}

@MainActor
@Test func subagentStartAddsToolRowToParentThread() {
    let s = AgentSession.fixture(record: rec(), updates: [
        SessionUpdate(json: ["sessionUpdate": "subagent_update", "sessionId": "c1", "title": "Explore",
                             "description": "list files", "state": ["state": "running"]]),
    ])
    #expect(s.entries.compactMap(\.toolCallId) == ["subagent-c1"])
    #expect(s.tools["subagent-c1"]?.toolName == "Agent")
    #expect(s.tools["subagent-c1"]?.title == "Explore")
    #expect(s.tools["subagent-c1"]?.status == .inProgress)
    s.handle(SessionUpdate(json: ["sessionUpdate": "subagent_update", "sessionId": "c1",
                                  "state": ["state": "idle", "stopReason": "end_turn"]]))
    #expect(s.entries.compactMap(\.toolCallId).count == 1)
    #expect(s.tools["subagent-c1"]?.status == .completed)
}

@MainActor
@Test func subagentLabelPrefersTitleOverPrompt() {
    let s = AgentSession.fixture(record: rec(), updates: [
        SessionUpdate(json: ["sessionUpdate": "subagent_spawned", "subagentSessionId": "c1", "task": "List the files\nin /tmp"]),
    ])
    #expect(s.children[0].subagentLabel == "List the files")
    s.handle(SessionUpdate(json: ["sessionUpdate": "subagent_spawned", "subagentSessionId": "c1",
                                  "name": "List files in /tmp", "task": "List the files\nin /tmp"]))
    s.handle(SessionUpdate(json: ["sessionUpdate": "subagent_update", "sessionId": "c1", "title": "List files in /tmp",
                                  "state": ["state": "running"]]))
    #expect(s.children[0].subagentLabel == "List files in /tmp")
    #expect(s.tools["subagent-c1"]?.title == "List files in /tmp")
}

@MainActor
@Test func subagentsNestAndBubbleNeedsYou() {
    let s = AgentSession.fixture(record: rec(), updates: [
        SessionUpdate(json: ["sessionUpdate": "subagent_spawned", "subagentSessionId": "child-1", "name": "Explore", "task": "find"]),
    ])
    #expect(s.children.count == 1)
    #expect(s.children[0].subagentName == "Explore")
    #expect(s.children[0].isSubagent)
    s.children[0].addFixturePending(.form(GenericForm(request: ElicitationRequest(json: ["mode": "form", "message": "x"]))))
    #expect(s.state == .needsYou)
    #expect(s.allPending.count == 1)
    #expect(s.hasPending)
    #expect(s.firstPending?.0 === s.children[0])
}

@MainActor
@Test func nestedSubagentsCountAtEveryDepth() {
    let s = AgentSession.fixture(record: rec(), updates: [
        SessionUpdate(json: ["sessionUpdate": "subagent_spawned", "subagentSessionId": "review", "name": "Review", "task": "r"]),
    ])
    let review = s.children[0]
    let helper = review.child(for: "migrations", name: "Check migrations", task: "m")!
    #expect(s.children.count == 1)
    #expect(s.descendants.map(\.depth) == [1, 2])
    #expect(s.descendants.map(\.session.id) == [review.id, helper.id])
    #expect(s.descendant(id: helper.id) === helper)
    #expect(s.runningSubagents.count == 2)
    review.subagentState = "completed"
    #expect(s.runningSubagents.map(\.id) == [helper.id])
}

// MARK: - LineDiff

func apply(_ lines: [DiffLine]) -> (old: [String], new: [String]) {
    (lines.filter { $0.kind != .added }.map(\.text), lines.filter { $0.kind != .removed }.map(\.text))
}

@Test func lineDiffReconstructsBothSides() {
    let cases: [(String, String)] = [
        ("", "a\nb"), ("a\nb", ""), ("a\nb\nc", "a\nb\nc"), ("a\nb\nc\nd", "a\nx\nc\ny\nd\nz"),
        ("1\n2\n3\n4\n5\n6", "6\n5\n4\n3\n2\n1"), ("a\na\nb\na", "a\nb\na\na"),
    ]
    for (o, n) in cases {
        let d = LineDiff.diff(old: o, new: n)
        let (ro, rn) = apply(d)
        #expect(ro == LineDiff.lines(o))
        #expect(rn == LineDiff.lines(n))
    }
    let d = LineDiff.diff(old: "a\nb\nc\n", new: "a\nB\nc\n")
    #expect(LineDiff.stats(d) == (1, 1))
    #expect(d.first { $0.kind == .added }?.newLine == 2)
}

@Test func lineDiffHunks() {
    let old = (1...30).map(String.init).joined(separator: "\n")
    var newLines = (1...30).map(String.init)
    newLines[4] = "five"
    newLines[24] = "twentyfive"
    let h = LineDiff.hunks(LineDiff.diff(old: old, new: newLines.joined(separator: "\n")), context: 2)
    #expect(h.count == 2)
    #expect(h[0].oldStart == 3)
    #expect(h[0].lines.count == 6)
}
