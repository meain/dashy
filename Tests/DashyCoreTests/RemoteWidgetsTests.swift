import Foundation
import Testing
@testable import DashyCore

/// The phone's widgets and quick ask: the JSON shapes, the live `widgets` event, `widget.check` and the
/// quick-ask job states (with a canned helper, no adapter).
@Suite(.serialized) @MainActor struct RemoteWidgetsTests {
    typealias Phone = RemotePublishTests.Phone

    static func widget() throws -> AgentWidget {
        try AgentWidget.parse(id: "deploy", title: "Deploy", blocks: [
            ["type": "progress", "label": "Rollout", "value": 0.5],
            ["type": "checklist", "id": "todo", "notify": true, "items": ["build", ["text": "ship", "done": true]]],
            ["type": "steps", "items": [["text": "lint", "state": "passed"], ["text": "e2e", "state": "wip"]]],
            ["type": "markdown", "text": "intro\n- [ ] read logs\n- [x] page"],
            ["type": "buttons", "buttons": [["label": "Roll back", "action": "roll back now", "confirm": true],
                                            ["label": "Dash", "open": "https://example.com"]]],
            ["type": "table", "columns": ["a", "b"], "rows": [["1", "2"]]],
            ["type": "log", "lines": ["x", "y"], "max": 5],
            ["type": "metric", "label": "p95", "value": "120ms", "trend": [1, 2], "since": "2026-11-06T12:20:00+05:30"],
        ], summary: "half done", pin: true)
    }

    func phone(with w: AgentWidget) async throws -> (Phone, AgentSession) {
        let s = AgentSession(record: AgentRecord(title: "W", cwd: "/tmp/x", projectPath: "/tmp/x"))
        s.record.widgets = [w]
        return (try await RemotePublishTests().makePhone([s]), s)
    }

    @Test func blockShapes() throws {
        let w = try Self.widget()
        let j = RemoteJSON.widget(w, open: true)
        #expect(j["id"]?.stringValue == "deploy")
        #expect(j["title"]?.stringValue == "Deploy")
        #expect(j["pinned"]?.boolValue == true)
        #expect(j["summary"]?["text"]?.stringValue == "half done")
        let b = try #require(j["blocks"]?.arrayValue)
        #expect(b.count == 8)
        #expect(b[0]["type"]?.stringValue == "progress" && b[0]["fraction"]?.doubleValue == 0.5 && b[0]["index"]?.intValue == 0)
        #expect(b[1]["id"]?.stringValue == "todo" && b[1]["notify"]?.boolValue == true)
        #expect(b[1]["items"]?.arrayValue?[1]["done"]?.boolValue == true)
        #expect(b[1]["items"]?.arrayValue?[0]["done"] == nil)
        #expect(b[2]["items"]?.arrayValue?[0]["status"]?.stringValue == "done")
        #expect(b[2]["items"]?.arrayValue?[1]["status"]?.stringValue == "running")
        #expect(b[2]["items"]?.arrayValue?[1]["state"]?.stringValue == "wip")
        let btn = try #require(b[4]["buttons"]?.arrayValue)
        #expect(btn[0]["action"]?.stringValue == "roll back now" && btn[0]["confirm"]?.boolValue == true)
        #expect(btn[1]["open"]?.stringValue == "https://example.com" && btn[1]["confirm"]?.boolValue == false)
        #expect(b[5]["rows"]?.arrayValue?[0].arrayValue?.count == 2)
        #expect(b[6]["lines"]?.arrayValue?.count == 2 && b[6]["max"]?.intValue == 5)
        #expect(b[7]["trend"]?.arrayValue?.count == 2 && b[7]["since"] != nil)
    }

    @Test func cardSummary() async throws {
        var w = try Self.widget()
        w.blocks.removeAll { $0.type == "callout" }
        var r = AgentRecord(title: "W", cwd: "/tmp/x", projectPath: "/tmp/x")
        r.widgets = [w]
        let h = try #require(RemoteJSON.widgetSummary(r))
        #expect(h["text"]?.stringValue == "Deploy: half done")
        #expect(h["callout"]?.boolValue == false)
        #expect(h["progress"]?.doubleValue == 0.5)
        r.widgets = nil
        #expect(RemoteJSON.widgetSummary(r) == nil)
    }

    @Test func listCheckAndLiveEvent() async throws {
        var (p, s) = try await phone(with: try Self.widget())
        let list = try await p.call("widgets", ["agent": .string(s.id.uuidString)])
        #expect(list["widgets"]?.arrayValue?.count == 1)
        let opened = try await p.call("open", ["agent": .string(s.id.uuidString)])
        #expect(opened["widgets"]?.arrayValue?.first?["id"]?.stringValue == "deploy")

        // Tick "build" by block id: the store changes, and the agent is told (notify).
        _ = try await p.call("widget.check", ["agent": .string(s.id.uuidString), "widget": "deploy", "block": "todo", "index": 0, "on": true])
        #expect(s.record.widgets?.first?.blocks[1].items?[0].done == true)
        // Asking for the state it already has changes nothing.
        _ = try await p.call("widget.check", ["agent": .string(s.id.uuidString), "widget": "deploy", "block": 1, "index": 0, "on": true])
        #expect(s.record.widgets?.first?.blocks[1].items?[0].done == true)
        // A markdown checkbox, by line.
        _ = try await p.call("widget.check", ["agent": .string(s.id.uuidString), "widget": "deploy", "block": 3, "index": 1, "on": true])
        #expect(s.record.widgets?.first?.blocks[3].text == "intro\n- [x] read logs\n- [x] page")
        await #expect(throws: ControlError.self) {
            _ = try await p.call("widget.check", ["agent": .string(s.id.uuidString), "widget": "deploy", "block": 3, "index": 0, "on": true])
        }

        p.host.tick()
        let ev = try #require(p.frames.events("widgets").last)
        #expect(ev["agent"]?.stringValue == s.id.uuidString)
        #expect(ev["widgets"]?.arrayValue?.first?["blocks"]?.arrayValue?[3]["text"]?.stringValue?.contains("[x] read logs") == true)
        let before = p.frames.events("widgets").count
        p.host.tick()
        #expect(p.frames.events("widgets").count == before)
    }

    @Test func quickAskAnswerAndTask() async throws {
        var (p, _) = try await phone(with: try Self.widget())
        p.host.quickAsks.engine = { prepared, progress in
            progress(AgentStore.QuickProgress(answer: "Par", activity: "Searching"))
            if prepared.input.contains("Task:\nfix the bug") { return .agent(QuickStartPlan(projectPath: "/nowhere/listed", model: "opus")) }
            return .answer("Paris", sources: ["web"])
        }
        let r = try await p.call("quickask", ["text": "capital of France?"])
        #expect(r["state"]?.stringValue == "working")
        let id = try #require(r["id"]?.stringValue)
        for _ in 0..<300 where p.frames.events("quickask").last?["state"]?.stringValue != "answered" { try await Task.sleep(for: .milliseconds(10)) }
        let read = try await p.call("quickask.read", ["id": .string(id)])
        #expect(read["state"]?.stringValue == "answered")
        #expect(read["text"]?.stringValue == "Paris")
        #expect(read["sources"]?.arrayValue?.first?.stringValue == "web")
        #expect(p.frames.events("quickask").contains { $0["text"]?.stringValue == "Par" })

        let t = try await p.call("quickask", ["text": "fix the bug"])
        let tid = try #require(t["id"]?.stringValue)
        for _ in 0..<300 where p.frames.events("quickask").last?["state"]?.stringValue != "task" { try await Task.sleep(for: .milliseconds(10)) }
        let task = try await p.call("quickask.read", ["id": .string(tid)])
        #expect(task["task"]?["project"]?.stringValue == "/nowhere/listed")
        #expect(task["task"]?["model"]?.stringValue == "opus")
        // A project outside the phone's list is refused, as `start` does.
        let a = try await p.call("quickask.agent", ["id": .string(tid)])
        #expect(a["state"]?.stringValue == "starting")
        for _ in 0..<300 where p.frames.events("quickask").last?["state"]?.stringValue != "failed" { try await Task.sleep(for: .milliseconds(10)) }
        let failed = try await p.call("quickask.read", ["id": .string(tid)])
        #expect(failed["state"]?.stringValue == "failed")
        #expect(failed["error"] != nil)

        await #expect(throws: ControlError.self) { _ = try await p.call("quickask.read", ["id": "nope"]) }
    }
}
