import Foundation
import Testing
@testable import DashyCore

@Suite struct ContentSearchTests {
    @Test func parsesRipgrepJSONWithUnicodeOffsets() {
        let json = #"{"type":"begin","data":{"path":{"text":"a.swift"}}}"# + "\n"
            + #"{"type":"match","data":{"path":{"text":"a.swift"},"lines":{"text":"é listFiles()\n"},"line_number":7,"submatches":[{"match":{"text":"listFiles"},"start":3,"end":12}]}}"# + "\n"
            + #"{"type":"summary","data":{}}"#
        let r = ContentSearch.parseRipgrep(json)
        #expect(r.hits == [ContentHit(path: "a.swift", line: 7, text: "é listFiles()", ranges: [2..<11])])
        #expect(!r.truncated)
    }

    @Test func parsesGrepOutputAndFindsRanges() {
        let r = ContentSearch.parseGrep("./Sources/a.swift:3:let Foo = foo\nnot a hit\n", query: "foo", caseSensitive: false, regex: false)
        #expect(r.hits.count == 1)
        #expect(r.hits[0].path == "Sources/a.swift")
        #expect(r.hits[0].line == 3)
        #expect(r.hits[0].ranges == [4..<7, 10..<13])
    }

    @Test func searchesFolderAndSkipsMetadata() async throws {
        let dir = tempDir("csearch")
        try write(dir, "a.txt", "one\nNeedle here\n")
        try FileManager.default.createDirectory(atPath: dir + "/.git", withIntermediateDirectories: true)
        try write(dir, ".git/x.txt", "needle in git\n")
        let r = try await ContentSearch.search(root: dir, query: "needle", caseSensitive: false, regex: false)
        #expect(r.hits.map(\.path) == ["a.txt"])
        #expect(r.hits.first?.line == 2)
        let cs = try await ContentSearch.search(root: dir, query: "needle", caseSensitive: true, regex: false)
        #expect(cs.hits.isEmpty)
        let re = try await ContentSearch.search(root: dir, query: "Need.e", caseSensitive: true, regex: true)
        #expect(re.hits.count == 1)
    }
}
