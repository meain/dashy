package dev.meain.dashy

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class SpeechTest {
    @Test fun readsTextNotMarkup() {
        val md = "# Done\n\nFixed **two** tests in `auth_test.go`, see [the PR](https://github.com/o/r/pull/1) or https://example.com/x.\n\n```go\nfunc x() {}\n```\n- [x] tests\n> quoted ~~old~~\n---\n![flow](/tmp/f.png)"
        assertEquals(
            "Done.\nFixed two tests in auth_test.go, see the PR or example.com.\n(A code block.)\nDone: tests\nquoted old\n(Image: flow.)",
            speechText(md),
        )
    }

    @Test fun chunksStayUnderTheLimit() {
        val text = (1..30).joinToString("\n") { "Line number $it is here." }
        val chunks = speechChunks(text, 100)
        assertTrue(chunks.all { it.length <= 100 })
        assertEquals(text.replace("\n", " "), chunks.joinToString(" ").replace("\n", " "))
    }

    @Test fun longSentencesAreCutAtSpaces() {
        val long = (1..50).joinToString(" ") { "word$it" }
        val chunks = speechChunks(long, 40)
        assertTrue(chunks.all { it.length <= 40 })
        assertEquals(long, chunks.joinToString(" "))
    }

    @Test fun summaryPreviewCutsAtEightLines() {
        val t = (1..10).joinToString("\n") { "l$it" }
        val (p, long) = summaryPreview(t)
        assertTrue(long)
        assertEquals((1..8).joinToString("\n") { "l$it" } + "\n…", p)
        assertEquals("a\nb" to false, summaryPreview("a\nb"))
    }
}
