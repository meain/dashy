import Foundation
import Testing
@testable import DashyCore

@MainActor
private func makeStore(_ titles: [String]) -> (AgentStore, [AgentSession]) {
    let store = AgentStore(persistence: nil)
    let sessions = titles.map { AgentSession(record: AgentRecord(title: $0, cwd: "/tmp/x", projectPath: "/tmp/x")) }
    store.load(fixtures: sessions)
    return (store, sessions)
}

private func tempSocket() -> String { "/tmp/dashy-ctl-\(UUID().uuidString.prefix(8)).sock" }

@Suite(.serialized) @MainActor struct ControlTests {
    @Test func listsAndResolvesAgents() async throws {
        let (store, sessions) = makeStore(["Fix login bug", "Write docs"])
        let h = ControlHandler(store: store)
        let list = try await h.handle("agents", [:])
        #expect(list.arrayValue?.count == 2)
        #expect(list[0]?["state"]?.stringValue == "idle")

        let byPrefix = try await h.handle("show", ["agent": .string(String(sessions[1].id.uuidString.prefix(6)))])
        #expect(byPrefix["title"]?.stringValue == "Write docs")
        let byTitle = try await h.handle("show", ["agent": "login"])
        #expect(byTitle["title"]?.stringValue == "Fix login bug")

        await #expect(throws: ControlError.self) { _ = try await h.handle("show", ["agent": "nothing"]) }
        await #expect(throws: ControlError.self) { _ = try await h.handle("nope", [:]) }
    }

    @Test func ambiguousTitleListsCandidates() async throws {
        let (store, _) = makeStore(["Fix a", "Fix b"])
        let h = ControlHandler(store: store)
        do {
            _ = try await h.handle("show", ["agent": "fix"])
            Issue.record("expected an ambiguity error")
        } catch let e as ControlError {
            #expect(e.message.contains("2 agents"))
        }
    }

    @Test func approvesAPermission() async throws {
        let (store, sessions) = makeStore(["Needs me"])
        sessions[0].addFixturePending(.permission(RequestPermissionRequest(
            sessionId: "s", toolCall: ToolCallFields(toolCallId: "t", title: "Run ls"),
            options: [PermissionOption(optionId: "deny", name: "No", kind: .rejectOnce),
                      PermissionOption(optionId: "yes", name: "Yes", kind: .allowOnce)])))
        let h = ControlHandler(store: store)
        let shown = try await h.handle("show", ["agent": "needs"])
        #expect(shown["state"]?.stringValue == "needs-you")
        #expect(shown["pendingRequests"]?[0]?["options"]?.arrayValue?.count == 2)
        _ = try await h.handle("approve", ["agent": "needs"])
        #expect(sessions[0].pending.isEmpty)
        await #expect(throws: ControlError.self) { _ = try await h.handle("approve", ["agent": "needs"]) }
    }

    @Test func waitReturnsForAnIdleAgent() async throws {
        let (store, _) = makeStore(["Idle one"])
        let h = ControlHandler(store: store)
        let r = try await h.handle("wait", ["agent": "idle", "timeout": 5])
        #expect(r["reason"]?.stringValue == "idle")
    }

    @Test func socketRoundTrip() async throws {
        let (store, _) = makeStore(["Over the wire"])
        let path = tempSocket()
        let service = ControlService(store: store, path: path)
        try service.start()
        defer { service.stop() }
        let list = try await ControlClient.call("agents", socket: path)
        #expect(list[0]?["title"]?.stringValue == "Over the wire")
        do {
            _ = try await ControlClient.call("show", ["agent": "zzz"], socket: path)
            Issue.record("expected an error")
        } catch let e as ControlError {
            #expect(e.message.contains("No agent matches"))
        }
        service.stop()
        await #expect(throws: ControlError.self) { _ = try await ControlClient.call("ping", socket: path) }
    }
}

@Suite(.serialized) @MainActor struct DeleteTests {
    @Test func deletesOnlyArchivedAgents() async throws {
        let (store, sessions) = makeStore(["Keep me", "Planned one"])
        sessions[1].record.plannedPrompt = "do it later"
        let h = ControlHandler(store: store)
        // An active agent can't be deleted.
        await #expect(throws: ControlError.self) { _ = try await h.handle("delete", ["agent": "keep"]) }
        // Archive a normal and a planned agent, then delete both.
        _ = try await h.handle("archive", ["agent": "keep"])
        _ = try await h.handle("archive", ["agent": "planned"])
        #expect(store.agents.isEmpty && store.archived.count == 2)
        let listed = try await h.handle("agents", ["all": true])
        #expect(listed.arrayValue?.count == 2)
        let r = try await h.handle("delete", ["agent": "keep"])
        #expect(r["deleted"]?.stringValue == "Keep me")
        _ = try await h.handle("delete", ["agent": .string(String(sessions[1].id.uuidString.prefix(8)))])
        #expect(store.archived.isEmpty)
        await #expect(throws: ControlError.self) { _ = try await h.handle("delete", ["agent": "keep"]) }
    }

    @Test func deletingClearsScheduleLink() async throws {
        let (store, sessions) = makeStore(["Scheduled run"])
        var sch = Schedule(name: "s", prompt: "p", projectPath: "/tmp", spec: "hourly")
        sch.lastAgentId = sessions[0].id
        store.schedules = [sch]
        await store.archive(sessions[0], removeWorkspace: false)
        await store.deleteArchived(sessions[0].id)
        #expect(store.schedules[0].lastAgentId == nil)
    }
}

@Suite(.serialized) @MainActor struct BookmarkTests {
    @Test func aBookmarkSurvivesArchivingAndBlocksDeleting() async throws {
        let (store, sessions) = makeStore(["Keep this chat", "Other"])
        let h = ControlHandler(store: store)
        let r = try await h.handle("bookmark", ["agent": "keep"])
        #expect(r["bookmarked"]?.boolValue == true)
        #expect(store.bookmarkCount == 1 && store.bookmarkedActive.first?.id == sessions[0].id)
        let only = try await h.handle("agents", ["bookmarked": true])
        #expect(only.arrayValue?.count == 1)

        _ = try await h.handle("archive", ["agent": "keep"])
        #expect(store.agents.count == 1 && store.bookmarkedActive.isEmpty && store.bookmarkedArchived.count == 1)
        #expect(store.bookmarkCount == 1)
        let extra = AgentSession(record: AgentRecord(title: "Not marked", cwd: "/tmp/x", projectPath: "/tmp/x"))
        store.load(fixtures: store.agents + [extra])
        await store.archive(extra, removeWorkspace: false)
        let all = try await h.handle("agents", ["all": true, "bookmarked": true])
        #expect(all.arrayValue?.count == 1, "unbookmarked archived agents are filtered out too")
        #expect(all[0]?["title"]?.stringValue == "Keep this chat")

        await #expect(throws: ControlError.self) { _ = try await h.handle("delete", ["agent": "keep"]) }
        await store.deleteArchived(sessions[0].id)
        #expect(store.archived.count == 2, "the store refuses too")

        _ = try await h.handle("bookmark", ["agent": "keep", "on": false])
        #expect(store.bookmarkCount == 0)
        _ = try await h.handle("delete", ["agent": "keep"])
        #expect(store.archived.map(\.title) == ["Not marked"])
    }

    @Test func bookmarksPersist() throws {
        let url = URL(fileURLWithPath: "/tmp/dashy-bm-\(UUID().uuidString.prefix(6)).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = AgentStore(persistence: Persistence(url: url))
        let s = AgentSession(record: AgentRecord(title: "Marked", cwd: "/tmp/x", projectPath: "/tmp/x"))
        store.load(fixtures: [s])
        store.setBookmarked(s.id, true)
        store.save(immediately: true)
        let again = AgentStore(persistence: Persistence(url: url))
        again.restore()
        #expect(again.bookmarkedActive.map(\.title) == ["Marked"])
    }
}

@Suite(.serialized) @MainActor struct PinTests {
    @Test func pinPersistsAndArchivingUnpins() async throws {
        let url = URL(fileURLWithPath: "/tmp/dashy-pin-\(UUID().uuidString.prefix(6)).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = AgentStore(persistence: Persistence(url: url))
        let a = AgentSession(record: AgentRecord(title: "Long run", cwd: "/tmp/x", projectPath: "/tmp/x"))
        let b = AgentSession(record: AgentRecord(title: "Other", cwd: "/tmp/x", projectPath: "/tmp/x"))
        store.load(fixtures: [a, b])
        let h = ControlHandler(store: store)
        let r = try await h.handle("pin", ["agent": "Long run"])
        #expect(r["pinned"]?.boolValue == true && a.record.isPinned && !b.record.isPinned)
        store.save(immediately: true)
        let again = AgentStore(persistence: Persistence(url: url))
        again.restore()
        #expect(again.agents.filter { $0.record.isPinned }.map(\.title) == ["Long run"])
        await store.archive(a, removeWorkspace: false)
        #expect(store.archived.first?.isPinned == false)
        store.unarchive(a.id)
        #expect(store.agents.last?.record.isPinned == false)
    }
}

@Suite(.serialized) @MainActor struct ArchiveOrderTests {
    @Test func archivingStampsTheTimeAndRestoringClearsIt() async {
        let (store, sessions) = makeStore(["First", "Second"])
        await store.archive(sessions[1], removeWorkspace: false)
        try? await Task.sleep(for: .milliseconds(20))
        await store.archive(sessions[0], removeWorkspace: false)
        let stamps = store.archived.compactMap(\.archivedAt)
        #expect(stamps.count == 2)
        // Newest archive first, whatever order the chats were started in.
        let byArchive = store.archived.sorted { ($0.archivedAt ?? .distantPast) > ($1.archivedAt ?? .distantPast) }
        #expect(byArchive.map(\.title) == ["First", "Second"])
        store.unarchive(sessions[0].id)
        #expect(store.agents.first?.record.archivedAt == nil)
    }
}

@Suite(.serialized) @MainActor struct ScheduleEditTests {
    @Test func editChangesOnlyWhatIsGiven() async throws {
        let (store, _) = makeStore([])
        let h = ControlHandler(store: store)
        var sch = Schedule(name: "nightly", prompt: "p", projectPath: "/tmp", spec: "hourly", model: "opus", mode: "plan")
        sch.cursor = Date(timeIntervalSince1970: 0)
        store.schedules = [sch]
        let r = try await h.handle("schedule.edit", ["name": "nightly", "when": "daily 09:00", "model": "default", "effort": "high", "newName": "morning"])
        #expect(r["name"]?.stringValue == "morning" && r["spec"]?.stringValue == "daily 09:00" && r["effort"]?.stringValue == "high")
        #expect(store.schedules[0].model == nil && store.schedules[0].mode == "plan" && store.schedules[0].prompt == "p")
        #expect(store.schedules[0].cursor > Date(timeIntervalSince1970: 1))
        await #expect(throws: ControlError.self) { _ = try await h.handle("schedule.edit", ["name": "morning", "when": "nonsense"]) }
        await #expect(throws: ControlError.self) { _ = try await h.handle("schedule.edit", ["name": "morning", "isolation": "bogus"]) }
    }
}
