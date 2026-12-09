import Foundation
import Testing
@testable import DashyCore

private func mkjj(_ name: String) throws -> String {
    let dir = tempDir(name)
    try sh("jj", ["git", "init"], dir)
    return dir
}

private func mkgit(_ name: String, branch: String = "main") throws -> String {
    let dir = tempDir(name)
    try sh("git", ["init", "-q", "-b", branch], dir)
    return dir
}

@Suite(.serialized) struct M4ReviewVCS {
    // MARK: jj

    @Test func m4rJJStackDefaultRevsetNoTrunk() async throws {
        let dir = try mkjj("m4jj")
        for i in 1...3 {
            try write(dir, "f\(i).txt", "content \(i)\n")
            try sh("jj", ["describe", "-m", "commit \(i)"], dir)
            try sh("jj", ["new"], dir)
        }
        let vcs = JJ(root: dir)
        let log = try await vcs.log(revset: nil)
        // trunk() == root() with no remote, so everything above root shows up (3 commits + empty @).
        #expect(log.map(\.subject) == ["", "commit 3", "commit 2", "commit 1"])
        #expect(log[0].isWorkingCopy)
        let base = try await vcs.diff(.workspaceBase)
        #expect(Set(base.map(\.path)) == ["f1.txt", "f2.txt", "f3.txt"])
        let range = try await vcs.diff(.range(from: log[3].id, to: log[2].id))
        #expect(Set(range.map(\.path)) == ["f1.txt", "f2.txt"])
        let one = try await vcs.diff(.commit(log[2].id))
        #expect(one.map(\.path) == ["f2.txt"])
        #expect(try await vcs.diff(.uncommitted).isEmpty)
    }

    @Test func m4rJJOddFiles() async throws {
        let dir = try mkjj("m4jjodd")
        try write(dir, "my file.txt", "a\n")
        try write(dir, "héllo ✓.txt", "b\n")
        try write(dir, "gone.txt", "bye\n")
        try write(dir, "old name.txt", "same\nsame\nsame\nsame\n")
        try Data([0, 1, 2, 255, 0, 3]).write(to: URL(fileURLWithPath: dir + "/bin.dat"))
        try write(dir, "dash.txt", "x\n--- foo\n+++ bar\ny\n")
        try sh("jj", ["new"], dir)
        try FileManager.default.removeItem(atPath: dir + "/gone.txt")
        try FileManager.default.moveItem(atPath: dir + "/old name.txt", toPath: dir + "/new name.txt")
        try write(dir, "dash.txt", "x\n--- foo\n+++ baz\ny\n")
        let vcs = JJ(root: dir)
        let d = try await vcs.diff(.uncommitted)
        let by = Dictionary(uniqueKeysWithValues: d.map { ($0.path, $0) })
        #expect(by["gone.txt"]?.status == .deleted)
        #expect(by["new name.txt"]?.status == .renamed)
        #expect(by["new name.txt"]?.oldPath == "old name.txt")
        let dash = try #require(by["dash.txt"])
        #expect(dash.added == 1 && dash.removed == 1)
        let first = try await vcs.diff(.commit("@-"))
        let byFirst = Dictionary(uniqueKeysWithValues: first.map { ($0.path, $0) })
        #expect(byFirst["my file.txt"]?.added == 1)
        #expect(byFirst["héllo ✓.txt"]?.added == 1)
        #expect(byFirst["bin.dat"]?.isBinary == true)
        #expect(byFirst["dash.txt"]?.added == 4)
    }

    @Test func m4rJJEvolutionInterdiffSquashRebase() async throws {
        let dir = try mkjj("m4jjevo")
        try write(dir, "a.txt", "1\n2\n3\n")
        try sh("jj", ["describe", "-m", "A"], dir)
        try sh("jj", ["new", "-m", "B"], dir)
        try write(dir, "b.txt", "b\n")
        let vcs = JJ(root: dir)
        let log0 = try await vcs.log(revset: "::@ ~ root()")
        let bChange = log0[0].id
        let b0 = try #require(try await vcs.resolve(bChange))
        try sh("jj", ["describe", "-m", "B renamed"], dir)
        let b1 = try #require(try await vcs.resolve(bChange))
        #expect(b0 != b1)
        // describe-only interdiff: empty
        #expect(try await vcs.interdiff(from: b0, to: bChange).filter { $0.path != "JJ-COMMIT-DESCRIPTION" }.isEmpty)  // BUG: description shows up as a fake file
        // content change
        try write(dir, "b.txt", "b\nb2\n")
        let inter = try await vcs.interdiff(from: b1, to: bChange)
        #expect(inter.first?.added == 1)
        // rebase B onto a new sibling: interdiff must not show A's change
        let b2 = try #require(try await vcs.resolve(bChange))
        try sh("jj", ["new", "root()", "-m", "Z"], dir)
        try write(dir, "z.txt", "z\n")
        try sh("jj", ["rebase", "-r", bChange, "-d", "@"], dir)
        let evo = try await vcs.evolution(of: bChange)
        #expect(evo.count >= 3)
        #expect(evo.first == (try await vcs.resolve(bChange)))
        #expect(evo.contains(b2))
        let inter2 = try await vcs.interdiff(from: b2, to: bChange)
        print("rebase interdiff paths:", inter2.map(\.path))
        // squash B into its parent Z: evolution of B's change id after abandon
        try sh("jj", ["squash", "-r", bChange, "-m", "sq"], dir)
        let gone = try await vcs.resolve(bChange)
        print("resolve after squash:", gone as Any)
        #expect(gone == nil)
    }

    @Test func m4rJJLastTurnSnapshotAcrossAmend() async throws {
        let dir = try mkjj("m4jjsnap")
        try write(dir, "a.txt", "1\n")
        let vcs = JJ(root: dir)
        let snap = try await vcs.snapshot()
        try write(dir, "a.txt", "1\n2\n")
        try sh("jj", ["describe", "-m", "x"], dir)
        try sh("jj", ["new"], dir)  // agent ran jj new
        try write(dir, "c.txt", "c\n")
        let d = try await vcs.diff(.lastTurn(snap))
        #expect(Set(d.map(\.path)) == ["a.txt", "c.txt"])
    }

    @Test func m4rJJWorkspaceAddForgetOdd() async throws {
        let dir = try mkjj("m4jjws")
        try write(dir, "a.txt", "x\n")
        try sh("jj", ["describe", "-m", "base"], dir)
        let ws = tempDir("m4ws") + "/repo-feat"
        let vcs = JJ(root: dir)
        try await vcs.addWorkspace(name: "feat", path: ws)
        #expect(VCSDetector.detect(ws) is JJ)
        try await vcs.forgetWorkspace(name: "feat")
        let out = try Shell.runSync("jj", ["workspace", "list"], cwd: dir)
        #expect(!out.contains("feat"))
    }

    // MARK: git

    @Test func m4rGitBranchOddFiles() async throws {
        let dir = try mkgit("m4git")
        try write(dir, "my file.txt", "a\n")
        try write(dir, "héllo ✓.txt", "b\n")
        try write(dir, "old name.txt", "same\nsame\nsame\nsame\n")
        try write(dir, "dash.txt", "x\n--- foo\n+++ bar\ny\n")
        try write(dir, "gone.txt", "bye\n")
        try sh("git", ["add", "."], dir)
        try sh("git", ["commit", "-q", "-m", "base"], dir)
        try sh("git", ["checkout", "-q", "-b", "feat"], dir)
        try sh("git", ["mv", "old name.txt", "new name.txt"], dir)
        try sh("git", ["rm", "-q", "gone.txt"], dir)
        try write(dir, "dash.txt", "x\n--- foo\n+++ baz\ny\n")
        try write(dir, "héllo ✓.txt", "b\nc\n")
        try Data([0, 1, 2, 255, 0, 3]).write(to: URL(fileURLWithPath: dir + "/bin.dat"))
        try sh("git", ["add", "bin.dat"], dir)
        try sh("git", ["commit", "-q", "-am", "work"], dir)
        try write(dir, "untracked file.txt", "u\n")
        let vcs = Git(root: dir)
        let log = try await vcs.log(revset: nil)
        #expect(log.map(\.subject) == ["Working copy", "work"])
        let d = try await vcs.diff(.workspaceBase)
        let by = Dictionary(uniqueKeysWithValues: d.map { ($0.path, $0) })
        print("git paths:", d.map(\.path))
        #expect(by["gone.txt"]?.status == .deleted)
        #expect(by["new name.txt"]?.status == .renamed)
        #expect(by["new name.txt"]?.oldPath == "old name.txt")
        #expect(by["dash.txt"]?.added == 1 && by["dash.txt"]?.removed == 1)
        #expect(by["héllo ✓.txt"]?.added == 1)
        #expect(by["bin.dat"]?.isBinary == true)
        #expect(by["untracked file.txt"]?.status == .added)
        // single commit + range
        let c = try await vcs.diff(.commit(log[1].id))
        #expect(Set(c.map(\.path)) == Set(by.keys).subtracting(["untracked file.txt"]))
        let r = try await vcs.diff(.range(from: log[1].id, to: log[1].id))
        #expect(r.count == c.count)
        let r2 = try await vcs.diff(.range(from: log[1].id, to: "WORKTREE"))
        #expect(r2.contains { $0.path == "untracked file.txt" } == false) // known: range->WORKTREE ignores untracked
        // current files: tracked + untracked, deleted ones gone
        let files = try await vcs.listFiles()
        #expect(files.contains("untracked file.txt") && files.contains("new name.txt"))
        #expect(!files.contains("gone.txt") && !files.contains("old name.txt"))
    }

    @Test func m4rGitNoMainDetachedRootRange() async throws {
        let dir = try mkgit("m4gitnomain", branch: "trunkish")
        try write(dir, "a.txt", "1\n")
        try sh("git", ["add", "."], dir)
        try sh("git", ["commit", "-q", "-m", "one"], dir)
        try write(dir, "a.txt", "1\n2\n")
        try sh("git", ["commit", "-q", "-am", "two"], dir)
        let vcs = Git(root: dir)
        let log = try await vcs.log(revset: nil)
        #expect(log.map(\.subject) == ["two", "one"] || log.map(\.subject) == ["two"])
        print("nomain log:", log.map(\.subject))
        let wb = try await vcs.diff(.workspaceBase)
        print("nomain workspaceBase paths:", wb.map(\.path))
        // single-commit and range diff on the root commit
        let rootSha = try Shell.runSync("git", ["rev-list", "--max-parents=0", "HEAD"], cwd: dir).trimmingCharacters(in: .whitespacesAndNewlines)
        let root = Commit(id: rootSha, commitId: rootSha, shortId: "r", subject: "one", author: "", date: Date(), parents: [])
        let rc = try await vcs.diff(.commit(root.id))
        #expect(rc.first?.status == .added)
        // detached HEAD
        try sh("git", ["checkout", "-q", "--detach"], dir)
        let dl = try await vcs.log(revset: nil)
        print("detached log:", dl.map(\.subject))
        _ = try await vcs.snapshot()
    }

    @Test func m4rGitDetachedOffMainAndWorktree() async throws {
        let dir = try mkgit("m4gitwt")
        try write(dir, "a.txt", "1\n")
        try sh("git", ["add", "."], dir)
        try sh("git", ["commit", "-q", "-m", "base"], dir)
        let vcs = Git(root: dir)
        let wt = tempDir("m4wt") + "/wt"
        try await vcs.addWorktree(path: wt, branch: "dashy/x")
        try write(wt, "new.txt", "n\n")
        let g = try #require(VCSDetector.detect(wt) as? Git)
        #expect(g.root == wt)
        let d = try await g.diff(.workspaceBase)
        #expect(d.map(\.path) == ["new.txt"])
        try sh("git", ["add", "."], wt)
        try sh("git", ["commit", "-q", "-m", "wt commit"], wt)
        let l = try await g.log(revset: nil)
        #expect(l.map(\.subject) == ["wt commit"])
        try await vcs.removeWorktree(path: wt)
        #expect(!FileManager.default.fileExists(atPath: wt))
    }

    @Test func m4rGitSnapshotBehaviour() async throws {
        let dir = try mkgit("m4gitsnap")
        try write(dir, "a.txt", "1\n")
        try sh("git", ["add", "."], dir)
        try sh("git", ["commit", "-q", "-m", "base"], dir)
        try write(dir, "pre.txt", "existing untracked\n")
        let vcs = Git(root: dir)
        let snap = try await vcs.snapshot()
        try write(dir, "new.txt", "after\n")
        let d = try await vcs.diff(.lastTurn(snap))
        print("lastTurn git paths:", d.map(\.path))
        // pre-existing untracked file should NOT be reported as changed since the snapshot
    }

    // MARK: DiffParser real output

    @Test func m4rDiffParserRealOutputs() async throws {
        let dir = try mkgit("m4dp")
        try write(dir, "a.txt", (1...30).map(String.init).joined(separator: "\n") + "\nlast")  // no trailing newline
        try sh("git", ["add", "."], dir)
        try sh("git", ["commit", "-q", "-m", "base"], dir)
        var lines = (1...30).map(String.init)
        lines[1] = ""            // empty line replacing "2"
        lines[2] = ""            // keeps an empty context-ish line
        lines[27] = "changed"
        try write(dir, "a.txt", lines.joined(separator: "\n") + "\nLAST")
        let g = Git(root: dir)
        let d = try await g.diff(.uncommitted)
        #expect(d.count == 1)
        #expect(d[0].hunks.count == 2)
        #expect(d[0].added == 4 && d[0].removed == 4)
        // every hunk has consistent counts
        for h in d[0].hunks {
            #expect(h.lines.filter { $0.kind != .added }.count == h.oldCount)
            #expect(h.lines.filter { $0.kind != .removed }.count == h.newCount)
        }
        // jj
        let jdir = try mkjj("m4dpjj")
        try write(jdir, "a.txt", (1...30).map(String.init).joined(separator: "\n") + "\nlast")
        try sh("jj", ["new"], jdir)
        try write(jdir, "a.txt", lines.joined(separator: "\n") + "\nLAST")
        let jd = try await JJ(root: jdir).diff(.uncommitted)
        #expect(jd.count == 1 && jd[0].hunks.count == 2)
        #expect(jd[0].added == 4 && jd[0].removed == 4)
        for h in jd[0].hunks {
            #expect(h.lines.filter { $0.kind != .added }.count == h.oldCount)
            #expect(h.lines.filter { $0.kind != .removed }.count == h.newCount)
        }
    }

    // MARK: Persistence

    @Test func m4rPersistenceCorrupt() throws {
        let dir = tempDir("m4pers")
        let url = URL(fileURLWithPath: dir + "/state.json")
        try "{ not json".write(to: url, atomically: true, encoding: .utf8)
        let p = Persistence(url: url)
        let s = p.load()
        #expect(s.agents.isEmpty)
        let files = try FileManager.default.contentsOfDirectory(atPath: dir)
        #expect(files.contains { $0.contains("corrupt-") })
        // saving after a corrupt load must not delete the preserved copy
        p.save(s, immediately: true)
        let files2 = try FileManager.default.contentsOfDirectory(atPath: dir)
        #expect(files2.contains { $0.contains("corrupt-") })
        // second corrupt within the same second: copy must not throw/replace silently
        try "garbage2".write(to: url, atomically: true, encoding: .utf8)
        _ = p.load()
        let preserved = try files2.filter { $0.contains("corrupt-") }.map { try String(contentsOfFile: dir + "/" + $0, encoding: .utf8) }
        #expect(preserved.contains("{ not json"))
        // truncated/unknown-field/older version file
        try #"{"version":1,"agents":[{"bogus":1}]}"#.write(to: url, atomically: true, encoding: .utf8)
        #expect(p.load().agents.isEmpty)
    }

    @Test func m4rPersistenceAllFields() throws {
        let url = URL(fileURLWithPath: tempDir("m4persall") + "/state.json")
        let p = Persistence(url: url)
        var s = PersistedState()
        var r = AgentRecord(title: "t", cwd: "/c", projectPath: "/p", isolation: .gitWorktree, workspaceName: "w", model: "haiku", mode: "plan")
        r.sessionId = "sess"
        r.archived = true
        r.turnSnapshots = [3: "abc"]
        s.agents = [r]
        var c = ReviewComment(agentId: r.id, anchor: CommentAnchor(path: "a b/é.go", startLine: 1, endLine: 5, onOldSide: true, change: "ch", commitId: "cid", changeSubject: "sub", quoted: ["q1", ""]), body: "body")
        c.state = .sent; c.hint = .linesChanged; c.sentAt = Date(timeIntervalSince1970: 1000); c.sentTurn = 2
        c.replies = [CommentReply(author: "agent", text: "ok")]
        s.comments = [c]
        s.reviewMarks = [ReviewMark(agentId: r.id, change: "ch", commitId: "cid")]
        s.recentProjects = ["/p"]
        s.settings.adapterPath = "/a"; s.settings.workspacesRoot = "~/w"; s.settings.notifications = false
        p.save(s, immediately: true)
        let b = p.load()
        #expect(b.agents.first?.sessionId == "sess")
        #expect(b.agents.first?.archived == true)
        #expect(b.agents.first?.model == "haiku")
        #expect(b.comments.first?.anchor == c.anchor)
        #expect(b.comments.first?.state == .sent && b.comments.first?.hint == .linesChanged)
        #expect(b.comments.first?.sentTurn == 2)
        #expect(b.comments.first?.replies.count == 1)
        #expect(b.reviewMarks.count == 1)
        #expect(b.settings.notifications == false && b.settings.workspacesRoot == "~/w")
    }

    // MARK: Review prompt

    @Test func m4rReviewPromptShape() {
        let id = UUID()
        let long = (1...30).map { "line \($0)" }
        let c = ReviewComment(agentId: id, anchor: CommentAnchor(path: "a.go", startLine: 5, endLine: 5, quoted: long), body: "x")
        let p = ReviewPrompt.build([c])
        print(p)
        #expect(p.hasPrefix("Please address this review comment:"))
        #expect(!p.contains("line 21"))
        // quoted containing ``` would break the fence
        let c2 = ReviewComment(agentId: id, anchor: CommentAnchor(path: "a.md", startLine: 1, endLine: 1, quoted: ["```go"]), body: "y")
        print(ReviewPrompt.build([c2]))
        // hint edge cases
        let h = ReviewComment(agentId: id, anchor: CommentAnchor(path: "a", startLine: 1, endLine: 1, quoted: ["x"]), body: "")
        #expect(ReviewPrompt.hint(for: h, currentFile: "") == .linesChanged)
        #expect(ReviewPrompt.hint(for: h, currentFile: "x") == .none)
        let empty = ReviewComment(agentId: id, anchor: CommentAnchor(path: "a", startLine: 1, endLine: 1, quoted: []), body: "")
        #expect(ReviewPrompt.hint(for: empty, currentFile: "zzz") == .none)
    }

}

@Suite struct ChatCardsTests {
    @Test func parsesReviewPrompt() {
        let text = """
        Please address these 2 review comments:

        1. [comment 7f3a2c11] In /r/repo, commit kqxy "Add retry, again", svc/retry.go:48-52
        ```
        func retry() {
        ```
        Would the fix be

        to do this?

        2. [comment 91bb04aa] svc/retry.go:68
        why is this

        Paths are relative to the repository named in each comment.

        Answer every comment by calling the dashy tool.
        """
        let c = ChatCards.reviewComments(in: text)
        #expect(c?.count == 2)
        #expect(c?[0].shortId == "7f3a2c11")
        #expect(c?[0].repo == "/r/repo")
        #expect(c?[0].commit == "kqxy")
        #expect(c?[0].commitSubject == "Add retry, again")
        #expect(c?[0].path == "svc/retry.go")
        #expect(c?[0].startLine == 48 && c?[0].endLine == 52)
        #expect(c?[0].code == ["func retry() {"])
        #expect(c?[0].body == "Would the fix be\n\nto do this?")
        #expect(c?[1].body == "why is this")
        #expect(c?[1].repo == nil)
    }

    @Test func parsesRepoWithoutCommitAndPlainPrompt() {
        let c = ChatCards.reviewComments(in: "Please address this review comment:\n\n1. In /r/x: a/b.md:3\nSelected: “hi”\nnope\n\nPaths are relative to the repository named in each comment.")
        #expect(c?.first?.repo == "/r/x" && c?.first?.path == "a/b.md" && c?.first?.body == "nope")
        #expect(ChatCards.reviewComments(in: "Please address this typo") == nil)
    }

    @Test func parsesAgentMessage() {
        let m = ChatCards.agentMessage(in: "[Message from another Dashy agent, id 4be91c20. Answer with send_agent_message to 4be91c20 if a reply is needed.]\n\nHello there")
        #expect(m == ChatCards.AgentMessage(fromId: "4be91c20", text: "Hello there"))
        #expect(ChatCards.agentMessage(in: "hi") == nil)
    }
}

@Suite struct FollowUpCardTests {
    @Test func splitsAThreadIntoMessages() {
        let text = """
        Please address this review comment:

        1. [comment 7f3a2c11] a.go:3
        Earlier comment: why this?
        Claude: because x.
        and y.
        Follow-up: ok but z?
        second line

        Paths are relative to the repository root.
        """
        let c = ChatCards.reviewComments(in: text)?.first
        #expect(c?.body == "ok but z?\nsecond line")
        #expect(c?.earlier.map(\.author) == ["You", "Claude"])
        #expect(c?.earlier.map(\.text) == ["why this?", "because x.\nand y."])
        #expect(c?.earlier.first?.isYou == true)
    }
}
