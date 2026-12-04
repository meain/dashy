import Foundation
import Testing
@testable import DashyCore

/// The control commands the phone's newer screens use (`RemoteSession` checks and audits, then runs these).
@MainActor
@Suite struct PhoneGapsCommands {
    private func live(_ title: String = "Fix", prompts: [String] = ["hi"]) -> (AgentStore, AgentSession, ControlHandler) {
        var r = AgentRecord(title: title, cwd: "/tmp", projectPath: "/tmp")
        r.sessionId = "s-\(UUID().uuidString)"
        let s = AgentSession.fixture(record: r, updates: [], prompts: prompts)
        s.runtime = AgentRuntime(config: AdapterConfig(adapterPath: "/usr/bin/false", claudePath: nil, cwd: "/tmp", logName: "phone-gaps-test"))
        let store = AgentStore(persistence: nil)
        store.load(fixtures: [s])
        return (store, s, ControlHandler(store: store))
    }

    private func args(_ s: AgentSession, _ extra: [String: JSONValue] = [:]) -> JSONValue {
        var o: [String: JSONValue] = ["agent": .string(s.id.uuidString)]
        for (k, v) in extra { o[k] = v }
        return .object(o)
    }

    @Test func retrySendsTheFailedMessageOnceAndMetaSaysSo() async throws {
        let (_, s, h) = live()
        await #expect(throws: ControlError.self) { _ = try await h.handle("retry", args(s)) }
        s.setFixtureRetry(error: "API Error: 529 Overloaded", display: "do the thing")
        #expect(RemoteJSON.meta(s, handler: h)["canRetry"]?.boolValue == true)
        _ = try await h.handle("retry", args(s))
        #expect(s.entries.last { $0.kind == .user }?.text == "do the thing")
        #expect(RemoteJSON.meta(s, handler: h)["canRetry"]?.boolValue == false)
        await #expect(throws: ControlError.self) { _ = try await h.handle("retry", args(s)) }
    }

    @Test func continueOnlyOnAnInterruptedRow() async throws {
        let (_, s, h) = live()
        await #expect(throws: ControlError.self) { _ = try await h.handle("continue", args(s)) }
        let row = TranscriptEntry(kind: .error, text: "Adapter exited: boom. The running turn was interrupted.", turn: 1)
        s.addFixtureEntry(row)
        #expect(RemoteJSON.meta(s, handler: h)["continueEntry"]?.stringValue == row.id)
        _ = try await h.handle("continue", args(s))
        #expect(s.entries.last?.text == AgentSession.continuePrompt)
        #expect(RemoteJSON.meta(s, handler: h)["continueEntry"] == nil)
    }

    @Test func exportRendersTheChatWithTheMacsSwitches() async throws {
        let (_, s, h) = live("Fix: login/out", prompts: ["hello there"])
        s.addFixtureEntry(TranscriptEntry(kind: .thought, text: "secret thinking", turn: 1))
        let md = try await h.handle("export", args(s, ["format": "markdown", "thinking": false]))
        #expect(md["format"]?.stringValue == "markdown")
        #expect(md["name"]?.stringValue == "Fix  login out.md")
        let text = try #require(md["text"]?.stringValue)
        #expect(text.contains("hello there") && !text.contains("secret thinking"))
        let html = try await h.handle("export", args(s))
        #expect(html["name"]?.stringValue?.hasSuffix(".html") == true)
        #expect(html["text"]?.stringValue?.contains("secret thinking") == true)
    }

    @Test func pinAndUnreadChangeTheCard() async throws {
        let (store, s, h) = live()
        let pinned = try await h.handle("pin", args(s, ["on": true]))
        #expect(pinned["pinned"]?.boolValue == true && store.agents[0].record.isPinned)
        #expect(RemoteJSON.card(s, handler: h)["pinned"]?.boolValue == true)
        _ = try await h.handle("pin", args(s, ["on": false]))
        #expect(!s.record.isPinned)

        #expect(s.state == .idle)
        let u = try await h.handle("unread", args(s, ["on": true]))
        #expect(u["state"]?.stringValue == "done")
        let r = try await h.handle("unread", args(s, ["on": false]))
        #expect(r["state"]?.stringValue == "idle")
        s.send("busy now")
        await #expect(throws: ControlError.self) { _ = try await h.handle("unread", args(s, ["on": true])) }
    }
}
