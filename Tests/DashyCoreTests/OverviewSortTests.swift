import Foundation
import Testing
@testable import DashyCore

@MainActor
@Suite struct OverviewSort {
    @Test func sortsByProjectUpdatedAndName() {
        let store = AgentStore(persistence: nil)
        func make(_ title: String, _ project: String, _ age: TimeInterval) -> AgentSession {
            var r = AgentRecord(title: title, cwd: project, projectPath: project)
            r.lastActivityAt = Date(timeIntervalSince1970: age)
            return AgentSession(record: r)
        }
        let list = [make("b", "/x/zeta", 10), make("a", "/x/alpha", 30), make("c", "/x/alpha", 20)]
        func titles(_ s: AgentStore.Sort) -> [String] { store.sorted(list, by: s).map(\.record.title) }
        #expect(titles(.manual) == ["b", "a", "c"])
        #expect(titles(.project) == ["a", "c", "b"])
        #expect(titles(.updated) == ["a", "c", "b"])
        #expect(titles(.name) == ["a", "b", "c"])
    }

    @Test func groupsByProjectAndStatus() {
        let store = AgentStore(persistence: nil)
        func make(_ title: String, _ project: String) -> AgentSession {
            AgentSession(record: AgentRecord(title: title, cwd: project, projectPath: project))
        }
        let list = [make("a", "/x/alpha"), make("b", "/x/zeta"), make("c", "/x/alpha"), make("d", "/y/alpha")]
        let byProject = store.sections(list, by: .project)
        #expect(byProject.map(\.agents.count) == [2, 1, 1])
        #expect(byProject.map(\.title) == ["alpha (x)", "zeta", "alpha (y)"])
        #expect(byProject[0].agents.map(\.record.title) == ["a", "c"])
        #expect(Set(byProject.map(\.id)).count == 3)
        // Fresh agents are idle: one Idle section, the others are empty and left out.
        #expect(store.sections(list, by: .status).map(\.title) == ["Idle"])
        #expect(store.sections(list, by: .name).isEmpty)
        #expect(AgentStore.groups(.project) && AgentStore.groups(.status) && !AgentStore.groups(.manual))
    }

    @Test func archivingSelectsTheNextCard() async {
        let store = AgentStore(persistence: nil)
        let list = ["a", "b", "c"].map { AgentSession(record: AgentRecord(title: $0, cwd: "/x", projectPath: "/x")) }
        store.load(fixtures: list)
        store.selectedId = list[1].id
        await store.archive(list[1], removeWorkspace: false)
        #expect(store.selectedId == list[2].id)
        await store.archive(list[2], removeWorkspace: false)
        #expect(store.selectedId == list[0].id)
        await store.archive(list[0], removeWorkspace: false)
        #expect(store.selectedId == nil)
    }
}

@MainActor
@Suite struct Snooze {
    private func store() -> (AgentStore, [AgentSession]) {
        let s = AgentStore(persistence: nil)
        let list = ["a", "b", "c"].map { AgentSession(record: AgentRecord(title: $0, cwd: "/x", projectPath: "/x")) }
        s.load(fixtures: list)
        return (s, list)
    }

    @Test func hidesFromAgentsAndWakesWhenDue() {
        let (s, l) = store()
        let now = Date()
        s.snooze(l[0].id, until: .date(now.addingTimeInterval(60)))
        s.snooze(l[1].id, until: .nextMessage)
        #expect(s.unsnoozed.map(\.record.title) == ["c"])
        #expect(s.snoozed.map(\.record.title) == ["b", "a"])
        #expect(s.wakeDue(now: now).isEmpty)
        #expect(s.wakeDue(now: now.addingTimeInterval(61)).map(\.record.title) == ["a"])
        #expect(s.snoozed.map(\.record.title) == ["b"])
        s.unsnooze(l[1].id)
        #expect(s.snoozed.isEmpty)
    }

    @Test func nextMessageWakesOnTurnEndButTimedDoesNot() {
        let (s, l) = store()
        s.snooze(l[0].id, until: .date(Date().addingTimeInterval(3600)))
        s.snooze(l[1].id, until: .nextMessage)
        s.wake(l[0].id, onlyIfUntilMessage: true)
        s.wake(l[1].id, onlyIfUntilMessage: true)
        #expect(s.snoozed.map(\.record.title) == ["a"])
    }

    @Test func untilDoneIgnoresRequestsButWakesOnTurnEnd() {
        let (s, l) = store()
        s.snooze(l[0].id, until: .done)
        s.wake(l[0].id, forRequest: true)
        #expect(s.snoozed.count == 1)
        s.wake(l[0].id, onlyIfUntilMessage: true)
        #expect(s.snoozed.isEmpty)
    }

    @Test func snoozingTheSelectedCardSelectsTheNext() {
        let (s, l) = store()
        s.selectedId = l[1].id
        s.snooze(l[1].id, until: .nextMessage)
        #expect(s.selectedId == l[2].id)
    }

    @Test func presetsLandOnNineAm() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let wed = cal.date(from: DateComponents(year: 2026, month: 11, day: 11, hour: 15))!
        let mon = cal.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 10))!
        #expect(cal.dateComponents([.day, .hour], from: SnoozeUntil.tomorrow(from: wed, calendar: cal)) == DateComponents(day: 12, hour: 9))
        #expect(cal.dateComponents([.day, .hour], from: SnoozeUntil.nextMonday(from: wed, calendar: cal)) == DateComponents(day: 16, hour: 9))
        #expect(cal.dateComponents([.day, .hour], from: SnoozeUntil.nextMonday(from: mon, calendar: cal)) == DateComponents(day: 23, hour: 9))
    }
}
