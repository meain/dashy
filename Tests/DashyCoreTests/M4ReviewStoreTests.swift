import Foundation
import Testing
@testable import DashyCore

@Suite(.serialized) struct M4ReviewStore {
    @MainActor
    @Test func m4rStoreCreateJJWorkspaceAndArchive() async throws {
        let dir = tempDir("m4sj")
        try sh("jj", ["git", "init"], dir)
        try write(dir, "a.txt", "x\n")
        try sh("jj", ["describe", "-m", "base"], dir)
        try sh("jj", ["new"], dir)  // workspace add branches off @-, so the base must be committed
        let store = AgentStore(persistence: nil)
        store.settings.workspacesRoot = tempDir("m4wsroot")
        let s = try #require(await store.create(NewAgentRequest(prompt: "", projectPath: dir, isolation: .jjWorkspace, title: "Fix the thing")))
        defer { s.stop() }
        #expect(store.lastError == nil)
        #expect(s.record.cwd != dir)
        #expect(s.record.cwd.contains("fix-the-thing"))
        #expect(FileManager.default.fileExists(atPath: s.record.cwd + "/a.txt"))
        #expect(s.record.workspaceName == "fix-the-thing")
        print("status:", s.status)
        await store.archive(s, removeWorkspace: true)
        #expect(!FileManager.default.fileExists(atPath: s.record.cwd))
        let ws = try Shell.runSync("jj", ["workspace", "list"], cwd: dir)
        #expect(!ws.contains("fix-the-thing"))
        #expect(store.agents.isEmpty && store.archived.count == 1)
    }

    @MainActor
    @Test func m4rStoreCreateGitWorktreeAndArchive() async throws {
        let dir = tempDir("m4sg")
        try sh("git", ["init", "-q", "-b", "main"], dir)
        try write(dir, "a.txt", "x\n")
        try sh("git", ["add", "."], dir)
        try sh("git", ["commit", "-q", "-m", "base"], dir)
        let store = AgentStore(persistence: nil)
        store.settings.workspacesRoot = tempDir("m4wsroot2")
        let s = try #require(await store.create(NewAgentRequest(prompt: "", projectPath: dir, isolation: .gitWorktree, title: "Same title")))
        let s2 = try #require(await store.create(NewAgentRequest(prompt: "", projectPath: dir, isolation: .gitWorktree, title: "Same title")))
        defer { s.stop(); s2.stop() }
        #expect(s.record.cwd != s2.record.cwd)
        #expect(FileManager.default.fileExists(atPath: s.record.cwd + "/a.txt"))
        await store.archive(s, removeWorkspace: true)
        #expect(!FileManager.default.fileExists(atPath: s.record.cwd))
        #expect(store.lastError == nil)
        await store.archive(s2, removeWorkspace: false)
        #expect(FileManager.default.fileExists(atPath: s2.record.cwd))
        // unarchive -> persisted record state
        store.unarchive(s2.record.id)
        #expect(store.agents.count == 1)
    }

    @MainActor
    @Test func m4rStoreIsolationErrors() async throws {
        let plain = tempDir("m4plain")
        let store = AgentStore(persistence: nil)
        let s = await store.create(NewAgentRequest(prompt: "", projectPath: plain, isolation: .jjWorkspace))
        #expect(s == nil)
        #expect(store.lastError != nil)
        // jj repo but git worktree requested
        let jdir = tempDir("m4jjonly")
        try sh("jj", ["git", "init", "--no-colocate"], jdir)
        let s2 = await store.create(NewAgentRequest(prompt: "", projectPath: jdir, isolation: .gitWorktree))
        print("git worktree in non-colocated jj repo:", s2 == nil, store.lastError ?? "")
        s2?.stop()
    }

    @MainActor
    @Test func m4rStoreOverlapEdgeCases() {
        let store = AgentStore(persistence: nil)
        let a = AgentSession.fixture(record: AgentRecord(title: "a", cwd: "/repo", projectPath: "/repo"), updates: [
            .toolCall(ToolCallFields(toolCallId: "t", title: "Edit", kind: .edit, status: .completed,
                                     content: [.diff(path: "/repo/x.go", oldText: "a", newText: "b")])),
        ])
        let b = AgentSession.fixture(record: AgentRecord(title: "b", cwd: "/repo", projectPath: "/repo"), updates: [
            .toolCall(ToolCallFields(toolCallId: "t", title: "Edit", kind: .edit, status: .completed,
                                     content: [.diff(path: "/repo/x.go", oldText: "a", newText: "b")])),
        ])
        store.load(fixtures: [a, b])
        #expect(store.overlaps(for: a).map(\.otherTitle) == ["b"])
    }

    @MainActor
    @Test func m4rStoreRestoreSaveLifecycle() throws {
        let url = URL(fileURLWithPath: tempDir("m4store") + "/state.json")
        let p = Persistence(url: url)
        let store = AgentStore(persistence: p)
        let s = AgentSession.fixture(record: AgentRecord(title: "a", cwd: "/tmp", projectPath: "/tmp"), updates: [])
        store.load(fixtures: [s])
        store.addComment(ReviewComment(agentId: s.id, anchor: CommentAnchor(path: "a", startLine: 1, endLine: 1, quoted: []), body: "b"))
        store.save(immediately: true)
        let again = AgentStore(persistence: p)
        again.restore()
        #expect(again.agents.count == 1 && again.comments.count == 1)
        // restore must not trigger a save that clobbers (restoring flag)
        again.restore()
        #expect(p.load().comments.count == 1)
    }

}
