import Foundation
import Testing
@testable import DashyCore

@Test func oldScheduleEventsDecodeWithoutAnOutcome() throws {
    let old = #"{"date":800000000,"kind":"started","agentId":"5C3A0E8C-3B8B-4F0B-9B4C-1E1C2C3D4E5F"}"#
    let e = try JSONDecoder().decode(ScheduleEvent.self, from: Data(old.utf8))
    #expect(e.kind == .started)
    #expect(e.outcome == nil && e.endedAt == nil && e.cost == nil && e.askedYou == nil && e.duration == nil)

    var withOutcome = e
    withOutcome.outcome = .needsYou
    withOutcome.endedAt = e.date.addingTimeInterval(75)
    withOutcome.cost = 0.42
    withOutcome.askedYou = true
    let back = try JSONDecoder().decode(ScheduleEvent.self, from: JSONEncoder().encode(withOutcome))
    #expect(back.outcome == .needsYou && back.cost == 0.42 && back.askedYou == true && back.duration == 75)
}

@Suite(.serialized) @MainActor struct ScheduleOutcomeTests {
    /// A store with one schedule whose started event points at a fixture agent.
    func makeRun(at start: Date) -> (AgentStore, AgentSession) {
        let store = AgentStore(persistence: nil)
        var sch = Schedule(name: "nightly", prompt: "p", projectPath: "/tmp", spec: "hourly", now: start)
        var r = AgentRecord(title: "nightly run", cwd: "/tmp", projectPath: "/tmp", createdAt: start)
        r.scheduleId = sch.id
        sch.log(.started, at: start, agent: r.id)
        store.schedules = [sch]
        let s = AgentSession(record: r)
        store.load(fixtures: [s])
        return (store, s)
    }

    @Test func turnEndRecordsDoneAndArchiveKeepsTheDuration() async {
        let start = Date().addingTimeInterval(-600)
        let (store, s) = makeRun(at: start)
        store.recordScheduleOutcome(s, stop: .endTurn, now: start.addingTimeInterval(90))
        var e = store.schedules[0].events[0]
        #expect(e.outcome == .done)
        #expect(e.duration == 90)

        // Archiving later must not stretch the run to the archive time.
        await store.archive(s, removeWorkspace: false)
        e = store.schedules[0].events[0]
        #expect(e.outcome == .done)
        #expect(e.duration == 90)
    }

    @Test func stoppedTurnStaysStoppedWhenArchived() async {
        let start = Date().addingTimeInterval(-600)
        let (store, s) = makeRun(at: start)
        store.recordScheduleOutcome(s, stop: .cancelled, now: start.addingTimeInterval(30))
        #expect(store.schedules[0].events[0].outcome == .stopped)
        await store.archive(s, removeWorkspace: false)
        #expect(store.schedules[0].events[0].outcome == .stopped)
        #expect(store.schedules[0].events[0].duration == 30)
    }

    @Test func archiveWithoutATurnEndStillRecordsAnOutcome() async {
        let start = Date().addingTimeInterval(-120)
        let (store, s) = makeRun(at: start)
        store.noteScheduleAskedYou(s)
        await store.archive(s, removeWorkspace: false)
        let e = store.schedules[0].events[0]
        #expect(e.outcome == .done)
        #expect(e.askedYou == true)
        #expect((e.duration ?? 0) >= 119)
    }

    @Test func agentsNoScheduleStartedAreIgnored() {
        let store = AgentStore(persistence: nil)
        let s = AgentSession(record: AgentRecord(title: "plain", cwd: "/tmp", projectPath: "/tmp"))
        store.load(fixtures: [s])
        store.recordScheduleOutcome(s, stop: .endTurn)
        #expect(store.schedules.isEmpty)
    }

    @Test func outcomesSurviveASaveAndLoad() throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory() + "dashy-outcome-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let start = Date().addingTimeInterval(-300)
        let store = AgentStore(persistence: Persistence(url: url))
        var sch = Schedule(name: "n", prompt: "p", projectPath: "/tmp", spec: "hourly", now: start)
        let agent = UUID()
        sch.log(.started, at: start, agent: agent)
        sch.recordOutcome(agent: agent, outcome: .error, cost: 1.25, endedAt: start.addingTimeInterval(40))
        store.schedules = [sch]
        store.save(immediately: true)
        let again = AgentStore(persistence: Persistence(url: url))
        again.restore()
        let e = try #require(again.schedules.first?.events.first)
        #expect(e.outcome == .error && e.cost == 1.25)
        #expect(abs((e.duration ?? 0) - 40) < 0.01)
    }
}
