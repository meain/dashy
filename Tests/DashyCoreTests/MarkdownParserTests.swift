import Testing
@testable import DashyCore

@Suite struct MarkdownParserTests {
    @Test func rulesInAllForms() {
        for r in ["---", "***", "___", "- - -", "----------"] {
            #expect(MarkdownParser.blocks("a\n\n\(r)\n\nb") == [.paragraph("a"), .rule, .paragraph("b")], "\(r)")
        }
        #expect(MarkdownParser.blocks("-- and **") == [.paragraph("-- and **")])
    }

    @Test func imageLineIsABlock() {
        #expect(MarkdownParser.blocks("a\n![Cat](/tmp/cat.png)\nb") == [.paragraph("a"), .image(alt: "Cat", src: "/tmp/cat.png"), .paragraph("b")])
        #expect(MarkdownParser.blocks("![](https://x.test/a.jpg \"t\")") == [.image(alt: "", src: "https://x.test/a.jpg")])
        // Inline in a sentence it stays text.
        #expect(MarkdownParser.blocks("see ![x](a.png) here") == [.paragraph("see ![x](a.png) here")])
    }

    @Test func bulletsOrderedAndTasks() {
        let b = MarkdownParser.blocks("- a\n  - b\n+ c\n1. one\n2) two\n- [ ] todo\n- [x] done")
        guard case .list(let items) = b.first, b.count == 1 else { Issue.record("not one list: \(b)"); return }
        #expect(items.map(\.indent) == [0, 2, 0, 0, 0, 0, 0])
        #expect(items.map(\.number) == [nil, nil, nil, "1.", "2)", nil, nil])
        #expect(items.map(\.checked) == [nil, nil, nil, nil, nil, false, true])
        #expect(items[5].text == "todo")
    }

    @Test func itemContinuationAndBlankLineInList() {
        let b = MarkdownParser.blocks("- a\n  more\n\n- b\n\nafter")
        #expect(b == [.list([.init(indent: 0, number: nil, checked: nil, text: "a\nmore"),
                             .init(indent: 0, number: nil, checked: nil, text: "b")]), .paragraph("after")])
    }

    @Test func quoteHoldsMarkdown() {
        #expect(MarkdownParser.blocks("> one\n> - two\nplain") == [.quote("one\n- two"), .paragraph("plain")])
    }

    @Test func fencesAndHeadings() {
        #expect(MarkdownParser.blocks("~~~go\nx\n```\n~~~") == [.code(lang: "go", body: "x\n```")])
        #expect(MarkdownParser.blocks("###### six\n####### seven") == [.heading(6, "six"), .paragraph("####### seven")])
    }

    @Test func tableThenText() {
        #expect(MarkdownParser.blocks("| a | b |\n|---|---|\n| 1 | 2 |\ntext") ==
                [.table(header: ["a", "b"], rows: [["1", "2"]]), .paragraph("text")])
    }
}
