import Foundation
import Testing
@testable import DashyCore

@Suite struct CodeFenceTests {
    @Test func labelIsTheFirstWordLowercased() {
        #expect(CodeFence.label("Swift") == "swift")
        #expect(CodeFence.label("ts {1,3}") == "ts")
        #expect(CodeFence.label("python title=\"a.py\"") == "python")
        #expect(CodeFence.label("  ") == "")
        #expect(CodeFence.label("") == "")
    }

    @Test func aliasesMapToAPathTheHighlighterKnows() {
        #expect(CodeFence.highlightPath("swift") == "x.swift")
        #expect(CodeFence.highlightPath("golang") == "x.go")
        #expect(CodeFence.highlightPath("Python3") == "x.py")
        #expect(CodeFence.highlightPath("typescript") == "x.ts")
        #expect(CodeFence.highlightPath("tsx") == "x.ts")
        #expect(CodeFence.highlightPath("shell") == "x.sh")
        #expect(CodeFence.highlightPath("zsh") == "x.sh")
        #expect(CodeFence.highlightPath("yml") == "x.yaml")
        #expect(CodeFence.highlightPath("c++") == "x.cpp")
        #expect(CodeFence.highlightPath("c#") == "x.cs")
        #expect(CodeFence.highlightPath("html") == "x.html")
        #expect(CodeFence.highlightPath("diff") == "x.diff")
        #expect(CodeFence.highlightPath("make") == "Makefile")
        #expect(CodeFence.highlightPath("Dockerfile") == "Dockerfile")
        #expect(CodeFence.highlightPath("json {2}") == "x.json")
    }

    @Test func unknownOrMissingStaysPlain() {
        for s in ["", "text", "txt", "plain", "console", "output", "mermaid", "brainfuck"] {
            #expect(CodeFence.highlightPath(s) == nil, "\(s)")
        }
    }
}

@Suite struct PathRefTests {
    @Test func relativeAndAbsolutePaths() {
        #expect(PathRef.parse("Sources/Foo.swift") == PathRef(path: "Sources/Foo.swift"))
        #expect(PathRef.parse("./a/b.go") == PathRef(path: "./a/b.go"))
        #expect(PathRef.parse("../x/y.ts") == PathRef(path: "../x/y.ts"))
        #expect(PathRef.parse("/usr/local/etc/x.conf") == PathRef(path: "/usr/local/etc/x.conf"))
        #expect(PathRef.parse("~/notes.md") == PathRef(path: "~/notes.md"))
        #expect(PathRef.parse("README.md") == PathRef(path: "README.md"))
        #expect(PathRef.parse("Makefile") == PathRef(path: "Makefile"))
        #expect(PathRef.parse(".github/workflows/ci.yml") == PathRef(path: ".github/workflows/ci.yml"))
        #expect(PathRef.parse("node_modules/@types/node/index.d.ts") == PathRef(path: "node_modules/@types/node/index.d.ts"))
        // A directory-only path still parses; the existence check (regular files only) drops it.
        #expect(PathRef.parse("Sources/DashyApp") == PathRef(path: "Sources/DashyApp"))
    }

    @Test func lineAndColumnSuffixes() {
        #expect(PathRef.parse("Sources/Foo.swift:42") == PathRef(path: "Sources/Foo.swift", line: 42))
        #expect(PathRef.parse("a.go:10:3") == PathRef(path: "a.go", line: 10, column: 3))
        #expect(PathRef.parse("a.go:10-20") == PathRef(path: "a.go", line: 10))
        #expect(PathRef.parse("a.go:10:") == PathRef(path: "a.go", line: 10))
        #expect(PathRef.parse("src/x.rs#L42") == PathRef(path: "src/x.rs", line: 42))
        #expect(PathRef.parse("src/x.rs#L42-L50") == PathRef(path: "src/x.rs", line: 42))
        #expect(PathRef.parse("a.go:0") == nil)
    }

    @Test func trailingPunctuationAndWrapping() {
        #expect(PathRef.parse("Foo.swift.") == PathRef(path: "Foo.swift"))
        #expect(PathRef.parse("Foo.swift:12,") == PathRef(path: "Foo.swift", line: 12))
        #expect(PathRef.parse("Foo.swift:") == PathRef(path: "Foo.swift"))
        #expect(PathRef.parse("(a/b.c)") == PathRef(path: "a/b.c"))
        #expect(PathRef.parse("\"a/b.c\"") == PathRef(path: "a/b.c"))
    }

    @Test func notPaths() {
        for s in ["https://example.com/a.html", "file:///tmp/a.txt", "1.2.3", "v1.2.3", "3/4", "2024/10/01", "10.5",
                  "C:\\Users\\x.txt", "C:/Users/x.txt", "foo()", "a.b(c)", "x = y.z", "--flag", "-v", "ls -la a.txt",
                  "$HOME/x.sh", "a, b.c", "", "   ", ".", "..", "@main", "Foo.swift#bar", "a:b.c", "{a}.json",
                  "make test", "*.swift", "a|b.c"] {
            #expect(PathRef.parse(s) == nil, "\(s)")
        }
    }

    @Test func resolvesOnlyExistingFilesUnderTheWorkingDirectory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fileref-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try FileManager.default.createDirectory(atPath: dir + "/.git", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: dir + "/sub/src", withIntermediateDirectories: true)
        try "x".write(toFile: dir + "/sub/src/a.swift", atomically: true, encoding: .utf8)
        try "x".write(toFile: dir + "/top.md", atomically: true, encoding: .utf8)
        let root = URL(fileURLWithPath: dir).standardized.path

        let cwd = dir + "/sub"
        #expect(PathRef.resolve(PathRef(path: "src/a.swift"), cwd: cwd)?.path == "sub/src/a.swift")
        #expect(PathRef.resolve(PathRef(path: "src/a.swift"), cwd: cwd)?.root == root)
        // Repo-relative from a subdirectory.
        #expect(PathRef.resolve(PathRef(path: "top.md"), cwd: cwd)?.path == "top.md")
        #expect(PathRef.resolve(PathRef(path: root + "/top.md"), cwd: cwd)?.path == "top.md")
        #expect(PathRef.resolve(PathRef(path: "src"), cwd: cwd) == nil)
        #expect(PathRef.resolve(PathRef(path: "missing.swift"), cwd: cwd) == nil)
        #expect(PathRef.resolve(PathRef(path: "../../etc/hosts"), cwd: cwd) == nil)
        #expect(PathRef.resolve(PathRef(path: "/etc/hosts"), cwd: cwd) == nil)
    }
}
