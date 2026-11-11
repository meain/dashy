import Foundation
import Testing
@testable import DashyCore

func tempDir(_ name: String) -> String {
    let p = NSTemporaryDirectory() + "dashy-\(name)-\(UUID().uuidString.prefix(8))"
    try? FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: true)
    return (p as NSString).standardizingPath
}

func write(_ dir: String, _ file: String, _ text: String) throws {
    try text.write(toFile: (dir as NSString).appendingPathComponent(file), atomically: true, encoding: .utf8)
}

func sh(_ tool: String, _ args: [String], _ cwd: String) throws {
    _ = try Shell.runSync(tool, args, cwd: cwd, env: ["GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t",
                                                      "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t"])
}

// MARK: - Diff parser

@Test func parsesGitDiff() {
    let text = """
    diff --git a/a.go b/a.go
    index 1..2 100644
    --- a/a.go
    +++ b/a.go
    @@ -1,4 +1,4 @@ func main() {
     one
    --- not a header
    +new
     three

    diff --git a/n.txt b/n.txt
    new file mode 100644
    --- /dev/null
    +++ b/n.txt
    @@ -0,0 +1,2 @@
    +x
    +y
    \\ No newline at end of file
    diff --git a/old.txt b/new.txt
    similarity index 100%
    rename from old.txt
    rename to new.txt
    """
    let files = DiffParser.parse(text)
    #expect(files.map(\.path) == ["a.go", "n.txt", "new.txt"])
    let a = files[0]
    #expect(a.hunks.count == 1)
    #expect(a.hunks[0].header == "func main() {")
    #expect(a.hunks[0].lines.map(\.kind) == [.context, .removed, .added, .context, .context])
    #expect(a.hunks[0].lines[1].text == "-- not a header")
    #expect(a.hunks[0].lines[2].newLine == 2)
    #expect(a.added == 1 && a.removed == 1)
    #expect(files[1].status == .added)
    #expect(files[1].added == 2)
    #expect(files[2].status == .renamed)
    #expect(files[2].oldPath == "old.txt")
}

// MARK: - jj

@Test func jjLogDiffSnapshotEvolution() async throws {
    let dir = tempDir("jj")
    try sh("jj", ["git", "init"], dir)
    try write(dir, "a.txt", "one\ntwo\n")
    try sh("jj", ["describe", "-m", "add a"], dir)
    try sh("jj", ["new", "-m", "change a"], dir)
    try write(dir, "a.txt", "one\nTWO\nthree\n")

    let vcs = try #require(VCSDetector.detect(dir + "/") as? JJ)
    #expect(vcs.root == dir)
    let log = try await vcs.log(revset: "::@ ~ root()")
    #expect(log.count == 2)
    #expect(log[0].isWorkingCopy)
    #expect(log[0].subject == "change a")
    #expect(log[1].subject == "add a")
    #expect(log[0].parents == [log[1].id])

    let wc = try await vcs.diff(.commit("@"))
    #expect(wc.first?.path == "a.txt")
    #expect(wc.first?.added == 2)
    #expect(wc.first?.removed == 1)

    let snap = try await vcs.snapshot()
    #expect(snap.count == 40)
    try write(dir, "b.txt", "new\n")
    let since = try await vcs.diff(.lastTurn(snap))
    #expect(since.map(\.path) == ["b.txt"])

    // Amend the first commit and look at its evolution + interdiff.
    let first = log[1].id
    let before = try #require(try await vcs.resolve(first))
    try sh("jj", ["edit", first], dir)
    try write(dir, "a.txt", "one\ntwo\nfirst-extra\n")
    let after = try #require(try await vcs.resolve(first))
    #expect(before != after)
    let evo = try await vcs.evolution(of: first)
    #expect(evo.contains(before))
    let inter = try await vcs.interdiff(from: before, to: first)
    #expect(inter.first?.hunks.first?.lines.contains { $0.kind == .added && $0.text == "first-extra" } == true)
}

@MainActor
@Test func jjWorkspaceIsolation() async throws {
    let dir = tempDir("jjws")
    try sh("jj", ["git", "init"], dir)
    try write(dir, "a.txt", "x\n")
    let store = AgentStore(persistence: nil)
    store.settings.workspacesRoot = tempDir("wsroot")
    let path = store.workspacePath(project: dir, name: "feat")
    #expect(path.hasSuffix("/\(URL(fileURLWithPath: dir).lastPathComponent)-feat"))
    try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try await JJ(root: dir).addWorkspace(name: "feat", path: path)
    #expect(FileManager.default.fileExists(atPath: path + "/.jj"))
    try await JJ(root: dir).forgetWorkspace(name: "feat")
    #expect(AgentStore.slug("Fix the token refresh race!") == "fix-the-token-refresh")
}

// MARK: - git

@Test func gitLogDiffSnapshotWorktree() async throws {
    let dir = tempDir("git")
    try sh("git", ["init", "-q", "-b", "main"], dir)
    try write(dir, "a.txt", "one\n")
    try sh("git", ["add", "."], dir)
    try sh("git", ["commit", "-q", "-m", "first"], dir)
    try sh("git", ["checkout", "-q", "-b", "feature"], dir)
    try write(dir, "a.txt", "one\ntwo\n")
    try sh("git", ["commit", "-q", "-am", "second"], dir)
    try write(dir, "a.txt", "one\ntwo\nthree\n")
    try write(dir, "u.txt", "untracked\n")

    let vcs = try #require(VCSDetector.detect(dir) as? Git)
    let log = try await vcs.log(revset: nil)
    #expect(log.first?.isWorkingCopy == true)
    #expect(log.dropFirst().map(\.subject) == ["second"])

    let base = try await vcs.diff(.workspaceBase)
    #expect(Set(base.map(\.path)) == ["a.txt", "u.txt"])
    let commit = try await vcs.diff(.commit(log[1].id))
    #expect(commit.first?.added == 1)
    let unc = try await vcs.diff(.uncommitted)
    #expect(unc.first { $0.path == "a.txt" }?.added == 1)

    let snap = try await vcs.snapshot()
    try write(dir, "a.txt", "one\ntwo\nthree\nfour\n")
    let since = try await vcs.diff(.lastTurn(snap))
    #expect(since.first { $0.path == "a.txt" }?.added == 1)

    let wt = tempDir("wt") + "/tree"
    try await vcs.addWorktree(path: wt, branch: "dashy/t")
    #expect(FileManager.default.fileExists(atPath: wt + "/a.txt"))
    try await vcs.removeWorktree(path: wt)
    #expect(!FileManager.default.fileExists(atPath: wt))
}

@Test func shellRunDoesNotStarveUnderConcurrency() async throws {
    // Used to wedge: every cooperative thread blocked waiting on a GCD stderr reader.
    let results = try await withThrowingTaskGroup(of: String.self) { g in
        for i in 0..<64 {
            g.addTask { try await Shell.run("sh", ["-c", "echo out\(i); echo err\(i) >&2"], cwd: "/tmp") }
        }
        var all: [String] = []
        for try await r in g { all.append(r) }
        return all
    }
    #expect(results.count == 64)
    #expect(results.allSatisfy { $0.hasPrefix("out") })
    await #expect(throws: ShellError.self) { _ = try await Shell.run("sh", ["-c", "echo bad >&2; exit 3"], cwd: "/tmp") }
}

// MARK: - Persistence + store

@MainActor
@Test func persistenceRoundTrip() throws {
    let url = URL(fileURLWithPath: tempDir("state") + "/state.json")
    let p = Persistence(url: url)
    var s = PersistedState()
    var r = AgentRecord(title: "a", cwd: "/x", projectPath: "/x", isolation: .jjWorkspace, workspaceName: "w")
    r.turnSnapshots = [1: "abc", 2: "def"]
    s.agents = [r]
    s.comments = [ReviewComment(agentId: r.id, anchor: CommentAnchor(path: "a.go", startLine: 3, endLine: 4, quoted: ["x"]), body: "fix")]
    s.recentProjects = ["/x"]
    p.save(s, immediately: true)
    let back = p.load()
    #expect(back.agents.first?.turnSnapshots[2] == "def")
    #expect(back.agents.first?.isolation == .jjWorkspace)
    #expect(back.comments.first?.body == "fix")

    let store = AgentStore(persistence: p)
    store.restore()
    #expect(store.agents.count == 1)
    #expect(store.agents[0].status == .notStarted)
    #expect(store.comments.count == 1)
}

@Test func debouncedSavesKeepTheLatestAndFlush() {
    let url = URL(fileURLWithPath: tempDir("state") + "/state.json")
    let p = Persistence(url: url)
    for i in 1...5 {
        var s = PersistedState()
        s.recentProjects = ["/p\(i)"]
        p.save(s)
    }
    #expect(!FileManager.default.fileExists(atPath: url.path))
    p.flush()
    #expect(p.load().recentProjects == ["/p5"])
}

@MainActor
@Test func commentHintsRefreshOffMain() async throws {
    let dir = tempDir("hints")
    try "a\nb\nc\n".write(toFile: dir + "/f.txt", atomically: true, encoding: .utf8)
    let store = AgentStore(persistence: nil)
    let s = AgentSession.fixture(record: AgentRecord(title: "a", cwd: dir, projectPath: dir), updates: [])
    store.load(fixtures: [s])
    var c = ReviewComment(agentId: s.id, anchor: CommentAnchor(path: "f.txt", startLine: 2, endLine: 2, quoted: ["b"]), body: "x")
    c.state = .sent
    store.comments = [c]
    try "a\nX\nc\n".write(toFile: dir + "/f.txt", atomically: true, encoding: .utf8)
    await store.refreshCommentHints(for: s).value
    #expect(store.comments[0].hint == .linesChanged)
}

@MainActor
@Test func storeOrderingAttentionAndOverlap() {
    let store = AgentStore(persistence: nil)
    var r1 = AgentRecord(title: "idle", cwd: "/repo", projectPath: "/repo")
    r1.lastActivityAt = Date().addingTimeInterval(-100)
    let a = AgentSession.fixture(record: r1, updates: [
        .toolCall(ToolCallFields(toolCallId: "t", title: "Read", kind: .read, status: .completed,
                                 locations: [ToolCallLocation(path: "/repo/x/store.go")])),
    ])
    let b = AgentSession.fixture(record: AgentRecord(title: "work", cwd: "/ws/repo-b", projectPath: "/repo"), updates: [
        .toolCall(ToolCallFields(toolCallId: "t", title: "Edit", kind: .edit, status: .completed,
                                 content: [.diff(path: "/ws/repo-b/x/store.go", oldText: "a", newText: "b")])),
    ], working: true)
    let c = AgentSession.fixture(record: AgentRecord(title: "needs", cwd: "/other", projectPath: "/other"), updates: [])
    c.addFixturePending(.permission(RequestPermissionRequest(sessionId: "s", toolCall: ToolCallFields(toolCallId: "p"), options: [])))
    let d = AgentSession.fixture(record: AgentRecord(title: "needs2", cwd: "/other", projectPath: "/other"), updates: [])
    d.addFixturePending(.permission(RequestPermissionRequest(sessionId: "s", toolCall: ToolCallFields(toolCallId: "p"), options: [])))
    store.load(fixtures: [a, b, c, d])

    // Order is manual: state changes don't reshuffle, moveAgent does.
    #expect(store.ordered.map(\.id) == [a, b, c, d].map(\.id))
    store.moveAgent(d.id, before: a.id)
    #expect(store.ordered.map(\.id) == [d, a, b, c].map(\.id))
    store.moveAgent(d.id, before: nil)
    #expect(store.ordered.map(\.id) == [a, b, c, d].map(\.id))
    #expect(store.grouped.map(\.0) == [.needsYou, .working, .idle])
    #expect(store.needsYouCount == 2)
    let first = store.nextNeedingAttention()
    store.selectedId = first?.id
    let second = store.nextNeedingAttention()
    #expect(first?.id != second?.id)
    store.selectedId = second?.id
    #expect(store.nextNeedingAttention()?.id == first?.id)

    let ov = store.overlaps(for: a)
    #expect(ov.map(\.path) == ["x/store.go"])
    #expect(ov.first?.otherTitle == "work")
    #expect(store.overlaps(for: c).isEmpty)
}

// MARK: - Review

@Test func reviewPromptAndHints() {
    let id = UUID()
    var c1 = ReviewComment(agentId: id, anchor: CommentAnchor(path: "a.go", startLine: 3, endLine: 4, quoted: ["x := 1", "y := 2"]), body: "Rename these")
    c1.state = .draft
    let c2 = ReviewComment(agentId: id, anchor: CommentAnchor(path: "b.go", startLine: 9, endLine: 9, change: "rmtx",
                                                              changeSubject: "Switch consumers", quoted: ["return err"]), body: "Wrap it")
    let p = ReviewPrompt.build([c1, c2])
    #expect(p.contains("a.go:3-4"))
    #expect(p.contains("In commit rmtx \"Switch consumers\", b.go:9"))
    #expect(p.contains("amend that commit"))

    #expect(ReviewPrompt.hint(for: c1, currentFile: "a\nb\nx := 1\ny := 2\n") == .none)
    #expect(ReviewPrompt.hint(for: c1, currentFile: "x := 1\ny := 2\n") == .none) // moved
    #expect(ReviewPrompt.hint(for: c1, currentFile: "a\nb\nx := 10\ny := 2\n") == .linesChanged)
    #expect(ReviewPrompt.hint(for: c1, currentFile: nil) == .outdated)
}

@MainActor
@Test func storeCommentLifecycle() {
    let store = AgentStore(persistence: nil)
    let s = AgentSession.fixture(record: AgentRecord(title: "a", cwd: "/tmp", projectPath: "/tmp"), updates: [])
    store.load(fixtures: [s])
    let c = ReviewComment(agentId: s.id, anchor: CommentAnchor(path: "a.go", startLine: 1, endLine: 1, quoted: ["x"]), body: "b")
    store.addComment(c)
    #expect(store.comments(for: s.id).first?.state == .draft)
    store.updateComment(c.id) { $0.state = .resolved; $0.resolvedAt = Date() }
    #expect(store.comments(for: s.id).first?.isOpen == false)
    store.setReviewed(s.id, repoRoot: "/tmp", change: "abc", commitId: "111", reviewed: true)
    #expect(store.mark(for: s.id, repoRoot: "/tmp", change: "abc")?.commitId == "111")
    store.setReviewed(s.id, repoRoot: "/tmp", change: "abc", commitId: "111", reviewed: false)
    #expect(store.mark(for: s.id, repoRoot: "/tmp", change: "abc") == nil)
}

// MARK: - Generated files

@Test func generatedNameHeuristics() {
    #expect(GeneratedFiles.looksGenerated("go.sum"))
    #expect(GeneratedFiles.looksGenerated("a/b/api.pb.go"))
    #expect(GeneratedFiles.looksGenerated("web/__generated__/types.ts"))
    #expect(!GeneratedFiles.looksGenerated("Sources/Store.swift"))
}

@Test func generatedMoreNamesAndFolders() {
    #expect(GeneratedFiles.looksGenerated("api/v1/zz_generated.deepcopy.go"))
    #expect(GeneratedFiles.looksGenerated("a/b.pb.gw.go"))
    #expect(GeneratedFiles.looksGenerated("infra/.terraform.lock.hcl"))
    #expect(GeneratedFiles.looksGenerated("vendor/github.com/x/y.go"))
    #expect(GeneratedFiles.looksGenerated("web/node_modules/a/index.js"))
    #expect(!GeneratedFiles.looksGenerated("vendor"))
    #expect(!GeneratedFiles.looksGenerated("Sources/vendored.swift"))
}

@Test func generatedFromGitAttributesFiles() async throws {
    // No git or jj here: the files are parsed directly.
    let d = tempDir("genattr")
    for dir in ["out/deep", "src/gen", "docs"] { try FileManager.default.createDirectory(atPath: d + "/" + dir, withIntermediateDirectories: true) }
    try write(d, ".gitattributes", """
    # comments and macros are skipped
    [attr]mine -diff
    out/** linguist-generated
    *.out.txt linguist-generated=true
    /top.txt linguist-generated
    docs/ linguist-generated
    src/**/*.pb.txt linguist-generated
    """)
    // A nested file overrides the parent: keep.txt is not generated, `!` puts the attribute back to unspecified.
    try write(d, "out/.gitattributes", "keep.txt -linguist-generated\nunset.txt linguist-generated=false\n")
    try write(d, "src/.gitattributes", "*.out.txt !linguist-generated\n")
    let paths = ["out/a.txt", "out/deep/b.txt", "out/keep.txt", "out/unset.txt", "x/y/z.out.txt", "src/q.out.txt",
                 "top.txt", "sub/top.txt", "docs/a.md", "src/gen/m.pb.txt", "src/m.pb.txt", "src/main.swift"]
    let got = await GeneratedFiles.detect(root: d, paths: paths)
    #expect(got == ["out/a.txt", "out/deep/b.txt", "x/y/z.out.txt", "top.txt", "src/gen/m.pb.txt", "src/m.pb.txt"])
}

@Test func generatedFromGitInfoAttributes() async throws {
    let d = tempDir("geninfo")
    try FileManager.default.createDirectory(atPath: d + "/.git/info", withIntermediateDirectories: true)
    try write(d, ".gitattributes", "a.txt linguist-generated\n")
    try write(d, ".git/info/attributes", "a.txt -linguist-generated\nb.txt linguist-generated\n")
    let got = await GeneratedFiles.detect(root: d, paths: ["a.txt", "b.txt", "c.txt"])
    #expect(got == ["b.txt"])
}

@Test func generatedFromGitAttributes() async throws {
    let d = tempDir("gen")
    try sh("git", ["init", "-q"], d)
    try write(d, ".gitattributes", "out/** linguist-generated\nout/keep.txt -linguist-generated\n")
    let got = await GeneratedFiles.detect(root: d, paths: ["out/a.txt", "out/keep.txt", "src/x.swift", "go.sum"])
    #expect(got == ["out/a.txt", "go.sum"])
}

@Test func generatedFromGitAttributesInNonColocatedJJ() async throws {
    let d = tempDir("genjj")
    try sh("jj", ["git", "init", "--no-colocate"], d)
    try write(d, ".gitattributes", "out/** linguist-generated\n")
    let got = await GeneratedFiles.detect(root: d, paths: ["out/a.txt", "src/x.swift"])
    #expect(got == ["out/a.txt"])
}
