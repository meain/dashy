import Foundation
import Testing
@testable import DashyCore

/// A folder tree with a git repo (`repo`, with a `sub` folder), a jj workspace of its own (`repo-ws`) and a
/// plain folder (`plain`).
private func tree() throws -> String {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("pq-\(UUID().uuidString)").path
    for d in ["repo/.git", "repo/sub", "repo-ws/.jj", "plain"] {
        try FileManager.default.createDirectory(atPath: "\(base)/\(d)", withIntermediateDirectories: true)
    }
    return (base as NSString).standardizingPath
}

@MainActor
private func agent(_ title: String, _ cwd: String, working: Bool = false) -> AgentSession {
    AgentSession.fixture(record: AgentRecord(title: title, cwd: cwd, projectPath: cwd), updates: [], working: working)
}

@Suite(.serialized) @MainActor struct ProjectQueueTests {
    @Test func subFoldersShareTheRepoRoot() throws {
        let base = try tree()
        let store = AgentStore(persistence: nil)
        let a = agent("a", "\(base)/repo"), b = agent("b", "\(base)/repo/sub"), w = agent("w", "\(base)/repo-ws"),
            p = agent("p", "\(base)/plain")
        store.load(fixtures: [a, b, w, p])
        #expect(store.checkoutRoot(a) == "\(base)/repo")
        #expect(store.checkoutRoot(b) == "\(base)/repo")
        #expect(store.checkoutRoot(w) == "\(base)/repo-ws")
        #expect(store.checkoutRoot(p) == "\(base)/plain")
    }

    @Test func waitsWhileAnotherAgentInTheRepoWorks() throws {
        let base = try tree()
        let store = AgentStore(persistence: nil)
        let busy = agent("Fix auth", "\(base)/repo", working: true), next = agent("Tests", "\(base)/repo/sub")
        store.load(fixtures: [busy, next])
        store.sendWhenFree(blocks: [.text("add tests")], display: "add tests", to: next)
        #expect(next.record.afterFree?.text == "add tests")
        let place = try #require(store.queuePlace(next))
        #expect(place.place == 1 && place.waitingOn.map(\.title) == ["Fix auth"])
    }

    @Test func needsYouAndBackgroundAreBusy() throws {
        let base = try tree()
        let store = AgentStore(persistence: nil)
        let asking = agent("Asking", "\(base)/repo"), next = agent("Next", "\(base)/repo")
        asking.addFixturePending(.permission(RequestPermissionRequest(
            sessionId: "s", toolCall: ToolCallFields(toolCallId: "t", title: "Run ls"),
            options: [PermissionOption(optionId: "yes", name: "Yes", kind: .allowOnce)])))
        store.load(fixtures: [asking, next])
        store.sendWhenFree(blocks: [.text("go")], display: "go", to: next)
        #expect(next.record.afterFree != nil)
    }

    @Test func freeRepoSendsAtOnceAndHoldsTheNextOne() throws {
        let base = try tree()
        let store = AgentStore(persistence: nil)
        let first = agent("First", "\(base)/repo"), second = agent("Second", "\(base)/repo")
        store.load(fixtures: [first, second])
        store.sendWhenFree(blocks: [.text("one")], display: "one", to: first)
        #expect(first.record.afterFree == nil)
        // The first has been released but its turn hasn't started (no adapter here), so the repo stays taken.
        store.sendWhenFree(blocks: [.text("two")], display: "two", to: second)
        #expect(second.record.afterFree != nil)
    }

    @Test func otherReposAndIsolatedAgentsDontBlock() throws {
        let base = try tree()
        let store = AgentStore(persistence: nil)
        let busy = agent("Busy", "\(base)/repo", working: true), ws = agent("Workspace", "\(base)/repo-ws")
        store.load(fixtures: [busy, ws])
        store.sendWhenFree(blocks: [.text("go")], display: "go", to: ws)
        #expect(ws.record.afterFree == nil)
    }

    @Test func firstInFirstOutAndCancel() throws {
        let base = try tree()
        let store = AgentStore(persistence: nil)
        let busy = agent("Busy", "\(base)/repo", working: true)
        let a = agent("A", "\(base)/repo"), b = agent("B", "\(base)/repo")
        store.load(fixtures: [busy, b, a])
        store.sendWhenFree(blocks: [.text("a")], display: "a", to: a)
        store.sendWhenFree(blocks: [.text("b")], display: "b", to: b)
        #expect(store.queue(of: busy).map(\.title) == ["A", "B"])
        #expect(store.queuePlace(b)?.place == 2)
        #expect(store.cancelQueued(a) == "a")
        #expect(store.queuePlace(b)?.place == 1)
    }

    @Test func aSecondMessageJoinsTheFirst() throws {
        let base = try tree()
        let store = AgentStore(persistence: nil)
        let busy = agent("Busy", "\(base)/repo", working: true), a = agent("A", "\(base)/repo")
        store.load(fixtures: [busy, a])
        store.sendWhenFree(blocks: [.text("one")], display: "one", to: a)
        store.sendWhenFree(blocks: [.text("two")], display: "two", to: a)
        #expect(a.record.afterFree?.text == "one\n\ntwo")
        #expect(store.queue(of: a).count == 1)
    }

    @Test func aHeldHeadBlocksItsRepo() throws {
        let base = try tree()
        let store = AgentStore(persistence: nil)
        let held = agent("Held", "\(base)/repo"), next = agent("Next", "\(base)/repo")
        held.record.afterFree = AfterFree(queuedAt: Date(timeIntervalSinceNow: -60), text: "old", held: true)
        store.load(fixtures: [held, next])
        store.sendWhenFree(blocks: [.text("new")], display: "new", to: next)
        #expect(held.record.afterFree?.isHeld == true)
        #expect(next.record.afterFree != nil)
        // Send now releases it whatever the queue says.
        store.releaseQueued(held)
        #expect(held.record.afterFree == nil)
    }

    @Test func ordinals() {
        #expect([1, 2, 3, 4, 11, 12, 13, 21, 22, 101].map(AgentStore.ordinal) ==
            ["1st", "2nd", "3rd", "4th", "11th", "12th", "13th", "21st", "22nd", "101st"])
    }

    @Test func afterFreeFlagChecks() {
        if case .run(_, let a) = RemoteArgs.route(["send", "x", "hi", "--after-free"]) { #expect(a.has("after-free")) } else { Issue.record("send --after-free should run") }
        if case .run = RemoteArgs.route(["new", "hi", "--after-free"]) {} else { Issue.record("new --after-free should run") }
        for extra in ["--wait", "--interrupt"] {
            if case .usage = RemoteArgs.route(["send", "x", "hi", "--after-free", extra]) {} else { Issue.record("--after-free \(extra) should be a usage error") }
        }
        if case .usage = RemoteArgs.route(["new", "hi", "--after-free", "--plan"]) {} else { Issue.record("--after-free --plan should be a usage error") }
    }
}
