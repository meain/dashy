package dev.meain.dashy

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class MarkdownTest {
    @Test fun blocks() {
        val b = parseMarkdown("# Title\n\nHello **world** and `code`.\n\n- one\n- two\n  - nested\n1. first\n\n```kotlin\nval x = 1\n\nval y = 2\n```\nafter")
        assertEquals(Block.Heading(1, listOf(Span.Text("Title"))), b[0])
        assertEquals(
            Block.Para(listOf(Span.Text("Hello "), Span.Bold("world"), Span.Text(" and "), Span.Code("code"), Span.Text("."))),
            b[1],
        )
        assertEquals(Block.Bullet(0, "•", listOf(Span.Text("one"))), b[2])
        assertEquals(1, (b[4] as Block.Bullet).indent)
        assertEquals("1.", (b[5] as Block.Bullet).marker)
        assertEquals(Block.CodeBlock("kotlin", "val x = 1\n\nval y = 2"), b[6])
        assertEquals(Block.Para(listOf(Span.Text("after"))), b[7])
    }

    @Test fun unterminatedFenceWhileStreaming() {
        val b = parseMarkdown("text\n```\nls\nmore")
        assertEquals(Block.CodeBlock("", "ls\nmore"), b[1])
    }

    @Test fun inlineLinksAndItalics() {
        val s = parseInline("see [docs](https://a.b/c) or https://x.y/z. *it* snake_case_name")
        assertTrue(s.contains(Span.Link("docs", "https://a.b/c")))
        assertTrue(s.contains(Span.Link("https://x.y/z", "https://x.y/z")))
        assertTrue(s.contains(Span.Italic("it")))
        assertEquals("snake_case_name", (s.last() as Span.Text).text.trim().substringAfterLast(' '))
    }

    @Test fun urlsKeepUnderscoresAndParens() {
        val a = parseInline("open https://x.y/_a_/b_c here")
        assertTrue(a.contains(Span.Link("https://x.y/_a_/b_c", "https://x.y/_a_/b_c")))
        val b = parseInline("[w](https://en.wikipedia.org/wiki/Foo_(bar)) ok")
        assertTrue(b.contains(Span.Link("w", "https://en.wikipedia.org/wiki/Foo_(bar)")))
    }

    @Test fun unmatchedMarkersStayLiteral() {
        assertEquals(listOf(Span.Text("2 * 3 ** 4 `x")), parseInline("2 * 3 ** 4 `x"))
    }

    @Test fun quotesRulesAndTasks() {
        val b = parseMarkdown("> note: needs **a** restart\n> second line\n\n---\n- [ ] update docs\n- [x] ship\n* * *\n- plain")
        val q = b[0] as Block.Quote
        assertEquals(Block.Para(listOf(Span.Text("note: needs "), Span.Bold("a"), Span.Text(" restart\nsecond line"))), q.blocks.single())
        assertEquals(Block.Rule, b[1])
        assertEquals(Block.Task(0, false, listOf(Span.Text("update docs"))), b[2])
        assertEquals(Block.Task(0, true, listOf(Span.Text("ship"))), b[3])
        assertEquals(Block.Rule, b[4])
        assertEquals(Block.Bullet(0, "•", listOf(Span.Text("plain"))), b[5])
    }

    @Test fun quoteHoldsBlocks() {
        val q = parseMarkdown("> - a\n> - b") .single() as Block.Quote
        assertEquals(2, q.blocks.filterIsInstance<Block.Bullet>().size)
    }

    @Test fun strikethrough() {
        assertEquals(listOf(Span.Text("was "), Span.Strike("wrong"), Span.Text(" ok")), parseInline("was ~~wrong~~ ok"))
        assertEquals(listOf(Span.Text("a ~~ b")), parseInline("a ~~ b"))
    }

    @Test fun standaloneImagesOnly() {
        val b = parseMarkdown("Here is the flow:\n![flow](/tmp/flow.png)\nsee ![x](y.png) inline")
        assertEquals(Block.Image("flow", "/tmp/flow.png"), b[1])
        assertTrue(b[2] is Block.Para)
        assertEquals(Block.Image("", "https://a.b/c.png"), parseMarkdown("  ![](https://a.b/c.png \"title\")  ").single())
    }

    @Test fun mermaidStaysACodeBlock() {
        assertEquals(Block.CodeBlock("mermaid", "graph TD\nA-->B"), parseMarkdown("```mermaid\ngraph TD\nA-->B\n```").single())
    }

    @Test fun imageSources() {
        assertEquals(ImageSource.Web("https://x.y/a.png"), imageSource("https://x.y/a.png"))
        assertEquals(ImageSource.MacFile("/tmp/a b.png"), imageSource("file:///tmp/a%20b.png"))
        assertEquals(ImageSource.MacFile("/Users/me/r/a.png"), imageSource("/Users/me/r/a.png"))
        assertEquals(ImageSource.MacFile("docs/a.png"), imageSource("docs/a.png"))
        assertEquals(ImageSource.MacFile("~/a.png"), imageSource("~/a.png"))
        assertEquals(null, imageSource("~user/a.png"))
        assertEquals(null, imageSource("ftp://x/a.png"))
    }

    @Test fun repoRelativePaths() {
        assertEquals("docs/a.png", repoRelative("/Users/me/r/docs/a.png", "/Users/me/r"))
        assertEquals("docs/a.png", repoRelative("/Users/me/r/docs/a.png", "/Users/me/r/"))
        assertEquals(null, repoRelative("/tmp/a.png", "/Users/me/r"))
        assertEquals(null, repoRelative("/Users/me/rx/a.png", "/Users/me/r"))
        assertEquals(null, repoRelative("/Users/me/r/../x.png", "/Users/me/r"))
        assertEquals("a.png", repoRelative("./a.png", null))
        assertEquals(null, repoRelative("../a.png", "/r"))
    }

    @Test fun tables() {
        val b = parseMarkdown("before\n\n| a | b |\n|---|:-:|\n| 1 | `x` |\n| 2 |\n\nafter")
        val t = b.filterIsInstance<Block.Table>().single()
        assertEquals(2, t.header.size)
        assertEquals(2, t.rows.size)
        assertEquals(listOf(Span.Code("x")), t.rows[0][1])
        assertEquals(emptyList<Span>(), t.rows[1][1])
        assertEquals(3, b.size)
    }
}
