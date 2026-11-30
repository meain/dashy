import Foundation
import Testing
@testable import DashyCore

private func card(_ title: String, from parent: AgentRecord? = nil, turn: Int? = nil, archived: Bool = false) -> AgentRecord {
    var r = AgentRecord(title: title, cwd: "/tmp/x", projectPath: "/tmp/x")
    r.archived = archived
    if let parent { r.forkedFrom = ForkOrigin(agentId: parent.id, title: parent.title, turn: turn) }
    return r
}

private func titles(_ node: JSONValue?) -> [String] { (node?["forks"]?.arrayValue ?? []).compactMap { $0["title"]?.stringValue } }

@Suite(.serialized) @MainActor struct ForkCommandsTests {
    /// root -> a (turn 2) -> a2, root -> b (turn 4), root -> old (archived) -> oldkid
    private func makeStore() -> (ControlHandler, AgentRecord) {
        let root = card("root")
        let a = card("a", from: root, turn: 2)
        let a2 = card("a2", from: a, turn: 1)
        let b = card("b", from: root, turn: 4)
        let old = card("old", from: root, turn: 3, archived: true)
        let oldKid = card("oldkid", from: old, turn: 3)
        let store = AgentStore(persistence: nil)
        store.load(fixtures: [root, a, a2, b, oldKid].map { AgentSession.fixture(record: $0, updates: [], prompts: []) }, archived: [old])
        return (ControlHandler(store: store), root)
    }

    @Test func treeNestsForksAndCarriesTheForkPoint() async throws {
        let (h, _) = makeStore()
        let r = try await h.handle("forks", ["agent": "root"])
        // The archived fork is hidden and its live fork moves up to the root.
        #expect(titles(r) == ["a", "b", "oldkid"])
        let a = r["forks"]?.arrayValue?.first { $0["title"]?.stringValue == "a" }
        #expect(titles(a) == ["a2"] && a?["forkedAtTurn"]?.intValue == 2)
        #expect(r["forkedFrom"] == nil)
    }

    @Test func allKeepsArchivedForksInPlace() async throws {
        let (h, _) = makeStore()
        let r = try await h.handle("forks", ["agent": "root", "all": true])
        #expect(titles(r) == ["a", "b", "old"])
        let old = r["forks"]?.arrayValue?.first { $0["title"]?.stringValue == "old" }
        #expect(old?["archived"]?.boolValue == true && titles(old) == ["oldkid"])
    }

    @Test func rootClimbsFromAnyForkAndForkedFromNamesTheParent() async throws {
        let (h, root) = makeStore()
        let up = try await h.handle("forks", ["agent": "a2", "root": true])
        #expect(up["title"]?.stringValue == "root" && up["id"]?.stringValue == root.id.uuidString)
        let own = try await h.handle("forks", ["agent": "a2"])
        #expect(own["forkedFrom"]?["title"]?.stringValue == "a" && own["forkedFrom"]?["gone"]?.boolValue == false)
        // The agent summary carries the parent link too.
        let list = try await h.handle("agents", [:])
        let a2 = list.arrayValue?.first { $0["title"]?.stringValue == "a2" }
        #expect(a2?["forkedFrom"]?["title"]?.stringValue == "a" && a2?["forkedFrom"]?["turn"]?.intValue == 1)
    }

    @Test func deletedParentIsMarkedGoneAndCyclesStop() async throws {
        var orphan = card("orphan")
        orphan.forkedFrom = ForkOrigin(agentId: UUID(), title: "Vanished")
        var x = card("x"), y = card("y")
        x.forkedFrom = ForkOrigin(agentId: y.id, title: "y")
        y.forkedFrom = ForkOrigin(agentId: x.id, title: "x")
        let store = AgentStore(persistence: nil)
        store.load(fixtures: [orphan, x, y].map { AgentSession.fixture(record: $0, updates: [], prompts: []) })
        let h = ControlHandler(store: store)
        let o = try await h.handle("forks", ["agent": "orphan", "root": true])
        #expect(o["title"]?.stringValue == "orphan" && o["forkedFrom"]?["gone"]?.boolValue == true && o["forkedFrom"]?["title"]?.stringValue == "Vanished")
        let c = try await h.handle("forks", ["agent": "x", "root": true])
        #expect(titles(c).count <= 1)
    }
}
