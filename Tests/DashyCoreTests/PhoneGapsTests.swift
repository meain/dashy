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

    @Test func snoozeHidesTheCardUntilAPresetAndUnsnoozeWakesIt() async throws {
        let (store, s, h) = live()
        let m = try await h.handle("snooze", args(s, ["until": "message"]))
        #expect(m["snoozed"]?["kind"]?.stringValue == "message" && store.snoozed.count == 1)
        let t = try await h.handle("snooze", args(s, ["until": "tomorrow"]))
        #expect(t["snoozed"]?["kind"]?.stringValue == "date" && t["snoozed"]?["until"]?.stringValue != nil)
        _ = try await h.handle("unsnooze", args(s))
        #expect(store.snoozed.isEmpty && RemoteJSON.card(s, handler: h)["snoozed"] == nil)
        await #expect(throws: ControlError.self) { _ = try await h.handle("snooze", args(s, ["until": "whenever"])) }
        await #expect(throws: ControlError.self) { _ = try await h.handle("snooze", args(s, ["until": "2001-01-01T00:00:00Z"])) }
    }

    @Test func snoozeUntilReadsPresetsAndDurations() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(try ControlHandler.snoozeUntil("1h", now: now) == .date(now.addingTimeInterval(3600)))
        #expect(try ControlHandler.snoozeUntil("90m", now: now) == .date(now.addingTimeInterval(5400)))
        #expect(try ControlHandler.snoozeUntil("done", now: now) == .done)
        #expect(try ControlHandler.snoozeUntil("monday", now: now) == .date(SnoozeUntil.nextMonday(from: now)))
        #expect(throws: ControlError.self) { try ControlHandler.snoozeUntil("0h", now: now) }
    }

    @Test func queuedMessagesAreFlaggedAndUnqueueTakesOneBack() async throws {
        let (_, s, h) = live()
        s.send("running")
        s.send("a")
        s.send("b")
        let a = try #require(s.entries.last { $0.kind == .user && $0.text == "a" })
        let b = try #require(s.entries.last { $0.kind == .user && $0.text == "b" })
        let run = try #require(s.entries.first { $0.kind == .user && $0.text == "running" })
        #expect(RemoteJSON.entry(0, a, in: s)["queued"]?.boolValue == true)
        #expect(RemoteJSON.entry(0, run, in: s)["queued"] == nil)
        // Edit/Remove hand back the text and leave the other one queued.
        let r = try await h.handle("unqueue", args(s, ["entry": .string(a.id)]))
        #expect(r["text"]?.stringValue == "a")
        #expect(!s.entries.contains { $0.id == a.id } && s.queuedEntryIds == [b.id])
        // Gone already, or never queued: refused.
        await #expect(throws: ControlError.self) { _ = try await h.handle("unqueue", args(s, ["entry": .string(a.id)])) }
        await #expect(throws: ControlError.self) { _ = try await h.handle("unqueue", args(s, ["entry": .string(run.id)])) }
        await #expect(throws: ControlError.self) { _ = try await h.handle("unqueue", args(s)) }
    }
}
