import CryptoKit
import Foundation
import Testing
@testable import DashyCore

/// The review speed work: fingerprints and marks looked up once, the line diff bounded, the Files listing,
/// `Shell.run`'s timeout and cancellation, and the editor's line table.
@Suite(.serialized) struct ReviewSpeed {
    private func file(_ path: String, lines: Int, seed: Int = 0) -> FileDiff {
        let ls = (0..<lines).map { DiffLine(kind: $0 % 3 == 0 ? .removed : .added, text: "line \($0 + seed) of \(path)",
                                            oldLine: $0 % 3 == 0 ? $0 + 1 : nil, newLine: $0 % 3 == 0 ? nil : $0 + 1) }
        return FileDiff(path: path, status: .modified, hunks: [DiffHunk(oldStart: 1, oldCount: lines, newStart: 1, newCount: lines, lines: ls)])
    }

    /// The fingerprint as it was computed before (one hash update per line); stored marks depend on the exact value.
    private func referenceFingerprint(_ f: FileDiff) -> String {
        var h = SHA256()
        h.update(data: Data("\(f.status.rawValue)|\(f.oldPath ?? "")|\(f.isBinary)\n".utf8))
        for hunk in f.hunks {
            for l in hunk.lines { h.update(data: Data("\(l.kind)|\(l.oldLine ?? -1)|\(l.newLine ?? -1)|\(l.text)\n".utf8)) }
        }
        return h.finalize().prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Fingerprints and marks

    @Test func fingerprintUnchanged() {
        let ctx = DiffLine(kind: .context, text: "  ünïcode ✓ \t tabs", oldLine: 4, newLine: 5)
        let files = [file("a.go", lines: 40), FileDiff(path: "b", oldPath: "c", status: .renamed, hunks: [], isBinary: true),
                     FileDiff(path: "d", status: .added, hunks: [DiffHunk(oldStart: 0, oldCount: 0, newStart: 1, newCount: 1, lines: [ctx]),
                                                                 DiffHunk(oldStart: 9, oldCount: 1, newStart: 9, newCount: 0, lines: [])])]
        for f in files { #expect(FileMark.fingerprint(f) == referenceFingerprint(f)) }
    }

    @Test func fingerprintsHashedOncePerStoredDiff() {
        var cache = DiffFingerprints()
        let one = [file("a", lines: 10), file("b", lines: 10)]
        var diffs: [String: [FileDiff]] = ["c1": one]
        cache.update(old: [:], new: diffs)
        #expect(cache.hashed == 2)
        #expect(cache.prints("c1") == one.map(FileMark.fingerprint))

        // Another commit loads: only its files are hashed.
        var next = diffs
        next["c2"] = [file("c", lines: 5)]
        cache.update(old: diffs, new: next)
        diffs = next
        #expect(cache.hashed == 3)

        // Storing the same diff again (a reload that read the same working copy) hashes nothing.
        next = diffs
        next["c1"] = diffs["c1"]
        cache.update(old: diffs, new: next)
        #expect(cache.hashed == 3)

        // The working copy changed: only that key is hashed again; a commit gone from the rail is dropped.
        let changed = [file("a", lines: 11)]
        next = ["c1": changed]
        cache.update(old: diffs, new: next)
        #expect(cache.hashed == 4)
        #expect(cache.prints("c1") == [FileMark.fingerprint(changed[0])])
        #expect(cache.prints("c2") == nil)
    }

    @Test func markIndexLastWins() {
        let a = UUID(), b = UUID()
        let marks = [FileMark(agentId: a, repoRoot: "/r", change: "x", commitId: nil, path: "f", fingerprint: "old"),
                     FileMark(agentId: b, repoRoot: "/r", change: "x", commitId: nil, path: "f", fingerprint: "other"),
                     FileMark(agentId: a, repoRoot: "/r", change: "x", commitId: nil, path: "f", fingerprint: "new")]
        let idx = FileMarkIndex(marks)
        #expect(idx.mark(agent: a, repoRoot: "/r", change: "x", path: "f")?.fingerprint == "new")
        #expect(idx.mark(agent: b, repoRoot: "/r", change: "x", path: "f")?.fingerprint == "other")
        #expect(idx.mark(agent: a, repoRoot: "/r", change: "y", path: "f") == nil)
    }

    @MainActor @Test func storeMarkLookupFollowsChanges() {
        let store = AgentStore(persistence: nil)
        let a = UUID()
        #expect(store.fileMark(for: a, repoRoot: "/r", change: "x", path: "f") == nil)
        store.setFileReviewed(a, repoRoot: "/r", change: "x", commitId: nil, path: "f", fingerprint: "1", reviewed: true)
        #expect(store.fileMark(for: a, repoRoot: "/r", change: "x", path: "f")?.fingerprint == "1")
        store.setFileReviewed(a, repoRoot: "/r", change: "x", commitId: nil, path: "f", fingerprint: "2", reviewed: true)
        #expect(store.fileMark(for: a, repoRoot: "/r", change: "x", path: "f")?.fingerprint == "2")
        // Edited in place (as adoptWorkingCopyMarks does): the index follows.
        store.fileMarks[0].change = "y"
        #expect(store.fileMark(for: a, repoRoot: "/r", change: "x", path: "f") == nil)
        #expect(store.fileMark(for: a, repoRoot: "/r", change: "y", path: "f")?.fingerprint == "2")
        store.setFileReviewed(a, repoRoot: "/r", change: "y", commitId: nil, path: "f", fingerprint: "2", reviewed: false)
        #expect(store.fileMark(for: a, repoRoot: "/r", change: "y", path: "f") == nil)
    }

    @Test func largeDiffThreshold() {
        #expect(!ReviewFolding.isLarge(file("a", lines: ReviewFolding.largeDiffLines)))
        #expect(ReviewFolding.isLarge(file("a", lines: ReviewFolding.largeDiffLines + 1)))
        let f = file("a", lines: 30)
        #expect(f.changedLines == f.added + f.removed && f.added == 20 && f.removed == 10)
    }

    // MARK: Line diff

    private func check(_ a: [String], _ b: [String], _ out: [DiffLine]) {
        #expect(out.filter { $0.kind != .added }.map(\.text) == a)
        #expect(out.filter { $0.kind != .removed }.map(\.text) == b)
    }

    @Test func lineDiffUnrelatedLargeTexts() {
        let a = (0..<3_000).map { "old line \($0) \(UUID().uuidString)" }
        let b = (0..<3_000).map { "new line \($0) \(UUID().uuidString)" }
        let start = Date()
        let out = LineDiff.diff(a, b)
        // Before, this kept a copy of V (12,002 ints) per step for 6,000 steps: about 0.5 GB and seconds of copying.
        #expect(Date().timeIntervalSince(start) < 2)
        check(a, b, out)
        #expect(out.filter { $0.kind == .removed }.count == 3_000)
        #expect(out.filter { $0.kind == .added }.count == 3_000)
    }

    @Test func lineDiffStillMinimal() {
        let a = (0..<500).map { "line \($0)" }
        var b = a
        b[10] = "changed 10"
        b.remove(at: 200)
        b.insert("inserted", at: 300)
        let out = LineDiff.diff(a, b)
        check(a, b, out)
        #expect(out.filter { $0.kind == .removed }.count == 2)
        #expect(out.filter { $0.kind == .added }.count == 2)
        // Interleaved edits on both sides (no shared prefix or suffix to trim).
        let c = (0..<60).map { $0 % 4 == 0 ? "x\($0)" : "l\($0)" }
        let d = (0..<60).map { $0 % 5 == 0 ? "y\($0)" : "l\($0)" }
        let cd = LineDiff.diff(c, d)
        check(c, d, cd)
        #expect(cd.filter { $0.kind == .context }.count == (0..<60).filter { $0 % 4 != 0 && $0 % 5 != 0 }.count)
    }

    @Test func lineDiffFallsBackAboveTheLimit() {
        let a = (0..<50).map { "a\($0)" }, b = (0..<50).map { $0 % 2 == 0 ? "a\($0)" : "b\($0)" }
        let ops = LineDiff.myers(a, b, maxEdits: 10)
        #expect(ops.count == 100)
        #expect(ops.prefix(50).allSatisfy { if case .delete = $0 { true } else { false } })
        let exact = LineDiff.myers(a, b)
        #expect(exact.filter { if case .equal = $0 { true } else { false } }.count == 25)
    }

    // MARK: Shell

    @Test func shellTimeoutStopsTheChild() async throws {
        let start = Date()
        do {
            _ = try await Shell.run("sleep", ["30"], cwd: NSTemporaryDirectory(), allowFailure: true, timeout: 0.3)
            Issue.record("expected a timeout")
        } catch let e as ShellError {
            #expect(e.status == Shell.timedOutStatus)
            #expect(e.summary.contains("timed out"))
        }
        #expect(Date().timeIntervalSince(start) < 5)
    }

    @Test func shellCancelStopsTheChild() async throws {
        let start = Date()
        let task = Task { try await Shell.run("sleep", ["30"], cwd: NSTemporaryDirectory()) }
        try await Task.sleep(nanoseconds: 200_000_000)
        task.cancel()
        let result = await task.result
        #expect(Date().timeIntervalSince(start) < 5)
        switch result {
        case .success: Issue.record("expected cancellation")
        case .failure(let e): #expect(e is CancellationError)
        }
        // Already cancelled: nothing is started.
        let pre = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await Shell.run("sleep", ["30"], cwd: NSTemporaryDirectory())
        }
        if case .success = await pre.result { Issue.record("expected cancellation") }
        // A normal run is unaffected.
        #expect(try await Shell.run("echo", ["hi"], cwd: NSTemporaryDirectory()) == "hi\n")
    }

    // MARK: Files listing

    private func write(_ dir: String, _ file: String, _ text: String) throws {
        let full = (dir as NSString).appendingPathComponent(file)
        try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: full, atomically: true, encoding: .utf8)
    }

    @Test func gitListingSkipsIgnoredAndDeleted() async throws {
        let dir = tempDir("listgit")
        try sh("git", ["init", "-q", "-b", "main"], dir)
        try write(dir, ".gitignore", "build/\n")
        try write(dir, "src/a.swift", "a\n")
        try write(dir, "gone.txt", "x\n")
        try sh("git", ["add", "."], dir)
        try sh("git", ["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "init"], dir)
        try write(dir, "new.txt", "untracked\n")
        try write(dir, "build/out.o", "junk\n")
        try FileManager.default.removeItem(atPath: dir + "/gone.txt")
        let vcs = Git(root: dir)
        let tracked = await FolderFiles.listing(dir, vcs: vcs, includeIgnored: false)
        #expect(tracked.paths == [".gitignore", "new.txt", "src/a.swift"])
        #expect(!tracked.truncated)
        let all = await FolderFiles.listing(dir, vcs: vcs, includeIgnored: true)
        #expect(all.paths == [".gitignore", "build/out.o", "new.txt", "src/a.swift"])
        // A folder inside the repo lists relative to itself.
        let sub = await FolderFiles.listing(dir + "/src", vcs: vcs, includeIgnored: false)
        #expect(sub.paths == ["a.swift"])
        // No repository: the walk.
        let plain = await FolderFiles.listing(dir, vcs: nil, includeIgnored: false)
        #expect(plain.paths.contains("build/out.o"))
    }

    @Test func jjListingSkipsIgnored() async throws {
        let dir = tempDir("listjj")
        try sh("jj", ["git", "init"], dir)
        try write(dir, ".gitignore", "target/\n")
        try write(dir, "lib.rs", "fn main() {}\n")
        try write(dir, "target/debug/app", "bin\n")
        let vcs = JJ(root: dir)
        let tracked = await FolderFiles.listing(dir, vcs: vcs, includeIgnored: false)
        #expect(tracked.paths == [".gitignore", "lib.rs"])
        let all = await FolderFiles.listing(dir, vcs: vcs, includeIgnored: true)
        #expect(all.paths.contains("target/debug/app"))
        // Without a snapshot jj still answers from the last one.
        let quiet = vcs.withoutSnapshot()
        #expect(quiet.ignoresWorkingCopy)
        #expect(try await quiet.log(revset: "@").count == 1)
    }

    @Test func gitBaseFindsTheDefaultBranch() async throws {
        let dir = tempDir("gitbase")
        try sh("git", ["init", "-q", "-b", "main"], dir)
        let git = ["-c", "user.email=t@t", "-c", "user.name=t"]
        try write(dir, "a", "1\n")
        try sh("git", ["add", "."], dir)
        try sh("git", git + ["commit", "-qm", "one"], dir)
        let mainSha = try Shell.runSync("git", ["rev-parse", "HEAD"], cwd: dir).trimmingCharacters(in: .whitespacesAndNewlines)
        try sh("git", ["checkout", "-qb", "feature"], dir)
        try write(dir, "a", "2\n")
        try sh("git", git + ["commit", "-qam", "two"], dir)
        let vcs = Git(root: dir)
        #expect(try await vcs.base() == mainSha)
        let log = try await vcs.log(revset: nil, base: mainSha)
        #expect(log.map(\.subject) == ["two"])
        #expect(try await vcs.log(revset: nil).map(\.subject) == ["two"])
        #expect(try await vcs.history(limit: 5, base: mainSha).map(\.subject) == ["one"])
    }

    // MARK: Editor lines

    @Test func lineStartsMatchesCounting() {
        func counted(_ offset: Int, _ s: NSString) -> Int {
            var n = 1
            for i in 0..<min(offset, s.length) where s.character(at: i) == 10 { n += 1 }
            return n
        }
        for text in ["", "a", "\n", "a\nb", "a\nb\n", "\n\n\nx", "héllo ✓\n😀 two\nthree"] {
            let s = text as NSString
            let t = LineStarts(s)
            #expect(t.length == s.length)
            for o in 0...(s.length + 2) { #expect(t.line(at: o) == counted(o, s), "\(text.debugDescription) at \(o)") }
        }
        // Bigger than one read chunk.
        let big = String(repeating: "0123456789\n", count: 3_000) as NSString
        let t = LineStarts(big)
        #expect(t.count == 3_001)
        #expect(t.line(at: big.length) == 3_001)
        #expect(t.line(at: 11 * 1_500 + 3) == 1_501)
    }
}
