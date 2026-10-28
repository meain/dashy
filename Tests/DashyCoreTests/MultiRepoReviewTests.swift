import Foundation
import Testing
@testable import DashyCore

@Suite(.serialized) struct MultiRepoReview {
    private func tool(_ id: String, kind: ToolKind, paths: [String] = [], command: String? = nil, status: ToolCallStatus = .completed) -> ToolCallState {
        var t = ToolCallState(id: id, title: id, kind: kind, status: status)
        t.locations = paths.map { ToolCallLocation(path: $0) }
        if let command { t.rawInput = .object(["command": .string(command)]) }
        return t
    }

    private func put(_ dir: String, _ file: String) throws {
        let full = (dir as NSString).appendingPathComponent(file)
        try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try "x\n".write(toFile: full, atomically: true, encoding: .utf8)
    }

    private func repo(_ name: String, jj: Bool = false) throws -> String {
        let dir = tempDir(name)
        try FileManager.default.createDirectory(atPath: dir + (jj ? "/.jj" : "/.git"), withIntermediateDirectories: true)
        try put(dir, "src/a.go")
        return dir
    }

    @Test func commandDirectoriesFindsCdAndDashC() {
        let d = TouchedRepos.commandDirectories(#"cd ~/dev/x && git -C "/tmp/my repo" status; jj -R ../other log; cd $HOME"#, cwd: "/work/proj")
        #expect(d.contains((("~/dev/x") as NSString).expandingTildeInPath))
        #expect(d.contains("/tmp/my repo"))
        #expect(d.contains("/work/other"))
        #expect(d.count == 3)
    }

    @Test func scanGroupsEditsByRepoAndRanksReadsLower() throws {
        let own = try repo("own", jj: true)
        let sibling = try repo("sibling")
        let readOnly = try repo("readonly")
        let tools = [
            tool("1", kind: .edit, paths: [own + "/src/a.go"]),
            tool("2", kind: .edit, paths: [sibling + "/src/a.go", sibling + "/src/b.go"]),
            tool("3", kind: .read, paths: [readOnly + "/src/a.go"]),
            tool("4", kind: .edit, paths: [sibling + "/src/c.go"], status: .failed),
        ]
        let dirs = TouchedRepos.scan(tools: tools, cwd: own)
        #expect(dirs.map(\.root) == [own, sibling, readOnly])
        #expect(dirs[0].vcs == .jj && dirs[1].vcs == .git)
        #expect(dirs[1].edits == 2)  // the failed call doesn't count
        #expect(dirs[2].isActive == false && dirs[2].reads == 1)
    }

    @Test func scanKeepsOwnDirectoryWithoutEditsAndGroupsPlainDirectories() throws {
        let own = try repo("own2")
        let plain = tempDir("plain")
        try put(plain, "helm/values.yaml")
        try put(plain, "helm/sub/other.yaml")
        let tools = [tool("1", kind: .edit, paths: [plain + "/helm/values.yaml", plain + "/helm/sub/other.yaml"])]
        let dirs = TouchedRepos.scan(tools: tools, cwd: own)
        #expect(dirs.first?.root == own && dirs.first?.edits == 0)
        let p = try #require(dirs.first { $0.vcs == nil })
        #expect(p.root == plain + "/helm" && p.edits == 2)
    }

    @Test func nextPendingSkipsReviewedAndWraps() {
        #expect(ReviewOrder.nextPending(after: 0, reviewed: [true, true, false, false]) == 2)
        #expect(ReviewOrder.nextPending(after: 3, reviewed: [false, true, true, true]) == 0)  // wraps
        #expect(ReviewOrder.nextPending(after: 1, reviewed: [true, true, true]) == nil)       // everything done
        #expect(ReviewOrder.nextPending(after: 0, reviewed: [true, false]) == 1)
        #expect(ReviewOrder.nextPending(after: 0, reviewed: [false]) == nil)                  // only itself left
        #expect(ReviewOrder.nextPending(after: 5, reviewed: [false, false]) == nil)           // stale index
        #expect(ReviewOrder.nextPending(after: 0, reviewed: []) == nil)
    }

    @Test func foldSetTogglesAndFoldsAll() {
        var s = FoldSet()
        s.toggle("a")
        #expect(s.contains("a") && !s.contains("b"))
        s.toggle("a")
        #expect(!s.contains("a"))
        let ids = ["a", "b", "c"]
        s.toggle("b")
        #expect(!s.allFolded(ids))
        s.toggleAll(ids)            // something open: fold everything
        #expect(s.allFolded(ids))
        s.toggleAll(ids)            // all folded: expand everything
        #expect(!s.contains("a") && !s.contains("b") && !s.contains("c"))
        #expect(!s.allFolded([]))
        s.toggle("a"); s.unfold("a")
        #expect(!s.contains("a"))
    }

    @Test func commitBodyIsTheMessageAfterTheSubject() {
        #expect(JJ.body(ofMessage: "Add store\n\nWraps the db.\nSecond line.\n") == "Wraps the db.\nSecond line.")
        #expect(JJ.body(ofMessage: "Add store\n") == "")
        #expect(JJ.body(ofMessage: "Add store") == "")
    }

    @Test func gitDecorationsBecomeBranchNames() {
        #expect(Git.branches(fromDecorations: "HEAD -> main, origin/main, tag: v1, feature/x") == ["main", "feature/x"])
        #expect(Git.branches(fromDecorations: "HEAD") == [])
        #expect(Git.branches(fromDecorations: "") == [])
        #expect(Git.branches(fromDecorations: "origin/only-remote") == ["origin/only-remote"])
    }

    @Test func fileFingerprintTracksContentAndBase() {
        let a = FileDiff.fromTexts(path: "a.go", old: "x\ny\n", new: "x\nz\n")
        let same = FileDiff.fromTexts(path: "a.go", old: "x\ny\n", new: "x\nz\n")
        let edited = FileDiff.fromTexts(path: "a.go", old: "x\ny\n", new: "x\nzz\n")
        let otherBase = FileDiff.fromTexts(path: "a.go", old: "x\nq\n", new: "x\nz\n")
        #expect(FileMark.fingerprint(a) == FileMark.fingerprint(same))
        #expect(FileMark.fingerprint(a) != FileMark.fingerprint(edited))
        #expect(FileMark.fingerprint(a) != FileMark.fingerprint(otherBase))
    }

    @Test func promptNamesRepoAndCommit() {
        let id = UUID()
        let with = ReviewComment(agentId: id, anchor: CommentAnchor(path: "a.go", startLine: 3, endLine: 3, change: "kqzn", changeSubject: "Add store",
                                                                  quoted: ["x"], repoRoot: "/dev/one"), body: "wrap it")
        let plain = ReviewComment(agentId: id, anchor: CommentAnchor(path: "b.go", startLine: 1, endLine: 1, quoted: []), body: "hm")
        let p = ReviewPrompt.build([with, plain])
        #expect(p.contains("1. In /dev/one, commit kqzn \"Add store\", a.go:3"))
        #expect(p.contains("2. b.go:1"))
        #expect(p.contains("relative to the repository named in each comment"))
        #expect(ReviewPrompt.build([plain]).contains("relative to the repository root"))
    }

    @MainActor
    @Test func marksAreScopedPerRepoAndLegacyOnesAreAdopted() {
        let store = AgentStore(persistence: nil)
        let agent = UUID()
        store.reviewMarks = [ReviewMark(agentId: agent, change: "c1", commitId: "x")]
        store.addComment(ReviewComment(agentId: agent, anchor: CommentAnchor(path: "a", startLine: 1, endLine: 1, quoted: []), body: "b"))
        #expect(store.mark(for: agent, repoRoot: "/r1", change: "c1") == nil)
        store.adoptLegacyReview(of: agent, repoRoot: "/r1")
        #expect(store.mark(for: agent, repoRoot: "/r1", change: "c1")?.commitId == "x")
        #expect(store.mark(for: agent, repoRoot: "/r2", change: "c1") == nil)
        #expect(store.comments(for: agent).first?.anchor.repoRoot == "/r1")

        store.setFileReviewed(agent, repoRoot: "/r1", change: "c1", commitId: "x", path: "a.go", fingerprint: "f1", reviewed: true)
        store.setFileReviewed(agent, repoRoot: "/r2", change: "c1", commitId: "x", path: "a.go", fingerprint: "f2", reviewed: true)
        #expect(store.fileMark(for: agent, repoRoot: "/r1", change: "c1", path: "a.go")?.fingerprint == "f1")
        store.setFileReviewed(agent, repoRoot: "/r1", change: "c1", commitId: "x", path: "a.go", fingerprint: "f1", reviewed: false)
        #expect(store.fileMark(for: agent, repoRoot: "/r1", change: "c1", path: "a.go") == nil)
        #expect(store.fileMark(for: agent, repoRoot: "/r2", change: "c1", path: "a.go") != nil)
    }

    @Test func fileMarksPersistAndOldStateFilesStillLoad() throws {
        let url = URL(fileURLWithPath: tempDir("fmpersist") + "/state.json")
        let p = Persistence(url: url)
        var s = PersistedState()
        s.fileMarks = [FileMark(agentId: UUID(), repoRoot: "/r", change: "c", commitId: "cid", path: "a.go", fingerprint: "abc")]
        p.save(s, immediately: true)
        #expect(p.load().fileMarks?.first?.fingerprint == "abc")
        try #"{"version":1,"agents":[],"comments":[],"reviewMarks":[]}"#.write(to: url, atomically: true, encoding: .utf8)
        #expect(p.load().fileMarks == nil)
    }
}
