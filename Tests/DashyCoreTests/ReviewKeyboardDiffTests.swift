import Foundation
import Testing
@testable import DashyCore

// MARK: - Word-level diff

private func text(_ s: String, _ ranges: [Range<Int>]) -> [String] {
    let u = Array(s.utf16)
    return ranges.map { String(decoding: u[$0], as: UTF16.self) }
}

@Test func intralineMarksTheChangedWord() throws {
    let old = "let total = price * count", new = "let total = price * quantity"
    let (o, n) = try #require(IntralineDiff.pair(old, new))
    #expect(text(old, o) == ["count"])
    #expect(text(new, n) == ["quantity"])
}

@Test func intralineJoinsAChangedPhraseAcrossSpaces() throws {
    let old = "return a + b // old note", new = "return a + b // brand new note"
    let (o, n) = try #require(IntralineDiff.pair(old, new))
    #expect(text(old, o) == ["old"])
    #expect(text(new, n) == ["brand new"])
}

@Test func intralineMarksAnInsertionOnOneSideOnly() throws {
    let old = "foo(a, b)", new = "foo(a, b, c)"
    let (o, n) = try #require(IntralineDiff.pair(old, new))
    #expect(o.isEmpty)
    #expect(text(new, n) == [", c"])
}

@Test func intralineSkipsPairsThatAreTooDifferentOrTooLong() {
    #expect(IntralineDiff.pair("import Foundation", "struct Widget: View {}") == nil)
    #expect(IntralineDiff.pair("same", "same") == nil)
    #expect(IntralineDiff.pair("", "x") == nil)
    let long = String(repeating: "a ", count: 600)
    #expect(IntralineDiff.pair(long + "x", long + "y") == nil)
}

@Test func intralineOffsetsAreInTheUntabbedText() throws {
    let old = "\tvalue = 1", new = "\tvalue = 2"
    let (o, n) = try #require(IntralineDiff.pair(old, new))
    #expect(o == [12..<13])
    #expect(n == [12..<13])
}

@Test func intralinePairsRunsInAHunkAndLeavesTheRestAlone() {
    let lines = [
        DiffLine(kind: .context, text: "func f() {", oldLine: 1, newLine: 1),
        DiffLine(kind: .removed, text: "    let x = 1", oldLine: 2, newLine: nil),
        DiffLine(kind: .removed, text: "    let y = 2", oldLine: 3, newLine: nil),
        DiffLine(kind: .added, text: "    let x = 10", oldLine: nil, newLine: 2),
        DiffLine(kind: .context, text: "}", oldLine: 4, newLine: 3),
        DiffLine(kind: .added, text: "    let z = 3", oldLine: nil, newLine: 4),
    ]
    let m = IntralineDiff.marks(lines)
    #expect(Set(m.keys) == [1, 3])   // y has no partner; z follows context, not a removal
    #expect(text("    let x = 1", m[1]!) == ["1"])
    #expect(text("    let x = 10", m[3]!) == ["10"])
}

// MARK: - Whitespace flags

@Test func whitespaceFlagsForJJAndGit() {
    #expect(DiffOptions.whitespaceFlags(false).isEmpty)
    #expect(DiffOptions.whitespaceFlags(true) == ["--ignore-all-space"])
    #expect(JJ.diffArgs("diff", ignoreWhitespace: true, ["-r", "@"]) == ["diff", "--git", "--ignore-all-space", "-r", "@"])
    #expect(JJ.diffArgs("interdiff", ignoreWhitespace: false, ["--from", "a", "--to", "b"]) == ["interdiff", "--git", "--from", "a", "--to", "b"])
    #expect(Git.diffArgs("show", ignoreWhitespace: true, ["--format=", "c"]) == ["show", "--ignore-all-space", "--format=", "c"])
    #expect(Git.diffArgs("diff", ignoreWhitespace: false, ["HEAD"]) == ["diff", "HEAD"])
    let g = DiffOptions.ignoringWhitespace(Git(root: "/tmp"), true) as? Git
    #expect(g?.ignoresWhitespace == true)
    #expect((DiffOptions.ignoringWhitespace(g!, false) as? Git)?.ignoresWhitespace == false)
}

@Suite(.serialized) struct WhitespaceDiffRepos {
    @Test func gitIgnoresWhitespaceOnlyChanges() async throws {
        let dir = tempDir("ws-git")
        try sh("git", ["init", "-q", "-b", "main"], dir)
        try write(dir, "f.txt", "a\nb\nc\n")
        try write(dir, "g.txt", "x\n")
        try sh("git", ["add", "."], dir)
        try sh("git", ["commit", "-qm", "init"], dir)
        try write(dir, "f.txt", "a\n    b\nc\n")
        try write(dir, "g.txt", "y\n")
        let git = Git(root: dir)
        #expect(Set(try await git.diff(.uncommitted).map(\.path)) == ["f.txt", "g.txt"])
        let ws = try await git.ignoringWhitespace().diff(.uncommitted)
        // git leaves a whitespace-only file out altogether.
        #expect(ws.map(\.path) == ["g.txt"])
        try sh("git", ["commit", "-qam", "two"], dir)
        let head = try await git.ignoringWhitespace().diff(.commit("HEAD"))
        #expect(head.map(\.path) == ["g.txt"])
    }

    @Test func jjIgnoresWhitespaceOnlyChanges() async throws {
        let dir = tempDir("ws-jj")
        try sh("jj", ["git", "init"], dir)
        try write(dir, "f.txt", "a\nb\nc\n")
        try write(dir, "g.txt", "x\n")
        try sh("jj", ["new"], dir)
        try write(dir, "f.txt", "a\n    b\nc\n")
        try write(dir, "g.txt", "y\n")
        let jj = JJ(root: dir)
        let full = try await jj.diff(.uncommitted)
        #expect(full.first { $0.path == "f.txt" }?.hunks.isEmpty == false)
        let ws = try await jj.ignoringWhitespace().diff(.uncommitted)
        // jj keeps the file but with no hunks.
        #expect(ws.first { $0.path == "f.txt" }?.hunks.isEmpty ?? true)
        #expect(ws.first { $0.path == "g.txt" }?.added == 1)
    }
}

// MARK: - Hunk and comment navigation

private func hunk(_ start: Int, _ kinds: [DiffLine.Kind]) -> DiffHunk {
    var o = start, n = start
    let lines = kinds.map { k -> DiffLine in
        defer {
            if k != .added { o += 1 }
            if k != .removed { n += 1 }
        }
        return DiffLine(kind: k, text: "l", oldLine: k == .added ? nil : o, newLine: k == .removed ? nil : n)
    }
    return DiffHunk(oldStart: start, oldCount: 0, newStart: start, newCount: 0, lines: lines)
}

@Test func hunkStopsLandOnTheFirstChangedLine() {
    let hunks = [hunk(1, [.context, .context, .removed, .added]), hunk(20, [.added]), hunk(40, [.context])]
    #expect(DiffNavigation.hunkStops(hunks) == [
        DiffNavigation.offset(hunk: 0, line: 2), DiffNavigation.offset(hunk: 1, line: 0), DiffNavigation.offset(hunk: 2, line: 0),
    ])
    let l = DiffNavigation.line(at: DiffNavigation.offset(hunk: 0, line: 2), in: hunks)
    #expect(l?.kind == .removed && l?.oldLine == 3)
}

@Test func stepGoesThroughFilesInOrderAndStopsAtTheEnds() {
    typealias P = DiffNavigation.Position
    let stops = [P(file: 0, offset: 5), P(file: 0, offset: 2_000_000), P(file: 2, offset: 1)]
    // No position yet: the first or the last.
    #expect(DiffNavigation.step(stops, from: nil, dir: 1) == 0)
    #expect(DiffNavigation.step(stops, from: nil, dir: -1) == 2)
    // From inside the first hunk of file 0: the next hunk, then file 2 (file 1 has none).
    #expect(DiffNavigation.step(stops, from: P(file: 0, offset: 7), dir: 1) == 1)
    #expect(DiffNavigation.step(stops, from: P(file: 0, offset: 2_000_000), dir: 1) == 2)
    #expect(DiffNavigation.step(stops, from: P(file: 1, offset: -1), dir: 1) == 2)
    #expect(DiffNavigation.step(stops, from: P(file: 1, offset: -1), dir: -1) == 1)
    #expect(DiffNavigation.step(stops, from: P(file: 2, offset: 1), dir: 1) == nil)
    #expect(DiffNavigation.step(stops, from: P(file: 0, offset: 5), dir: -1) == nil)
    // Threads on the same line: stepping by index visits each of them.
    let same = [P(file: 0, offset: 3), P(file: 0, offset: 3), P(file: 1, offset: 0)]
    #expect(DiffNavigation.step(same, current: 0, from: same[0], dir: 1) == 1)
    #expect(DiffNavigation.step(same, current: 1, from: same[1], dir: 1) == 2)
    #expect(DiffNavigation.step(same, current: 0, from: same[0], dir: -1) == nil)
}

@Test func commentAnchorsMapToTheirLines() {
    let hunks = [hunk(1, [.context, .removed, .added, .context])]
    // Old side: the removed line 2. New side: the added line 2 and the context line 3.
    #expect(DiffNavigation.offset(number: 2, oldSide: true, in: hunks) == DiffNavigation.offset(hunk: 0, line: 1))
    #expect(DiffNavigation.offset(number: 2, oldSide: false, in: hunks) == DiffNavigation.offset(hunk: 0, line: 2))
    #expect(DiffNavigation.offset(number: 3, oldSide: false, in: hunks) == DiffNavigation.offset(hunk: 0, line: 3))
    #expect(DiffNavigation.offset(number: 99, oldSide: false, in: hunks) == nil)
}

@Test func lineMovesCrossHunksAndClampAtTheEnds() {
    let hunks = [hunk(1, [.context, .added]), hunk(10, [.removed])]
    let first = hunks[0].lines[0]
    #expect(DiffNavigation.move(first, by: -1, in: hunks) == first)
    #expect(DiffNavigation.move(first, by: 2, in: hunks) == hunks[1].lines[0])
    #expect(DiffNavigation.move(hunks[1].lines[0], by: 1, in: hunks) == hunks[1].lines[0])
}
