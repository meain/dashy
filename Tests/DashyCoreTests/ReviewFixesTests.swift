import Foundation
import Testing
@testable import DashyCore

// MARK: - Discarding drafts and replies

private func comment(_ body: String = "why?") -> ReviewComment {
    ReviewComment(agentId: UUID(), anchor: CommentAnchor(path: "a.swift", startLine: 3, endLine: 3, quoted: ["let a = 1"]), body: body)
}

@Test func discardDeletesACommentThatWasNeverSent() {
    var c = comment()
    #expect(c.pendingReplies.isEmpty)
    #expect(c.discardPending() == true)
}

@Test func discardKeepsASentThreadAndDropsOnlyTheUnsentReply() {
    let t0 = Date(timeIntervalSince1970: 1_000)
    var c = comment()
    c.state = .sent
    c.sentAt = t0
    c.replies.append(CommentReply(author: "Claude", text: "Fixed in the loop.", date: t0.addingTimeInterval(5)))
    c.addFollowUp("Not quite, see line 9", date: t0.addingTimeInterval(10))
    #expect(c.state == .draft)
    #expect(c.pendingReplies.map(\.text) == ["Not quite, see line 9"])

    #expect(c.discardPending() == false)
    #expect(c.state == .sent)
    #expect(c.body == "why?")
    #expect(c.replies.map(\.text) == ["Fixed in the loop."])
    #expect(c.pendingReplies.isEmpty)
}

@Test func discardLeavesEarlierRoundsOfAThreadAlone() {
    let t0 = Date(timeIntervalSince1970: 1_000)
    var c = comment()
    c.state = .sent
    c.sentAt = t0
    // First follow-up went out (the thread was sent again after it), the second hasn't.
    c.addFollowUp("first", date: t0.addingTimeInterval(10))
    c.state = .sent
    c.sentAt = t0.addingTimeInterval(20)
    c.replies.append(CommentReply(author: "Claude", text: "done", date: t0.addingTimeInterval(30)))
    c.addFollowUp("second", date: t0.addingTimeInterval(40))

    #expect(c.discardPending() == false)
    #expect(c.replies.map(\.text) == ["first", "done"])
    #expect(c.state == .sent)
}

@Test func discardIgnoresCommentsThatAreNotDrafts() {
    var c = comment()
    c.state = .resolved
    c.sentAt = Date()
    #expect(c.discardPending() == false)
    #expect(c.state == .resolved)
}

@Test func aReplyReopensAResolvedThread() {
    var c = comment()
    c.state = .resolved
    c.sentAt = Date(timeIntervalSince1970: 1_000)
    c.resolvedAt = Date(timeIntervalSince1970: 2_000)
    c.addFollowUp("one more thing")
    #expect(c.state == .draft && c.resolvedAt == nil)
}

// MARK: - Mark and comment keys

private func commit(_ id: String, workingCopy: Bool = false) -> Commit {
    Commit(id: id, commitId: id + "-c", shortId: id, subject: "", author: "", date: Date(), parents: [], isWorkingCopy: workingCopy)
}

@Test func jjWorkingCopyIsKeyedByItsChangeId() {
    let wc = commit("kxyz", workingCopy: true)
    #expect(ReviewKeys.markChange(wc, kind: .jj) == "kxyz")
    #expect(ReviewKeys.commentChange(wc, kind: .jj) == "kxyz")
    // git's working copy has no identity.
    let tree = commit("WORKTREE", workingCopy: true)
    #expect(ReviewKeys.markChange(tree, kind: .git) == FileMark.workingCopy)
    #expect(ReviewKeys.commentChange(tree, kind: .git) == nil)
    // Commits are keyed by id in both.
    #expect(ReviewKeys.markChange(commit("abc"), kind: .git) == "abc")
    #expect(ReviewKeys.commentChange(commit("abc"), kind: .jj) == "abc")
}

@Test func commentsFollowTheChangeAndOldOnesStayOnTheWorkingCopy() {
    let wc = commit("kxyz", workingCopy: true)
    // Anchored to the change: shows on it as the working copy and after `jj describe && jj new`.
    #expect(ReviewKeys.shows("kxyz", on: wc, kind: .jj))
    #expect(ReviewKeys.shows("kxyz", on: commit("kxyz"), kind: .jj))
    #expect(!ReviewKeys.shows("kxyz", on: commit("next", workingCopy: true), kind: .jj))
    // Stored before (no change): still on the working copy, never on a commit.
    #expect(ReviewKeys.shows(nil, on: wc, kind: .jj))
    #expect(ReviewKeys.shows(nil, on: commit("WORKTREE", workingCopy: true), kind: .git))
    #expect(!ReviewKeys.shows(nil, on: commit("abc"), kind: .git))
}

@Test func workingCopyAnchorsGetLineHints() {
    #expect(CommentAnchor(path: "a", startLine: 1, endLine: 1, quoted: []).pointsAtWorkingFile)
    #expect(CommentAnchor(path: "a", startLine: 1, endLine: 1, change: "kxyz", quoted: []).pointsAtWorkingFile)
    #expect(!CommentAnchor(path: "a", startLine: 1, endLine: 1, change: "kxyz", commitId: "abc", quoted: []).pointsAtWorkingFile)
}

@MainActor
@Test func workingCopyMarksMoveToTheCommit() {
    let store = AgentStore(persistence: nil)
    let agent = UUID(), root = "/repo"
    let file = FileDiff.fromTexts(path: "a.txt", old: "one\n", new: "two\n")
    let other = FileDiff.fromTexts(path: "b.txt", old: "one\n", new: "three\n")
    let print = FileMark.fingerprint(file)
    func tickWorkingCopy(_ f: FileDiff, fingerprint: String) {
        store.setFileReviewed(agent, repoRoot: root, change: FileMark.workingCopy, commitId: nil, path: f.path, fingerprint: fingerprint, reviewed: true)
    }

    // git: the working copy was committed as it was, so the commit's diff has the same fingerprint.
    tickWorkingCopy(file, fingerprint: print)
    tickWorkingCopy(other, fingerprint: "stale")
    store.adoptWorkingCopyMarks(agent: agent, repoRoot: root, commit: commit("sha1"), kind: .git, files: [file, other])
    #expect(store.fileMark(for: agent, repoRoot: root, change: "sha1", path: "a.txt")?.fingerprint == print)
    #expect(store.fileMark(for: agent, repoRoot: root, change: FileMark.workingCopy, path: "a.txt") == nil)
    // A mark for a different diff stays where it was.
    #expect(store.fileMark(for: agent, repoRoot: root, change: "sha1", path: "b.txt") == nil)
    #expect(store.fileMark(for: agent, repoRoot: root, change: FileMark.workingCopy, path: "b.txt") != nil)

    // git's working copy keeps its own key.
    store.adoptWorkingCopyMarks(agent: agent, repoRoot: root, commit: commit("WORKTREE", workingCopy: true), kind: .git, files: [other])
    #expect(store.fileMark(for: agent, repoRoot: root, change: FileMark.workingCopy, path: "b.txt") != nil)

    // jj's working copy takes over marks stored as "@", stale or not (a stale one still reads as "changed").
    store.adoptWorkingCopyMarks(agent: agent, repoRoot: root, commit: commit("kxyz", workingCopy: true), kind: .jj, files: [other])
    #expect(store.fileMark(for: agent, repoRoot: root, change: "kxyz", path: "b.txt")?.fingerprint == "stale")
    #expect(store.fileMark(for: agent, repoRoot: root, change: FileMark.workingCopy, path: "b.txt") == nil)

    // A mark the commit already has is not replaced.
    tickWorkingCopy(file, fingerprint: print)
    store.setFileReviewed(agent, repoRoot: root, change: "sha2", commitId: "sha2", path: "a.txt", fingerprint: "mine", reviewed: true)
    store.adoptWorkingCopyMarks(agent: agent, repoRoot: root, commit: commit("sha2"), kind: .git, files: [file])
    #expect(store.fileMark(for: agent, repoRoot: root, change: "sha2", path: "a.txt")?.fingerprint == "mine")
}

// MARK: - Saving an edited file

@Test func saveRefusesWhenTheFileChangedOnDisk() throws {
    let dir = tempDir("fileedits")
    let path = dir + "/a.txt"
    try write(dir, "a.txt", "one\n")

    #expect(FileEdits.save("mine\n", to: path, base: "one\n") == .saved)
    #expect(FileEdits.read(path) == "mine\n")

    // The agent writes to the file while the editor still holds an edit based on "mine".
    try write(dir, "a.txt", "theirs\n")
    #expect(FileEdits.save("mine again\n", to: path, base: "mine\n") == .changedOnDisk(disk: "theirs\n"))
    #expect(FileEdits.read(path) == "theirs\n")

    // Overwriting is a choice.
    #expect(FileEdits.save("mine again\n", to: path, base: "mine\n", force: true) == .saved)
    #expect(FileEdits.read(path) == "mine again\n")

    // A file that went away counts as changed too.
    try FileManager.default.removeItem(atPath: path)
    #expect(FileEdits.save("x\n", to: path, base: "mine again\n") == .changedOnDisk(disk: nil))
    #expect(!FileManager.default.fileExists(atPath: path))
}

// MARK: - git

@Test func untrackedBinaryIsNotDecodedAsText() {
    #expect(Git.untrackedDiff(path: "a.bin", data: Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01])).isBinary)
    // No NUL byte, but not UTF-8 either.
    let latin = Git.untrackedDiff(path: "b.dat", data: Data([0x63, 0x61, 0x66, 0xE9, 0x0A]))
    #expect(latin.isBinary && latin.hunks.isEmpty && latin.status == .added)
    let text = Git.untrackedDiff(path: "c.txt", data: Data("héllo\nworld\n".utf8))
    #expect(!text.isBinary && text.added == 2 && text.status == .added)
}

@Suite(.serialized) struct ReviewFixesGit {
    private func repo(_ name: String) throws -> String {
        let dir = tempDir(name)
        try sh("git", ["init", "-q", "-b", "main"], dir)
        try write(dir, "a.txt", "one\n")
        try sh("git", ["add", "."], dir)
        try sh("git", ["commit", "-q", "-m", "base"], dir)
        return dir
    }

    @Test func untrackedBinaryFileInTheWorkingCopy() async throws {
        let dir = try repo("rfbin")
        try Data([0, 1, 2, 255, 0, 3]).write(to: URL(fileURLWithPath: dir + "/shot.png"))
        try write(dir, "note.txt", "hi\n")
        let d = try await Git(root: dir).diff(.uncommitted)
        let by = Dictionary(uniqueKeysWithValues: d.map { ($0.path, $0) })
        #expect(by["shot.png"]?.isBinary == true)
        #expect(by["shot.png"]?.hunks.isEmpty == true)
        #expect(by["note.txt"]?.isBinary == false && by["note.txt"]?.added == 1)
    }

    @Test func mergeCommitShowsWhatItBroughtIn() async throws {
        let dir = try repo("rfmerge")
        try sh("git", ["checkout", "-q", "-b", "feat"], dir)
        try write(dir, "b.txt", "feature\n")
        try write(dir, "a.txt", "one\nfrom feat\n")
        try sh("git", ["add", "."], dir)
        try sh("git", ["commit", "-q", "-m", "feature"], dir)
        try sh("git", ["checkout", "-q", "main"], dir)
        try write(dir, "c.txt", "main\n")
        try sh("git", ["add", "."], dir)
        try sh("git", ["commit", "-q", "-m", "on main"], dir)
        try sh("git", ["merge", "-q", "--no-ff", "-m", "merge feat", "feat"], dir)

        let vcs = Git(root: dir)
        let head = try #require(try await vcs.resolve("HEAD"))
        let d = try await vcs.diff(.commit(head))
        // Against the first parent (main): the feature's files, not main's own.
        #expect(Set(d.map(\.path)) == ["a.txt", "b.txt"])
        #expect(d.first { $0.path == "b.txt" }?.status == .added)
        #expect(d.first { $0.path == "a.txt" }?.added == 1)
        // An ordinary commit is unchanged by the flag.
        let plain = try await vcs.diff(.commit("\(head)^1"))
        #expect(plain.map(\.path) == ["c.txt"])
    }

    @Test func commitsOnTheDefaultBranchCountFromTheSessionStart() async throws {
        let dir = try repo("rfmain")
        let start = try #require(Git.commit(ofSnapshot: try await Git(root: dir).snapshot()))
        try write(dir, "a.txt", "one\ntwo\n")
        try sh("git", ["commit", "-q", "-am", "session work"], dir)

        // No remote and on main: the merge base is HEAD, so the session's commit isn't listed.
        #expect(try await Git(root: dir).log(revset: nil).isEmpty)
        let vcs = Git(root: dir, sessionStart: start)
        #expect(try await vcs.log(revset: nil).map(\.subject) == ["session work"])
        #expect(try await vcs.history(limit: 5).map(\.subject) == ["base"])
        #expect(try await vcs.diff(.workspaceBase).map(\.path) == ["a.txt"])
    }

    @Test func aSnapshotOfADirtyTreeStillGivesTheSessionStart() async throws {
        let dir = try repo("rfdirty")
        try write(dir, "a.txt", "one\nuncommitted\n")   // the snapshot is a stash commit on top of HEAD
        let start = try #require(Git.commit(ofSnapshot: try await Git(root: dir).snapshot()))
        try sh("git", ["commit", "-q", "-am", "session work"], dir)
        let log = try await Git(root: dir, sessionStart: start).log(revset: nil)
        #expect(log.map(\.subject) == ["session work"])
    }

    @Test func aBranchKeepsItsForkPointAsBase() async throws {
        let dir = try repo("rfbranch")
        try sh("git", ["checkout", "-q", "-b", "feat"], dir)
        try write(dir, "a.txt", "one\nbefore the session\n")
        try sh("git", ["commit", "-q", "-am", "earlier on the branch"], dir)
        let start = try #require(Git.commit(ofSnapshot: try await Git(root: dir).snapshot()))
        try write(dir, "a.txt", "one\nbefore the session\nin the session\n")
        try sh("git", ["commit", "-q", "-am", "session work"], dir)
        let log = try await Git(root: dir, sessionStart: start).log(revset: nil)
        #expect(log.map(\.subject) == ["session work", "earlier on the branch"])
    }
}

// MARK: - ProjectEnv

@Test func envrcLookupIsNotRememberedForGood() throws {
    let dir = tempDir("envmemo")
    let env = ProjectEnv()
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    // The temp folder may sit under an .envrc of its own; whatever the answer is now, it must change below.
    let before = env.memoRoot(dir, now: t0)
    #expect(before != dir)

    try write(dir, ".envrc", "export FOO=1\n")
    // Within the window the answer is reused.
    #expect(env.memoRoot(dir, now: t0.addingTimeInterval(ProjectEnv.rootMemoTTL - 1)) == before)
    // After it, the new .envrc is found (a nil used to be kept for the app's life).
    #expect(env.memoRoot(dir, now: t0.addingTimeInterval(ProjectEnv.rootMemoTTL + 1)) == dir)

    // And one that is removed stops being reported.
    try FileManager.default.removeItem(atPath: dir + "/.envrc")
    #expect(env.memoRoot(dir, now: t0.addingTimeInterval(3 * ProjectEnv.rootMemoTTL)) == before)
}
