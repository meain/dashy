import Testing
@testable import DashyCore

@Suite struct MarkdownHTMLTests {
    @Test func headingAndInline() {
        let h = MarkdownHTML.html("## Cause\n\nThe lock is **early**, see `refresh.go` and [docs](https://x.io).")
        #expect(h.contains("<h2>Cause</h2>"))
        #expect(h.contains("<b>early</b>"))
        #expect(h.contains("refresh.go</code>"))
        #expect(h.contains("<a href=\"https://x.io\">docs</a>"))
    }

    @Test func clipboardDocumentSeparatesBlocksWithGaps() {
        let h = MarkdownHTML.document("## T\n\nline1\nline2\n\n- a\n- b\n\nend")
        #expect(h.contains("<h2>T</h2><p>line1<br>line2</p><p>&nbsp;</p><ul><li>a</li><li>b</li></ul><p>&nbsp;</p><p>end</p>"))
    }

    @Test func nestedLists() {
        let h = MarkdownHTML.html("- a\n  - b\n- c\n\n1. one\n2. two")
        #expect(h.contains("<ul><li>a<ul><li>b</li></ul></li><li>c</li></ul>"))
        #expect(h.contains("<ol><li>one</li><li>two</li></ol>"))
    }

    @Test func codeBlockIsEscapedAndNotParsed() {
        let h = MarkdownHTML.html("```go\nif a < b && **x** {\n}\n```")
        #expect(h.contains("<pre"))
        #expect(h.contains("a &lt; b &amp;&amp; **x** {"))
    }

    @Test func table() {
        let h = MarkdownHTML.html("| a | b |\n|---|---|\n| 1 | **2** |")
        #expect(h.contains("<table"))
        #expect(h.contains("<th"))
        #expect(h.contains("<b>2</b>"))
    }

    @Test func escapesPlainText() {
        #expect(MarkdownHTML.html("1 < 2 & 3").contains("1 &lt; 2 &amp; 3"))
    }

    @Test func imagesKeepRemoteAndDropLocal() {
        #expect(MarkdownHTML.html("![a](https://x.test/a.png)").contains("<img src=\"https://x.test/a.png\""))
        let local = MarkdownHTML.html("![a pic](/tmp/a.png)")
        #expect(!local.contains("<img"))
        #expect(local.contains("a pic"))
    }

    @Test func quoteAndRule() {
        let h = MarkdownHTML.html("> quoted\n\n---")
        #expect(h.contains("<blockquote"))
        #expect(h.contains("<hr>"))
    }
}

@Suite struct MarkdownHTMLSharedParserTests {
    @Test func rulesTasksAndTildeFences() {
        let h = MarkdownHTML.html("***\n\n- [x] done\n\n~~~\n<b>\n~~~")
        #expect(h.contains("<hr>"))
        #expect(h.contains("<li>☑ done"))
        #expect(h.contains("&lt;b&gt;"))
    }
}
