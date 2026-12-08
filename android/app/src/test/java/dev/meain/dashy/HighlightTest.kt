package dev.meain.dashy

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class HighlightTest {
    private fun toks(lang: String, text: String) = highlight(lang, text).map { text.substring(it.start, it.end) to it.tok }

    @Test fun swiftKeywordsStringsComments() {
        val t = toks("swift", "let x: Int = 3 // note\nfunc f() { \"hi\" }")
        assertTrue("let" to Tok.Keyword in t)
        assertTrue("Int" to Tok.Type in t)
        assertTrue("3" to Tok.Number in t)
        assertTrue("// note" to Tok.Comment in t)
        assertTrue("func" to Tok.Keyword in t)
        assertTrue("\"hi\"" to Tok.String in t)
    }

    @Test fun keywordsInsideStringsAndCommentsStayPlain() {
        val t = toks("go", "s := \"for if\" /* return */")
        assertEquals(listOf("\"for if\"" to Tok.String, "/* return */" to Tok.Comment), t)
    }

    @Test fun pythonHashCommentAndTripleQuotes() {
        val t = toks("python", "def f():\n    \"\"\"doc # no\"\"\"  # yes")
        assertTrue("def" to Tok.Keyword in t)
        assertTrue("\"\"\"doc # no\"\"\"" to Tok.String in t)
        assertTrue("# yes" to Tok.Comment in t)
    }

    @Test fun jsonKeysAndValues() {
        val t = toks("json", "{ \"a\": 1, \"b\": \"x\", \"c\": null }")
        assertTrue("\"a\"" to Tok.Key in t)
        assertTrue("\"x\"" to Tok.String in t)
        assertTrue("null" to Tok.Literal in t)
        assertTrue("1" to Tok.Number in t)
    }

    @Test fun yamlKeys() {
        val t = toks("yaml", "name: ci\njobs:\n  test: true # c")
        assertTrue("name" to Tok.Key in t)
        assertTrue("jobs" to Tok.Key in t)
        assertTrue("true" to Tok.Literal in t)
        assertTrue("# c" to Tok.Comment in t)
    }

    @Test fun sqlIsCaseInsensitive() {
        val t = toks("sql", "select id FROM t where x = 'a'")
        assertEquals(listOf("select", "FROM", "where"), t.filter { it.second == Tok.Keyword }.map { it.first })
    }

    @Test fun unknownAndEmptyLanguagesAreNotColoured() {
        assertTrue(highlight("nosuchlang", "let x = 1").isEmpty())
        assertTrue(highlight("", "let x = 1").isEmpty())
    }

    @Test fun unterminatedInputNeverThrowsAndRunsStayInRange() {
        for (l in listOf("swift", "python", "json", "sql", "bash")) {
            for (src in listOf("\"open", "/* open", "'''x", "`x", "1.2.3e", "\\", "")) {
                highlight(l, src).forEach { assertTrue(it.start >= 0 && it.end <= src.length && it.start < it.end) }
            }
        }
    }

    @Test fun runsDoNotOverlap() {
        val src = "val s = \"a\" + 'b' // c\n/* d */ fun X() = 42"
        val runs = highlight("kotlin", src)
        runs.zipWithNext().forEach { (a, b) -> assertTrue(a.end <= b.start) }
    }

    @Test fun fenceInfoWithExtrasStillMatches() {
        assertTrue(canHighlight("Go"))
        assertTrue(canHighlight("python title=x"))
        assertTrue(canHighlight("kotlin{1,3}"))
    }
}
