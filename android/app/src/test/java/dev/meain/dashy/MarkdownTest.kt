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
