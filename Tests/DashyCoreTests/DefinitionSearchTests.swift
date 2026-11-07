import Foundation
import Testing
@testable import DashyCore

@Suite struct DefinitionSearchTests {
    /// (extension, word, lines that are definitions, lines that are not)
    static let cases: [(String, String, [String], [String])] = [
        ("go", "test", ["func test(url string) (string, error) {", "func (s *blah) test(filename string) string {", "type test struct {", "type test interface {",
                        "var test = 1", "const test = 2", "test := 1234", "a, test := f()", "func test[T any](x T) {"],
         ["func testnot() {", "if test == 1234 {", "return test(1)", "// test"]),
        ("swift", "test", ["func test(asdf)", "func test<Value: Protocol>()", "let test = 1234", "private lazy var test: Foo", "struct test: Codable",
                           "class test<Value: Codable>", "typealias test = Int", "    case test", "enum test {"],
         ["func testnot()", "class testnot:", "if test == 1 {", "case .test:"]),
        ("ts", "test", ["function test(a) {", "const test = 1", "class test extends B {", "interface test {", "type test = string",
                        "  private async test(a: string) {", "  test = (a) => a", "test: function() {"],
         ["testnot()", "return test(1)", "if (test === 1) {"]),
        ("py", "test", ["def test(a):", "class test(object):", "test = 1", "    test: int = 3"], ["def testnot():", "if test == 1:", "print(test)"]),
        ("kt", "test", ["fun test(a: Int)", "fun <T> Foo.test()", "val test = 1", "private var test: Int", "data class test(val a: Int)", "object test {"],
         ["fun testnot()", "if (test == 1)"]),
        ("nix", "test", ["  test = 1;", "test = { a = 1; };"], ["  testnot = 1;", "a == test"]),
        ("sh", "test", ["test() {", "function test {", "export test=1", "  local test=2", "test=3"], ["testnot() {", "echo $test", "if [ $test = 1 ]"]),
    ]

    @Test func rulesMatchDefinitionsOnly() throws {
        for (ext, word, yes, no) in Self.cases {
            let lang = try #require(DefinitionSearch.language(forExtension: ext))
            let res = lang.rules.map { try! NSRegularExpression(pattern: $0.pattern.replacingOccurrences(of: "JJJ", with: word)) }
            func matches(_ s: String) -> Bool { res.contains { $0.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil } }
            for s in yes { #expect(matches(s), "\(ext): should match \(s)") }
            for s in no { #expect(!matches(s), "\(ext): should not match \(s)") }
        }
    }

    @Test func identifierUnderCaret() {
        let text = "let x = vcs.listFiles()"
        #expect(DefinitionSearch.identifier(in: text, at: 14)?.word == "listFiles")
        #expect(DefinitionSearch.identifier(in: text, at: 20)?.word == "listFiles")   // right after the word
        #expect(DefinitionSearch.identifier(in: text, at: 7) == nil)                  // on " = "
        #expect(DefinitionSearch.identifier(in: "x = 123", at: 5) == nil)
        #expect(DefinitionSearch.identifier(in: "foo_bar9", at: 0)?.word == "foo_bar9")
        #expect(DefinitionSearch.identifier(in: "", at: 0) == nil)
    }

    @Test func ranksSameFileThenNearestThenDirThenTestsLast() {
        func h(_ p: String, _ l: Int) -> DefinitionHit { DefinitionHit(path: p, line: l, text: "", kind: "function") }
        let ranked = DefinitionSearch.rank([h("z/a_test.go", 1), h("other/b.go", 1), h("pkg/x/c.go", 1), h("pkg/x/cur.go", 90), h("pkg/x/cur.go", 10), h("pkg/x/cur.go", 40)],
                                           currentPath: "pkg/x/cur.go", currentLine: 50)
        #expect(ranked.map(\.id) == ["pkg/x/cur.go:40", "pkg/x/cur.go:10", "pkg/x/cur.go:90", "pkg/x/c.go:1", "other/b.go:1", "z/a_test.go:1"])
    }

    @Test func dropsTheCaretsOwnLineUnlessAlone() {
        func h(_ l: Int) -> DefinitionHit { DefinitionHit(path: "a.go", line: l, text: "", kind: "function") }
        #expect(DefinitionSearch.rank([h(5), h(9)], currentPath: "a.go", currentLine: 5).map(\.line) == [9])
        #expect(DefinitionSearch.rank([h(5)], currentPath: "a.go", currentLine: 5).map(\.line) == [5])
    }

    @Test func findsDefinitionsInFolder() async throws {
        let dir = tempDir("defsearch")
        try write(dir, "a.go", "package a\n\nfunc listFiles() {}\nfunc other() { listFiles() }\n")
        try write(dir, "b.py", "def listFiles():\n    pass\n")
        try write(dir, "c_test.go", "func listFiles() {}\n")
        let hits = try await DefinitionSearch.search(root: dir, word: "listFiles", currentPath: "z.go", currentLine: 1)
        #expect(hits.map(\.id) == ["a.go:3", "c_test.go:1"])   // the python file is another language, the call isn't a definition
        #expect(hits.first?.kind == "function")
        #expect(try await DefinitionSearch.search(root: dir, word: "nothingHere", currentPath: "z.go", currentLine: 1).isEmpty)
    }

    @Test func wholeWordSearchSkipsLongerNames() async throws {
        let dir = tempDir("wordsearch")
        try write(dir, "a.txt", "use listFiles here\nlistFilesAll is different\n")
        let r = try await ContentSearch.search(root: dir, query: "listFiles", caseSensitive: true, regex: false, wholeWord: true)
        #expect(r.hits.map(\.line) == [1])
    }
}
