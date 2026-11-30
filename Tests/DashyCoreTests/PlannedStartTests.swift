import Foundation
import Testing
@testable import DashyCore

private func tree() throws -> String {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("ps-\(UUID().uuidString)").path
    try FileManager.default.createDirectory(atPath: "\(base)/repo/.git", withIntermediateDirectories: true)
    return (base as NSString).standardizingPath
}

@MainActor
/// A planned agent that hasn't started (the `fixture` ones are already running).
private func planned(_ title: String, _ cwd: String) -> AgentSession {
    var r = AgentRecord(title: title, cwd: cwd, projectPath: cwd)
    r.plannedPrompt = "do \(title)"
    return AgentSession(record: r)
}

@Suite(.serialized) @MainActor struct PlannedStartTests {
    @Test func aFarStartIsHiddenUntilFiveMinutesBefore() throws {
        let base = try tree()
        let store = AgentStore(persistence: nil)
        let a = planned("a", "\(base)/repo")
        store.load(fixtures: [a])
        let now = Date(), at = now.addingTimeInterval(3 * 3600)
        store.setStartTime(a, at: at, now: now)
        #expect(a.record.plannedStartAt == at)
        #expect(a.record.isSnoozed)
        #expect(a.record.snoozedUntil == at.addingTimeInterval(-AgentStore.startLead))
    }

    @Test func aNearStartShowsAtOnce() throws {
        let base = try tree()
        let store = AgentStore(persistence: nil)
        let a = planned("a", "\(base)/repo")
        store.load(fixtures: [a])
        let now = Date()
        store.setStartTime(a, at: now.addingTimeInterval(60), now: now)
        #expect(a.record.plannedStartAt != nil)
        #expect(!a.record.isSnoozed)
    }

    @Test func aNearStartTakesAHiddenOneOutOfHiding() throws {
        let base = try tree()
        let store = AgentStore(persistence: nil)
        let a = planned("a", "\(base)/repo")
        store.load(fixtures: [a])
        let now = Date()
        store.setStartTime(a, at: now.addingTimeInterval(3600), now: now)
        store.setStartTime(a, at: now.addingTimeInterval(120), now: now)
        #expect(!a.record.isSnoozed)
    }

    @Test func clearingTheTimeBringsItBack() throws {
        let base = try tree()
        let store = AgentStore(persistence: nil)
        let a = planned("a", "\(base)/repo")
        store.load(fixtures: [a])
        store.setStartTime(a, at: Date().addingTimeInterval(3600))
        store.clearStartTime(a)
        #expect(a.record.plannedStartAt == nil && !a.record.isSnoozed)
    }

    @Test func aStartedAgentTakesNoTime() throws {
        let base = try tree()
        let store = AgentStore(persistence: nil)
        let a = AgentSession.fixture(record: AgentRecord(title: "a", cwd: "\(base)/repo", projectPath: "\(base)/repo"), updates: [], working: false)
        store.load(fixtures: [a])
        store.setStartTime(a, at: Date().addingTimeInterval(3600))
        #expect(a.record.plannedStartAt == nil && !a.record.isSnoozed)
    }

    @Test func dueAgentsGoThroughTheQueueEarliestFirst() throws {
        let base = try tree()
        let store = AgentStore(persistence: nil)
        let busy = AgentSession.fixture(record: AgentRecord(title: "busy", cwd: "\(base)/repo", projectPath: "\(base)/repo"), updates: [], working: true)
        let late = planned("late", "\(base)/repo"), early = planned("early", "\(base)/repo")
        store.load(fixtures: [busy, late, early])
        let now = Date()
        // As if both came due while Dashy was closed (setStartTime itself would start a past time at once).
        late.record.plannedStartAt = now.addingTimeInterval(-10)
        early.record.plannedStartAt = now.addingTimeInterval(-60)
        let due = store.startDuePlanned(now: now)
        #expect(due.map(\.title) == ["early", "late"])
        // The repo is busy, so both wait in the queue, the earliest first, and their clocks are cleared and shown again.
        #expect(early.record.plannedStartAt == nil && !early.record.isSnoozed)
        #expect(store.queue(of: busy).map(\.title) == ["early", "late"])
    }

    @Test func notDueStaysPut() throws {
        let base = try tree()
        let store = AgentStore(persistence: nil)
        let a = planned("a", "\(base)/repo")
        store.load(fixtures: [a])
        let now = Date()
        store.setStartTime(a, at: now.addingTimeInterval(600), now: now)
        #expect(store.startDuePlanned(now: now).isEmpty)
        #expect(a.record.plannedStartAt != nil && a.record.afterFree == nil)
    }

    @Test func theWatcherSleepsUntilTheStartOrTheWakeWhicheverIsFirst() throws {
        let base = try tree()
        let store = AgentStore(persistence: nil)
        let a = planned("a", "\(base)/repo")
        store.load(fixtures: [a])
        let now = Date()
        store.setStartTime(a, at: now.addingTimeInterval(120), now: now)
        let wait = store.nextSnoozeWait(now: now)
        #expect(wait > 100 && wait < 125)
    }

    @Test func aPlannedAgentMakesItsWorkspaceWhenItStartsNotWhenPlanned() async throws {
        let base = try tree()
        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        git.arguments = ["git", "-C", "\(base)/repo", "init", "-q"]
        try git.run(); git.waitUntilExit()
        let store = AgentStore(persistence: nil)
        let a = try #require(await store.create(NewAgentRequest(prompt: "later", projectPath: "\(base)/repo", isolation: .gitWorktree,
                                                                  planOnly: true, startAt: Date().addingTimeInterval(3600))))
        #expect(a.record.cwd == "\(base)/repo")
        #expect(a.record.isolation == .sameDirectory && a.record.workspaceName == nil)
        #expect(a.record.plannedIsolation == .gitWorktree)
        #expect(a.record.plannedStartAt != nil && a.record.isSnoozed)
    }

    @Test func aPlanInsideANonRepoFailsAtPlanningTime() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("ps-plain-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
        let store = AgentStore(persistence: nil)
        let a = await store.create(NewAgentRequest(prompt: "later", projectPath: base, isolation: .jjWorkspace, planOnly: true))
        #expect(a == nil && store.lastError != nil)
    }

    @Test func aDueAgentWithItsOwnWorkspaceSkipsTheRepoQueue() throws {
        let base = try tree()
        let store = AgentStore(persistence: nil)
        let busy = AgentSession.fixture(record: AgentRecord(title: "busy", cwd: "\(base)/repo", projectPath: "\(base)/repo"), updates: [], working: true)
        let a = planned("a", "\(base)/repo")
        a.record.plannedIsolation = .gitWorktree
        a.record.plannedStartAt = Date().addingTimeInterval(-5)
        store.load(fixtures: [busy, a])
        store.startDuePlanned()
        #expect(a.record.afterFree == nil && a.record.plannedPrompt == nil)
    }

    @Test func newWithAtPlansAnAgentThatStartsLater() async throws {
        let base = try tree()
        let store = AgentStore(persistence: nil)
        let h = ControlHandler(store: store)
        let r = try await h.handle("start", ["prompt": "check the PR", "project": .string("\(base)/repo"), "at": "+2h"])
        #expect(r["startsAt"]?.stringValue != nil && r["plannedPrompt"]?.stringValue == "check the PR")
        let s = try #require(store.agents.first)
        #expect(s.record.plannedStartAt != nil && s.record.isSnoozed)
        await #expect(throws: ControlError.self) { _ = try await h.handle("start", ["prompt": "x", "project": .string("\(base)/repo"), "at": "soon"]) }
    }

    @Test func atFlagChecks() {
        if case .run = RemoteArgs.route(["new", "hi", "--at", "tomorrow 09:00"]) {} else { Issue.record("new --at should run") }
        for extra in ["--after-free", "--wait"] {
            if case .usage = RemoteArgs.route(["new", "hi", "--at", "+2h", extra]) {} else { Issue.record("--at \(extra) should be a usage error") }
        }
    }
}
