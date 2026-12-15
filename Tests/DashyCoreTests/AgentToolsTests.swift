import Foundation
import Testing
@testable import DashyCore

@MainActor
private func makeStore(_ titles: [String]) -> (AgentStore, [AgentSession]) {
    let store = AgentStore(persistence: nil)
    let sessions = titles.map { AgentSession(record: AgentRecord(title: $0, cwd: "/tmp", projectPath: "/tmp")) }
    store.load(fixtures: sessions)
    return (store, sessions)
}

@Suite(.serialized) @MainActor struct AgentToolsTests {
    @Test func reviewCommitPicksAKnownCommitOnly() async throws {
        let dir = tempDir("review-pick")
        try sh("jj", ["git", "init"], dir)
        try write(dir, "a.txt", "1\n")
        try sh("jj", ["describe", "-m", "first"], dir)
        try sh("jj", ["new"], dir)
        try write(dir, "b.txt", "2\n")
        try sh("jj", ["describe", "-m", "second"], dir)
        try sh("jj", ["new"], dir)
        let store = AgentStore(persistence: nil)
        let s = AgentSession(record: AgentRecord(title: "A", cwd: dir, projectPath: dir))
        store.load(fixtures: [s])
        var shown: (String, String)?
        store.onShowCommit = { _, repo, commit in shown = (repo, commit) }
        let h = ControlHandler(store: store)
        let me: JSONValue = ["agent": .string(s.id.uuidString)]
        let log = try await JJ(root: dir).log(revset: nil)
        let first = try #require(log.first { $0.subject == "first" })

        // A prefix of the change id is enough.
        let r = try await h.handle("review.show", me.setting("commit", .string(String(first.id.prefix(6)))))
        #expect(r["subject"]?.stringValue == "first")
        #expect(shown?.1 == first.id)
        #expect(shown?.0 == (VCSDetector.root(of: dir)?.root ?? dir))

        shown = nil
        await #expect(throws: ControlError.self) { _ = try await h.handle("review.show", me.setting("commit", "zzzzzz")) }
        await #expect(throws: ControlError.self) { _ = try await h.handle("review.show", me.setting("commit", "")) }
        #expect(shown == nil)
    }

    @Test func statusAndWidgetsThroughTheHandler() async throws {
        let (store, sessions) = makeStore(["One"])
        let h = ControlHandler(store: store)
        let me: JSONValue = ["agent": .string(sessions[0].id.uuidString)]

        _ = try await h.handle("status", me.setting("text", "Running tests").setting("progress", 0.25))
        // Idle agents don't show a status that wasn't kept.
        #expect(sessions[0].record.statusLine?.text == "Running tests")
        #expect(sessions[0].visibleStatus == nil)
        _ = try await h.handle("status", me.setting("text", "Done").setting("keep", true))
        #expect(sessions[0].visibleStatus?.text == "Done")
        _ = try await h.handle("status", me.setting("text", ""))
        #expect(sessions[0].record.statusLine == nil)

        let blocks: JSONValue = [
            ["type": "progress", "label": "Orgs", "value": 0.5],
            ["type": "table", "columns": ["org", "state"], "rows": [["acme", "failed"], ["globex", 3]]],
            ["type": "buttons", "buttons": [["label": "Retry", "action": "retry the failed ones"]]],
        ]
        _ = try await h.handle("widget.set", me.setting("id", "mig").setting("title", "Migration").setting("blocks", blocks))
        let w = try #require(sessions[0].record.widgets?.first)
        #expect(w.blocks.count == 3)
        #expect(w.blocks[0].fraction == 0.5)
        #expect(w.blocks[1].rows?[1] == ["globex", "3"])

        _ = try await h.handle("widget.patch", me.setting("id", "mig").setting("blocks", [["index": 0, "block": ["type": "progress", "value": 0.9]]]))
        #expect(sessions[0].record.widgets?.first?.blocks[0].fraction == 0.9)
        await #expect(throws: ControlError.self) {
            _ = try await h.handle("widget.patch", me.setting("id", "mig").setting("blocks", [["index": 7, "block": ["type": "markdown", "text": "x"]]]))
        }

        let listed = try await h.handle("widget.ls", me)
        #expect(listed.arrayValue?.count == 1)
        _ = try await h.handle("widget.rm", me.setting("id", "mig"))
        #expect(sessions[0].record.widgets == nil)
        await #expect(throws: ControlError.self) { _ = try await h.handle("widget.rm", me.setting("id", "mig")) }
    }

    @Test func widgetInputIsValidated() async throws {
        let (store, sessions) = makeStore(["One"])
        let h = ControlHandler(store: store)
        let me: JSONValue = ["agent": .string(sessions[0].id.uuidString)]
        for bad: JSONValue in [
            [["type": "script", "text": "x"]],
            [["type": "progress", "label": "no value"]],
            [["type": "buttons", "buttons": [["label": "x"]]]],
            [["type": "markdown", "text": .string(String(repeating: "a", count: WidgetLimits.textLength + 1))]],
            [],
        ] {
            await #expect(throws: ControlError.self) { _ = try await h.handle("widget.set", me.setting("id", "w").setting("blocks", bad)) }
        }
        for i in 0..<WidgetLimits.widgetsPerAgent {
            _ = try await h.handle("widget.set", me.setting("id", .string("w\(i)")).setting("blocks", [["type": "markdown", "text": "hi"]]))
        }
        await #expect(throws: ControlError.self) {
            _ = try await h.handle("widget.set", me.setting("id", "extra").setting("blocks", [["type": "markdown", "text": "hi"]]))
        }
        // Replacing an existing id still works at the limit.
        _ = try await h.handle("widget.set", me.setting("id", "w0").setting("blocks", [["type": "markdown", "text": "again"]]))
    }

    @Test func inlineWidgetIsValidatedAndNotStored() async throws {
        let (store, sessions) = makeStore(["One"])
        let h = ControlHandler(store: store)
        let me: JSONValue = ["agent": .string(sessions[0].id.uuidString)]
        let blocks: JSONValue = [["type": "stats", "items": [["text": "ok", "value": "3"]]], ["type": "markdown", "text": "hi"]]
        let r = try await h.handle("widget.show", me.setting("title", "Run").setting("blocks", blocks))
        #expect(r["shown"]?.intValue == 2)
        #expect(sessions[0].record.widgets == nil)
        await #expect(throws: ControlError.self) {
            _ = try await h.handle("widget.show", me.setting("blocks", [["type": "script", "text": "x"]]))
        }
        await #expect(throws: ControlError.self) { _ = try await h.handle("widget.show", me.setting("blocks", [])) }
        // The transcript redraws it from the tool call's own input.
        var t = ToolCallState(id: "x", title: "widget_show")
        let before = t
        t.toolName = "mcp__dashy__widget_show"
        t.rawInput = ["title": "Run", "blocks": blocks]
        #expect(t.inlineWidget?.blocks.count == 2)
        #expect(t != before)
        // The phone gets the widget with the tool row.
        let wire = RemoteJSON.tool(t)
        #expect(wire["widget"]?["blocks"]?.arrayValue?.count == 2)
        t.toolName = "mcp__dashy__widget_set"
        #expect(RemoteJSON.tool(t)["widget"] == nil)
        #expect(t.inlineWidget == nil)
    }

    @Test func showFileAddsAFileWidget() async throws {
        let (store, sessions) = makeStore(["One"])
        let h = ControlHandler(store: store)
        let me: JSONValue = ["agent": .string(sessions[0].id.uuidString)]
        let path = "/tmp/dashy-tools-\(UUID().uuidString.prefix(6)).md"
        try "# Report".write(toFile: path, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: path) }
        var opened: String?
        store.onOpen = { _, t in opened = t }
        _ = try await h.handle("file.show", me.setting("path", .string(path)))
        #expect(sessions[0].record.widgets?.first?.blocks.first?.path == path)
        #expect(opened == "widgets")
        await #expect(throws: ControlError.self) { _ = try await h.handle("file.show", me.setting("path", "/tmp/definitely-missing-file.md")) }
    }

    @Test func openFileAndShowCommentReachTheFilesTab() async throws {
        let dir = tempDir("open-file")
        try sh("jj", ["git", "init"], dir)
        try write(dir, "a.txt", "one\ntwo\nthree\n")
        try write(dir, "page.html", "<h1>map</h1>")
        let store = AgentStore(persistence: nil)
        let s = AgentSession(record: AgentRecord(title: "A", cwd: dir, projectPath: dir))
        store.load(fixtures: [s])
        var got: (String, String, Int?, Int?)?
        store.onOpenCode = { _, repo, path, line, end in got = (repo, path, line, end) }
        let h = ControlHandler(store: store)
        let me: JSONValue = ["agent": .string(s.id.uuidString)]
        let root = VCSDetector.root(of: dir)?.root ?? dir

        // A file with lines, then a file without (an HTML page the agent wrote), by absolute path too.
        let r = try await h.handle("code.open", me.setting("path", "a.txt").setting("line", 2).setting("end_line", 3))
        #expect(r["path"]?.stringValue == "a.txt")
        #expect(got?.0 == root && got?.1 == "a.txt" && got?.2 == 2 && got?.3 == 3)
        _ = try await h.handle("code.open", me.setting("path", .string(dir + "/page.html")))
        #expect(got?.1 == "page.html" && got?.2 == nil)

        got = nil
        await #expect(throws: ControlError.self) { _ = try await h.handle("code.open", me.setting("path", "missing.txt")) }
        await #expect(throws: ControlError.self) { _ = try await h.handle("code.open", me.setting("path", "a.txt").setting("line", 99)) }
        await #expect(throws: ControlError.self) { _ = try await h.handle("code.open", me.setting("path", "/etc/hosts")) }
        #expect(got == nil)

        // A comment the agent left takes you to its lines.
        let c = try await h.handle("comment.add", me.setting("path", "a.txt").setting("line", 1).setting("end_line", 2).setting("text", "look"))
        got = nil
        let shown = try await h.handle("comment.show", me.setting("id", c["id"] ?? ""))
        #expect(shown["path"]?.stringValue == "a.txt")
        #expect(got?.1 == "a.txt" && got?.2 == 1 && got?.3 == 2)
        await #expect(throws: ControlError.self) { _ = try await h.handle("comment.show", me.setting("id", "nope")) }
    }

    @Test func notifyAndOpenReachTheApp() async throws {
        let (store, sessions) = makeStore(["One"])
        let h = ControlHandler(store: store)
        let me: JSONValue = ["agent": .string(sessions[0].id.uuidString)]
        var got: (String, String, String)?
        store.onNotify = { _, t, b, l in got = (t, b, l) }
        _ = try await h.handle("notify", me.setting("body", "Look").setting("level", "warn"))
        #expect(got?.0 == "One" && got?.1 == "Look" && got?.2 == "warn")
        await #expect(throws: ControlError.self) { _ = try await h.handle("notify", me) }
        await #expect(throws: ControlError.self) { _ = try await h.handle("open", me.setting("target", "settings")) }
    }

    @Test func commentRepliesLandOnTheThread() async throws {
        let (store, sessions) = makeStore(["One", "Two"])
        let h = ControlHandler(store: store)
        let mine: JSONValue = ["agent": .string(sessions[0].id.uuidString)]
        let anchor = CommentAnchor(path: "a.go", startLine: 3, endLine: 3, onOldSide: false, change: nil, commitId: nil, changeSubject: nil,
                                   quoted: ["x := 1"], repoRoot: nil)
        var c = ReviewComment(agentId: sessions[0].id, anchor: anchor, body: "Why not a constant?")
        c.state = .sent
        store.addComment(c)
        var other = ReviewComment(agentId: sessions[1].id, anchor: anchor, body: "Other agent's")
        other.state = .sent
        store.addComment(other)

        let prompt = ReviewPrompt.build([c], replyTool: true)
        #expect(prompt.contains("[comment \(c.shortId)]") && prompt.contains("reply_to_comment"))
        #expect(!ReviewPrompt.build([c]).contains("reply_to_comment"))

        let listed = try await h.handle("comment.ls", mine)
        #expect(listed.arrayValue?.count == 1 && listed[0]?["id"]?.stringValue == c.shortId)

        _ = try await h.handle("comment.reply", mine.setting("id", .string("[\(c.shortId)]")).setting("text", "Done, now a const."))
        let stored = try #require(store.comments(for: sessions[0].id).first)
        #expect(stored.replies.last?.author == "Claude" && stored.replies.last?.text == "Done, now a const.")
        #expect(stored.state == .sent)

        // Another agent's comment is out of reach, and so is a made-up id.
        await #expect(throws: ControlError.self) {
            _ = try await h.handle("comment.reply", mine.setting("id", .string(other.shortId)).setting("text", "hi"))
        }
        await #expect(throws: ControlError.self) { _ = try await h.handle("comment.reply", mine.setting("id", "zzzz").setting("text", "hi")) }
        await #expect(throws: ControlError.self) { _ = try await h.handle("comment.reply", mine.setting("id", .string(c.shortId)).setting("text", " ")) }
    }

    // MARK: MCP server

    private func server(_ log: LockedLog) -> MCPServer {
        MCPServer(agentId: "AGENT-1") { cmd, args in
            log.add(cmd, args)
            return cmd == "start" ? ["id": "NEW-1", "title": "T"] : ["ok": true]
        }
    }

    @Test func mcpInitializeAndList() async throws {
        let s = server(LockedLog())
        let ini = try #require(await s.handle(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-06-18"]]))
        #expect(ini["result"]?["serverInfo"]?["name"]?.stringValue == "dashy")
        #expect(await s.handle(["jsonrpc": "2.0", "method": "notifications/initialized"]) == nil)
        let list = try #require(await s.handle(["jsonrpc": "2.0", "id": 2, "method": "tools/list"]))
        let names = list["result"]?["tools"]?.arrayValue?.compactMap { $0["name"]?.stringValue } ?? []
        #expect(names.contains("widget_set") && names.contains("set_status") && names.count == MCPServer.tools.count)
        // Nothing that grants permissions or deletes.
        #expect(!names.contains { ["approve", "deny", "delete", "archive"].contains($0) })
        #expect(try #require(await s.handle(["jsonrpc": "2.0", "id": 3, "method": "nope"]))["error"]?["code"]?.intValue == -32601)
    }

    @Test func mcpSendAgentMessageNamesTheSenderAndRefusesSelf() async throws {
        let log = LockedLog()
        let s = server(log)
        func call(_ name: String, _ args: JSONValue) async throws -> JSONValue {
            try #require(await s.handle(["jsonrpc": "2.0", "id": 9, "method": "tools/call", "params": ["name": .string(name), "arguments": args]]))
        }
        let r = try await call("send_agent_message", ["agent": "other", "text": "please rebase"])
        #expect(r["result"]?["isError"]?.boolValue == false)
        let (cmd, args) = try #require(log.last)
        #expect(cmd == "send" && args["agent"]?.stringValue == "other")
        let text = try #require(args["text"]?.stringValue)
        #expect(text.contains("AGENT-1") && text.hasSuffix("please rebase"))
        // The target is the `agent` argument; it never leaks in as the caller.
        #expect(args["interrupt"] == nil)

        // Messaging yourself, by id or id prefix, or sending nothing, is an error.
        for bad: JSONValue in [["agent": "AGENT-1", "text": "x"], ["agent": "agent", "text": "x"], ["agent": "other", "text": "  "], ["text": "x"]] {
            #expect(try await call("send_agent_message", bad)["result"]?["isError"]?.boolValue == true)
        }
    }

    @Test func mcpSnoozeMapsToControl() async throws {
        let log = LockedLog()
        let s = server(log)
        func call(_ name: String, _ args: JSONValue) async throws -> JSONValue {
            try #require(await s.handle(["jsonrpc": "2.0", "id": 9, "method": "tools/call", "params": ["name": .string(name), "arguments": args]]))
        }
        _ = try await call("snooze", ["until": "3h"])
        var (cmd, args) = try #require(log.last)
        #expect(cmd == "snooze" && args["until"]?.stringValue == "3h" && args["agent"]?.stringValue?.isEmpty == false)
        _ = try await call("snooze", ["until": "tomorrow", "agent": "abcd"])
        (cmd, args) = try #require(log.last)
        #expect(args["agent"]?.stringValue == "abcd")
        let bad = try await call("snooze", [:])
        #expect(bad["result"]?["isError"]?.boolValue == true)
        _ = try await call("unsnooze", [:])
        (cmd, args) = try #require(log.last)
        #expect(cmd == "unsnooze")
    }

    @Test func mcpNewAgentMapsToStart() async throws {
        let log = LockedLog()
        let s = server(log)
        func call(_ args: JSONValue) async throws -> JSONValue {
            try #require(await s.handle(["jsonrpc": "2.0", "id": 9, "method": "tools/call", "params": ["name": "new_agent", "arguments": args]]))
        }
        let r = try await call(["prompt": "do it", "project": "/tmp", "isolation": "jj", "model": "opus", "title": "T", "tag": "planner-task", "at": "+1m",
                                "budget": 2.5, "budget_minutes": 30, "attach": ["/tmp/a.txt"]])
        #expect(r["result"]?["isError"]?.boolValue == false)
        let (cmd, args) = try #require(log.last)
        #expect(cmd == "start" && args["prompt"]?.stringValue == "do it" && args["project"]?.stringValue == "/tmp")
        #expect(args["isolation"]?.stringValue == "jj" && args["model"]?.stringValue == "opus" && args["title"]?.stringValue == "T")
        #expect(args["at"]?.stringValue == "+1m" && args["budget"]?.doubleValue == 2.5 && args["budgetMinutes"]?.intValue == 30)
        #expect(args["attachments"]?.arrayValue?.first?.stringValue == "/tmp/a.txt" && args["agent"] == nil)
        #expect(args["tag"]?.stringValue == "planner-task")
        #expect(args["plan"]?.boolValue == false && args["afterFree"]?.boolValue == false)

        let d = try await call(["prompt": "x", "after_free": true])
        #expect(d["result"]?["isError"]?.boolValue == false)
        #expect(try #require(log.last).1["afterFree"]?.boolValue == true)
        #expect(try #require(log.last).1["project"]?.stringValue == FileManager.default.currentDirectoryPath)

        // resume needs no prompt; wait follows start with a wait on the new id.
        let rs = try await call(["resume": "abc-123", "project": "/tmp"])
        #expect(rs["result"]?["isError"]?.boolValue == false)
        #expect(try #require(log.last).1["resume"]?.stringValue == "abc-123")
        let w = try await call(["prompt": "x", "wait": true, "timeout": 5])
        #expect(w["result"]?["isError"]?.boolValue == false)
        let last = try #require(log.last)
        #expect(last.0 == "wait" && last.1["timeout"]?.doubleValue == 5 && last.1["agent"]?.stringValue == "NEW-1")
        for bad: JSONValue in [["resume": "abc", "plan": true], ["prompt": "x", "wait": true, "at": "+1m"]] {
            #expect(try await call(bad)["result"]?["isError"]?.boolValue == true)
        }

        // No prompt, or two of plan/after_free/at, is an error.
        for bad: JSONValue in [["prompt": "  "], [:], ["prompt": "x", "plan": true, "at": "+1m"], ["prompt": "x", "plan": true, "after_free": true]] {
            #expect(try await call(bad)["result"]?["isError"]?.boolValue == true)
        }
    }

    @Test func mcpToolCallsAreScopedToTheAgent() async throws {
        let log = LockedLog()
        let s = server(log)
        func call(_ name: String, _ args: JSONValue) async throws -> JSONValue {
            try #require(await s.handle(["jsonrpc": "2.0", "id": 9, "method": "tools/call", "params": ["name": .string(name), "arguments": args]]))
        }
        // A model can't aim a self tool at another agent by passing an `agent` argument.
        let r = try await call("set_status", ["text": "hi", "agent": "someone-else"])
        #expect(r["result"]?["isError"]?.boolValue == false)
        let (cmd, args) = try #require(log.last)
        #expect(cmd == "status" && args["agent"]?.stringValue == "AGENT-1" && args["text"]?.stringValue == "hi")

        _ = try await call("show_agent", ["agent": "other", "tail": 500])
        #expect(log.last?.1["agent"]?.stringValue == "other" && log.last?.1["tail"]?.intValue == 20)

        let bad = try await call("unknown_tool", [:])
        #expect(bad["result"]?["isError"]?.boolValue == true)
    }

    @Test func toolsConfigNamesTheAgentAndSocket() {
        let id = UUID()
        let t = DashyMCP.tools(agentId: id, cli: "/x/dashy-cli", socket: "/tmp/s.sock")
        #expect(t.servers.count == 1)
        #expect(t.servers[0]["command"]?.stringValue == "/x/dashy-cli")
        #expect(t.servers[0]["args"]?[0]?.stringValue == "mcp")
        let env = t.servers[0]["env"]?.arrayValue?.reduce(into: [String: String]()) { $0[$1["name"]?.stringValue ?? ""] = $1["value"]?.stringValue } ?? [:]
        #expect(env["DASHY_AGENT_ID"] == id.uuidString && env["DASHY_CONTROL_SOCKET"] == "/tmp/s.sock")
        #expect(t.meta?["jetbrains"]?["air"]?["customInstructions"]?.stringValue?.contains("set_status") == true)
        #expect(DashyMCP.tools(agentId: id, cli: nil).servers.isEmpty)
    }

    @Test func sessionsLoadTheBundledPluginAndKeepEnv() throws {
        // `swift test` runs from the repo root, so Plugin/ is found from the working directory.
        let path = try #require(DashyMCP.pluginPath())
        #expect(FileManager.default.fileExists(atPath: path + "/skills/dashy/SKILL.md"))
        let t = DashyMCP.tools(agentId: UUID(), cli: "/x/dashy-cli", socket: "/tmp/s.sock")
        let plugin = t.meta?["claudeCode"]?["options"]?["plugins"]?[0]
        #expect(plugin?["type"]?.stringValue == "local" && plugin?["path"]?.stringValue == path)
        // The project env is added next to the plugin, not over it.
        let out = ProjectEnv.apply(["FOO": "1"], to: t)
        #expect(out.meta?["claudeCode"]?["options"]?["env"]?["FOO"]?.stringValue == "1")
        #expect(out.meta?["claudeCode"]?["options"]?["plugins"]?[0]?["path"]?.stringValue == path)
        #expect(out.meta?["jetbrains"]?["air"]?["customInstructions"]?.stringValue?.contains("dashy` skill") == true)
    }
}

private final class LockedLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [(String, JSONValue)] = []
    func add(_ c: String, _ a: JSONValue) { lock.lock(); items.append((c, a)); lock.unlock() }
    var last: (String, JSONValue)? { lock.lock(); defer { lock.unlock() }; return items.last }
}
