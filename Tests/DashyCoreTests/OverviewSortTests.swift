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
