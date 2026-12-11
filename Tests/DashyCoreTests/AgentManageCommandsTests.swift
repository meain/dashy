import Foundation
import Testing
@testable import DashyCore

private func configUpdate() -> SessionUpdate {
    SessionUpdate(json: ["sessionUpdate": "config_option_update", "configOptions": [
        ["id": "mode", "name": "Mode", "category": "mode", "type": "select", "currentValue": "acceptEdits", "options": [
            ["value": "default", "name": "Manual"], ["value": "acceptEdits", "name": "Accept edits"],
            ["value": "plan", "name": "Plan"], ["value": "auto", "name": "Auto"],
        ]],
        ["id": "model", "name": "Model", "category": "model", "type": "select", "currentValue": "opus", "options": [
            ["value": "default", "name": "Default"], ["value": "opus", "name": "Opus 5.5"], ["value": "sonnet", "name": "Sonnet 5.5"],
        ]],
    ]])
}

private func record(_ title: String) -> AgentRecord { AgentRecord(title: title, cwd: "/tmp/x", projectPath: "/tmp/x") }

/// A live fixture agent with two turns, plus an archived one.
@MainActor
private func makeStore() -> (AgentStore, AgentSession, AgentRecord) {
    let store = AgentStore(persistence: nil)
    let live = AgentSession.fixture(record: record("Live one"), updates: [configUpdate()], prompts: [])
    live.addFixtureEntry(TranscriptEntry(id: "user-1-aaaaaa", kind: .user, text: "first", turn: 1))
    live.addFixtureEntry(TranscriptEntry(id: "agent-1-bbbbbb", kind: .agent, text: "reply one", messageId: "m1", turn: 1))
    live.addFixtureEntry(TranscriptEntry(id: "user-2-cccccc", kind: .user, text: "second", turn: 2))
    live.addFixtureEntry(TranscriptEntry(id: "agent-2-dddddd", kind: .agent, text: "reply two", messageId: "m2", turn: 2))
    var old = record("Old archived chat")
    old.archived = true
    store.load(fixtures: [live], archived: [old])
    return (store, live, old)
}

@Suite(.serialized) @MainActor struct AgentManageCommandsTests {
    @Test func sendToAnArchivedAgentSaysSoAndSuggestsUnarchive() async throws {
        let (store, _, old) = makeStore()
        let h = ControlHandler(store: store)
        do {
            _ = try await h.handle("send", ["agent": "old archived", "text": "hi"])
            Issue.record("expected an archived error")
        } catch let e as ControlError {
            #expect(e.message.contains("is archived") && e.message.contains("unarchive \(old.id.uuidString.prefix(8))"))
        }
        // An unknown name keeps the old message.
        do {
            _ = try await h.handle("send", ["agent": "nothing like it", "text": "hi"])
            Issue.record("expected no match")
        } catch let e as ControlError {
            #expect(e.message.hasPrefix("No agent matches"))
        }
    }

    @Test func unarchiveBringsItBackAndRefusesLiveAgents() async throws {
        let (store, live, old) = makeStore()
        let h = ControlHandler(store: store)
        let r = try await h.handle("unarchive", ["agent": .string(String(old.id.uuidString.prefix(6)))])
        #expect(r["id"]?.stringValue == old.id.uuidString && r["state"]?.stringValue != "archived")
        #expect(store.archived.isEmpty && store.agents.contains { $0.id == old.id })
        do {
            _ = try await h.handle("unarchive", ["agent": .string(live.id.uuidString)])
            Issue.record("expected a not-archived error")
        } catch let e as ControlError {
            #expect(e.message.contains("isn't archived"))
        }
    }

    @Test func renameTrimsAndNeedsATitle() async throws {
        let (store, live, _) = makeStore()
        let h = ControlHandler(store: store)
        let r = try await h.handle("rename", ["agent": "live", "title": "  New name  "])
        #expect(r["title"]?.stringValue == "New name" && live.record.title == "New name")
        await #expect(throws: ControlError.self) { _ = try await h.handle("rename", ["agent": "new name", "title": "   "]) }
        _ = try await h.handle("rename", ["agent": "new name", "title": .string(String(repeating: "x", count: 300))])
        #expect(live.record.title.count == 200)
    }

    @Test func renameReachesArchivedAgentsButPrefersLiveOnes() async throws {
        let (store, live, old) = makeStore()
        let h = ControlHandler(store: store)
        let r = try await h.handle("rename", ["agent": "old archived", "title": "  Renamed old  "])
        #expect(r["state"]?.stringValue == "archived" && r["title"]?.stringValue == "Renamed old")
        #expect(store.archived.first?.title == "Renamed old" && live.record.title == "Live one")
        // "one" is in both titles now ("Live one", and the archived one after this rename): the live one wins.
        _ = try await h.handle("rename", ["agent": .string(old.id.uuidString), "title": "Archived one"])
        #expect(store.archived.first?.title == "Archived one")
        _ = try await h.handle("rename", ["agent": "one", "title": "Live two"])
        #expect(live.record.title == "Live two" && store.archived.first?.title == "Archived one")
        await #expect(throws: ControlError.self) { _ = try await h.handle("rename", ["agent": "archived one", "title": "  "]) }
        do {
            _ = try await h.handle("rename", ["agent": "nothing like it", "title": "x"])
            Issue.record("expected no match")
        } catch let e as ControlError {
            #expect(e.message.hasPrefix("No agent matches"))
        }
    }

    @Test func agentOptionsListsWhatNewAgentAccepts() async throws {
        let (store, _, _) = makeStore()
        let h = ControlHandler(store: store)
        let r = try await h.handle("agent.options", [:])
        let models = r["models"]?.arrayValue?.compactMap { $0["value"]?.stringValue } ?? []
        let modes = r["modes"]?.arrayValue?.compactMap { $0["value"]?.stringValue } ?? []
        #expect(models.contains("haiku") && modes.contains("plan") && !modes.contains("bypassPermissions"))
        #expect(r["efforts"]?.arrayValue?.isEmpty == false && r["defaults"] != nil)
        let q = try await h.handle("agent.options", ["query": "HAIK"])
        #expect(q["models"]?.arrayValue?.compactMap { $0["value"]?.stringValue } == ["haiku"])
    }

    @Test func setChecksValuesAgainstTheSharedListAndTheSession() async throws {
        let (store, live, _) = makeStore()
        let h = ControlHandler(store: store)
        await #expect(throws: ControlError.self) { _ = try await h.handle("set", ["agent": "live"]) }
        // Not in the shared list: refused before the session is asked.
        do {
            _ = try await h.handle("set", ["agent": "live", "model": "opuss"])
            Issue.record("expected an unknown-model error")
        } catch let e as ControlError {
            #expect(e.message.contains("Unknown model") && e.message.contains("haiku"))
        }
        // In the shared list but not offered by this session.
        do {
            _ = try await h.handle("set", ["agent": "live", "model": "haiku"])
            Issue.record("expected a not-available error")
        } catch let e as ControlError {
            #expect(e.message.contains("can't use model") && e.message.contains("sonnet"))
        }
        // The session has no effort option.
        await #expect(throws: ControlError.self) { _ = try await h.handle("set", ["agent": "live", "effort": "high"]) }
        // Valid values go through (the fixture has no adapter, so nothing actually changes).
        let r = try await h.handle("set", ["agent": "live", "model": "sonnet", "mode": "plan"])
        #expect(r["id"]?.stringValue == live.id.uuidString)
        // The phone's form: an option id and one of its values.
        await #expect(throws: ControlError.self) { _ = try await h.handle("set", ["agent": "live", "option": "model", "value": "gpt"]) }
        _ = try await h.handle("set", ["agent": "live", "option": "mode", "value": "plan"])
    }

    @Test func setOnAPlannedAgentKeepsTheValuesForItsStart() async throws {
        let store = AgentStore(persistence: nil)
        var r = record("Planned")
        r.plannedPrompt = "do it later"
        let s = AgentSession(record: r)
        store.load(fixtures: [s])
        let h = ControlHandler(store: store)
        _ = try await h.handle("set", ["agent": "planned", "model": "haiku", "effort": "max", "mode": "plan"])
        #expect(s.record.model == "haiku" && s.record.mode == "plan" && s.record.plannedEffort == "max")
        #expect(s.status == .notStarted)
    }

    @Test func versionsListAsAnOutlineAndAreFoundByIdOrName() async throws {
        let (store, live, _) = makeStore()
        let h = ControlHandler(store: store)
        live.record.sessionId = "s-b"
        live.record.recordBranch(from: "s-a", to: "s-b", kind: .rewind, leavingTurns: 3)
        live.record.updateVersion(live.record.currentVersion!.id) { $0.label = "Streaming reader"; $0.labelSource = .user }
        let r = try await h.handle("versions", ["agent": .string(live.id.uuidString)])
        let versions = r["versions"]?.arrayValue ?? []
        #expect(versions.count == 2)
        #expect(versions.map { $0["depth"]?.intValue } == [0, 1])
        #expect(versions.map { $0["current"]?.boolValue } == [false, true])
        #expect(versions[1]["label"]?.stringValue == "Streaming reader")
        // By id prefix, by a part of the name, and not by something that matches nothing or too much.
        let v = try h.versionRef(live, "stream")
        #expect(v.sessionId == "s-b")
        #expect(try h.versionRef(live, String(v.id.prefix(6))).id == v.id)
        #expect(throws: ControlError.self) { try h.versionRef(live, "nope") }
        #expect(throws: ControlError.self) { try h.versionRef(live, nil) }
        // The one on screen can't be switched to; with nothing running there is nothing to load either way.
        await #expect(throws: ControlError.self) { _ = try await h.handle("switch", ["agent": .string(live.id.uuidString), "version": "stream"]) }
    }

    @Test func rewindAndSummarizeFindTheirMessage() throws {
        let (store, live, _) = makeStore()
        let h = ControlHandler(store: store)
        // Rewind: the last user message by default, turn N's user message, or an id (prefix of 6+).
        #expect(try h.rewindTarget(live, [:]) == "user-2-cccccc")
        #expect(try h.rewindTarget(live, ["turn": 1]) == "user-1-aaaaaa")
        #expect(try h.rewindTarget(live, ["entry": "agent-1-b"]) == "agent-1-bbbbbb")
        #expect(throws: ControlError.self) { try h.rewindTarget(live, ["turn": 9]) }
        #expect(throws: ControlError.self) { try h.rewindTarget(live, ["entry": "user-"]) }
        // Summarize: an agent message, or turn N's last reply; it needs one of the two.
        #expect(try h.summarizeAnchor(live, ["turn": 1]) == "agent-1-bbbbbb")
        #expect(try h.summarizeAnchor(live, ["entry": "agent-2-dddddd"]) == "agent-2-dddddd")
        #expect(throws: ControlError.self) { try h.summarizeAnchor(live, ["entry": "user-1-aaaaaa"]) }
        #expect(throws: ControlError.self) { try h.summarizeAnchor(live, [:]) }
    }

    @Test func showListsMessageIds() async throws {
        let (store, _, _) = makeStore()
        let h = ControlHandler(store: store)
        let r = try await h.handle("show", ["agent": "live", "tail": 2])
        #expect(r["transcript"]?.arrayValue?.compactMap { $0["id"]?.stringValue } == ["user-2-cccccc", "agent-2-dddddd"])
    }

    @Test func startWithResumeValidatesFirst() async throws {
        let store = AgentStore(persistence: nil)
        let h = ControlHandler(store: store)
        await #expect(throws: ControlError.self) { _ = try await h.handle("start", ["project": "/tmp"]) }
        do {
            _ = try await h.handle("start", ["project": "/tmp", "resume": "abc-123", "plan": true])
            Issue.record("expected plan to be refused")
        } catch let e as ControlError {
            #expect(e.message.contains("can't be planned"))
        }
        await #expect(throws: ControlError.self) { _ = try await h.handle("start", ["project": "/tmp", "resume": "../../etc"]) }
        await #expect(throws: ControlError.self) { _ = try await h.handle("start", ["project": "/tmp", "resume": "abc", "model": "opuss"]) }
        #expect(store.agents.isEmpty)
    }

    @Test func resumingASessionAnotherAgentHasIsRefused() async throws {
        var liveRecord = record("Live one")
        liveRecord.sessionId = "live-session"
        let live = AgentSession(record: liveRecord)
        var archived = record("Old archived chat")
        archived.archived = true
        archived.sessionId = "old-session"
        let store = AgentStore(persistence: nil)
        store.load(fixtures: [live], archived: [archived])
        let h = ControlHandler(store: store)
        let before = store.agents.count
        do {
            _ = try await h.handle("start", ["project": "/tmp", "resume": "live-session"])
            Issue.record("expected a refusal")
        } catch let e as ControlError {
            #expect(e.message.contains("already open in \"\(live.title)\"") && e.message.contains("dashy-cli fork \(live.id.uuidString.prefix(8))"))
        }
        do {
            _ = try await h.handle("start", ["project": "/tmp", "resume": "old-session"])
            Issue.record("expected a refusal")
        } catch let e as ControlError {
            #expect(e.message.contains("archived agent") && e.message.contains("dashy-cli unarchive \(archived.id.uuidString.prefix(8))"))
        }
        // The store refuses it too, for the phone and the window.
        #expect(await store.create(NewAgentRequest(prompt: "", projectPath: "/tmp", resumeSessionId: "live-session")) == nil)
        #expect(store.lastError?.contains("Fork that agent") == true)
        #expect(store.agents.count == before)
    }

    @Test func aResumeThatFailsLeavesNoAgentBehind() async throws {
        let fake = FakeOptionsAdapter()
        fake.run()
        let rt = AgentRuntime(testConnection: Connection(input: fake.agent.toClient.fileHandleForReading,
                                                         output: fake.agent.fromClient.fileHandleForWriting))
        await rt.connectForTests()
        rt.envEnabled = { _ in false }
        let store = AgentStore(persistence: nil)
        store.useRuntimeForTests(rt)
        let h = ControlHandler(store: store)
        do {
            _ = try await h.handle("start", ["project": "/tmp", "resume": "missing-123"])
            Issue.record("expected the resume to fail")
        } catch let e as ControlError {
            #expect(e.message.contains("Couldn't resume missing-123") && e.message.contains("Resource not found"))
        }
        #expect(store.agents.isEmpty)
        // A free session still resumes, with the model asked for.
        _ = try await h.handle("start", ["project": "/tmp", "resume": "free-1", "model": "haiku"])
        #expect(store.agents.count == 1 && store.agents[0].record.sessionId == "free-1")
        #expect(fake.current("free-1")["model"] == "haiku")
    }
}
