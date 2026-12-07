package dev.meain.dashy

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PathLinksTest {
    @Test fun filtersCandidates() {
        for (ok in listOf("Sources/Foo.swift:42", "README.md", "./a/b.go:10:3", "/tmp/x", "~/notes.md#L4", "docs/agents")) assertTrue(ok, maybePath(ok))
        for (no in listOf("", "foo", "https://x.dev/a.png", "-rf", "two words.md", "and", "v1")) assertFalse(no, maybePath(no))
    }

    @Test fun takesInlineCodeSpansOnly() {
        val md = "See `Sources/A.swift:3` and `Sources/A.swift:3`, run `make test`, not Plain/text.go."
        assertEquals(listOf("Sources/A.swift:3"), pathSpans(md))
        assertEquals(emptyList<String>(), pathSpans("no code here a/b.go"))
    }
}
