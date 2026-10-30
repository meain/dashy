import Foundation
import Testing
@testable import DashyCore

private func hunk(old: (Int, Int), new: (Int, Int)) -> DiffHunk {
    DiffHunk(oldStart: old.0, oldCount: old.1, newStart: new.0, newCount: new.1, lines: [])
}

@Suite struct DiffExpansionTests {
    @Test func gapsAroundTwoHunks() {
        // Hunk 1 adds two lines at 10-11 (old 10), hunk 2 replaces line 30 (old 28).
        let g = DiffExpansion.gaps([hunk(old: (8, 5), new: (8, 7)), hunk(old: (26, 5), new: (28, 5))])
        #expect(g.count == 3)
        #expect(g[0].lo == 1 && g[0].hi == 7 && g[0].delta == 0 && g[0].isFirst)
        // After hunk 1 (new 8...14) and before hunk 2 (new 28): old numbers trail new by two.
        #expect(g[1].lo == 15 && g[1].hi == 27 && g[1].delta == -2)
        #expect(g[2].lo == 33 && g[2].hi == nil && g[2].delta == -2 && g[2].isLast)
    }

    @Test func revealShowsTopAndBottomAndKeepsTheRest() {
        let file = (1...40).map { "line \($0)" }
        let gap = DiffExpansion.gaps([hunk(old: (20, 3), new: (20, 3))])[0]  // lines 1...19 hidden
        let v = DiffExpansion.visible(gap, file: file, reveal: GapReveal(top: 2, bottom: 3))
        #expect(v.top.map(\.newLine) == [1, 2])
        #expect(v.bottom.map(\.newLine) == [17, 18, 19])
        #expect(v.hidden == 14)
        #expect(v.bottom.first?.oldLine == 17 && v.bottom.first?.text == "line 17")
        // Asking for more than exists shows everything once.
        let all = DiffExpansion.visible(gap, file: file, reveal: GapReveal(top: 100, bottom: 100))
        #expect(all.top.count == 19 && all.bottom.isEmpty && all.hidden == 0)
    }

    @Test func gapAfterLastHunkNeedsTheFile() {
        let gap = DiffExpansion.gaps([hunk(old: (1, 3), new: (1, 3))]).last!
        #expect(DiffExpansion.visible(gap, file: nil, reveal: GapReveal()).hidden == nil)
        let v = DiffExpansion.visible(gap, file: ["a", "b", "c", "d", "e"], reveal: GapReveal(top: 1))
        #expect(v.top.map(\.text) == ["d"] && v.hidden == 1)
    }

    @Test func pureDeletionHunkPointsAtTheLineBefore() {
        // Deleting old lines 5-6 leaves new line 4 as the last line before the change.
        let g = DiffExpansion.gaps([hunk(old: (5, 2), new: (4, 0))])
        #expect(g[0].lo == 1 && g[0].hi == 4)
        #expect(g[1].lo == 5 && g[1].delta == 2)
    }

    @Test func splitLinesDropsTrailingNewline() {
        #expect(DiffExpansion.splitLines("a\nb\n") == ["a", "b"])
        #expect(DiffExpansion.splitLines("a\n\nb") == ["a", "", "b"])
    }

    @Test func fileContentAtACommit() async throws {
        let dir = tempDir("expand-jj")
        try sh("jj", ["git", "init"], dir)
        try write(dir, "f.txt", "one\ntwo\n")
        try sh("jj", ["describe", "-m", "first"], dir)
        try sh("jj", ["new"], dir)
        try write(dir, "f.txt", "one\ntwo\nthree\n")
        let vcs = JJ(root: dir)
        let log = try await vcs.log(revset: nil)
        let first = try #require(log.first { $0.subject == "first" })
        #expect(try await vcs.fileContent("f.txt", at: first.id) == "one\ntwo\n")
        #expect(try await vcs.fileContent("f.txt", at: "@") == "one\ntwo\nthree\n")

        let g = tempDir("expand-git")
        try sh("git", ["init", "-q", "-b", "main"], g)
        try write(g, "a b.txt", "x\ny\n")
        try sh("git", ["add", "."], g)
        try sh("git", ["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "-m", "c"], g)
        let git = Git(root: g)
        let sha = try #require(try await git.log(revset: "HEAD").first).commitId
        #expect(try await git.fileContent("a b.txt", at: sha) == "x\ny\n")
    }
}
