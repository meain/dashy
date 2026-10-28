package dev.meain.dashy

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ReviewLogicTest {
    @Test fun clipsLongLinesWithEllipsis() {
        assertEquals("short", clipLine("short"))
        assertEquals("a".repeat(500), clipLine("a".repeat(500)))
        val c = clipLine("a".repeat(501))
        assertEquals(500, c.length)
        assertTrue(c.endsWith("…"))
        // never splits a surrogate pair
        val emoji = "a".repeat(498) + "😀" + "bbb"
        val e = clipLine(emoji)
        assertTrue(e.endsWith("…"))
        assertFalse(Character.isHighSurrogate(e[e.length - 2]))
    }

    @Test fun draftIdsListsOnlyDrafts() {
        val a = ReviewComment(id = "1", state = "draft")
        val b = ReviewComment(id = "2", state = "sent")
        assertEquals(listOf("1"), draftIds(listOf(a, b)))
    }

    private fun f(path: String, reviewed: Boolean = false) = RvFile(path = path, reviewed = reviewed)

    @Test fun advancesToNextUnreviewedFileThenWraps() {
        val files = listOf(f("a", true), f("b"), f("c", true), f("d"))
        assertEquals("d", nextUnreviewed(files, "b")?.path)
        assertEquals("b", nextUnreviewed(files, "d")?.path)
        assertEquals("b", nextUnreviewed(files, null)?.path)
        assertNull(nextUnreviewed(listOf(f("a", true), f("b", true)), "a"))
        assertNull(nextUnreviewed(listOf(f("only")), "only"))
    }

    @Test fun markingThenAdvancingWalksTheWholeCommit() {
        var files = listOf(f("a"), f("b"), f("c"))
        var at: String? = "a"
        val order = mutableListOf<String>()
        while (at != null) {
            files = withReviewed(files, at)
            at = nextUnreviewed(files, at)?.path
            at?.let(order::add)
        }
        assertEquals(listOf("b", "c"), order)
        assertTrue(files.all { it.reviewed })
        assertEquals("3 / 3 files reviewed", progressText(files))
    }

    @Test fun nextCommitFollowsOldestFirstOrder() {
        val cs = listOf(RvCommit(id = "1"), RvCommit(id = "2"), RvCommit(id = "3"))
        assertEquals("2", nextCommit(cs, "1")?.id)
        assertNull(nextCommit(cs, "3"))
        assertNull(nextCommit(cs, "zzz"))
    }

    @Test fun commitCountsOnlyWhenKnown() {
        assertNull(commitCounts(RvCommit()))
        assertEquals("2/5", commitCounts(RvCommit(files = 5, done = 2)))
        assertEquals("0/5", commitCounts(RvCommit(files = 5)))
    }

    @Test fun tappingStartsExtendsAndRestartsASelection() {
        var s = tapLine(null, 4)
        assertEquals(Selection(4, 4), s)
        s = tapLine(s, 2)
        assertEquals(2..4, s!!.range)
        s = tapLine(s, 7)
        assertEquals(Selection(7, 7), s)
        assertNull(tapLine(s, 7))
    }

    private val lines = listOf(
        RvLine("@", null, null, "@@ -1,3 +1,3 @@"),
        RvLine(" ", 1, 1, "keep"),
        RvLine("-", 2, null, "old one"),
        RvLine("-", 3, null, "old two"),
        RvLine("+", null, 2, "new one"),
        RvLine("+", null, 3, "new two"),
        RvLine(" ", 4, 4, "tail"),
    )

    @Test fun removedOnlySelectionIsOldSide() {
        val a = lineAnchor(lines, 2..3)!!
        assertTrue(a.oldSide)
        assertEquals(2, a.start)
        assertEquals(3, a.end)
        assertEquals(listOf("old one", "old two"), a.quoted)
    }

    @Test fun addedAndMixedSelectionsUseNewNumbers() {
        val added = lineAnchor(lines, 4..5)!!
        assertFalse(added.oldSide)
        assertEquals(2, added.start)
        assertEquals(3, added.end)
        val mixed = lineAnchor(lines, 1..4)!!
        assertFalse(mixed.oldSide)
        assertEquals(1, mixed.start)
        assertEquals(2, mixed.end)
        assertEquals(listOf("keep", "old one", "old two", "new one"), mixed.quoted)
    }

    @Test fun reversedRangesAndHunkHeaders() {
        assertEquals(1, lineAnchor(lines, 0..1)!!.start)
        assertEquals(listOf("keep"), lineAnchor(lines, 0..1)!!.quoted)
        assertNull(lineAnchor(lines, 0..0))
        assertNull(lineAnchor(lines, 50..60))
        assertEquals(Selection(5, 2).range, 2..5)
    }

    @Test fun plainTextBecomesNumberedLines() {
        val l = textLines("a\nb\n")
        assertEquals(2, l.size)
        assertEquals(2, l[1].new)
        assertEquals("b", l[1].text)
        assertEquals(1, textLines("").size)
        val a = lineAnchor(l, 0..1)!!
        assertFalse(a.oldSide)
        assertEquals(1..2, a.start..a.end)
    }

    private fun comment(id: String, path: String, end: Int, oldSide: Boolean = false, change: String? = null, state: String = "draft", repo: String? = "/r") =
        ReviewComment(id = id, state = state, anchor = CommentAnchor(repo = repo, path = path, start = end, end = end, oldSide = oldSide, change = change))

    @Test fun commentsAreFilteredByFileAndCommit() {
        val all = listOf(
            comment("1", "a.kt", 2, change = "c1"),
            comment("2", "a.kt", 2),
            comment("3", "b.kt", 2, change = "c1"),
            comment("4", "a.kt", 2, change = "c1", repo = "/other"),
        )
        assertEquals(listOf("1"), commentsForFile(all, "/r", "a.kt", RvCommit(id = "c1")).map { it.id })
        assertEquals(listOf("2"), commentsForFile(all, "/r", "a.kt", RvCommit(id = "wc", isWorkingCopy = true)).map { it.id })
        assertEquals(listOf("2"), commentsForFile(all, "/r", "a.kt", null).map { it.id })
    }

    @Test fun commentsHangUnderTheirLine() {
        val m = commentsByLine(lines, listOf(comment("n", "x", 3), comment("o", "x", 3, oldSide = true), comment("gone", "x", 99)))
        assertEquals(listOf("n"), m[5]!!.map { it.id })
        assertEquals(listOf("o"), m[3]!!.map { it.id })
        assertEquals(2, m.size)
    }

    @Test fun commentsGroupDraftsFirst() {
        val all = listOf(comment("r", "a", 1, state = "resolved"), comment("s", "a", 1, state = "sent"), comment("d", "a", 1), comment("d2", "a", 2))
        val g = groupComments(all)
        assertEquals(listOf("draft", "sent", "resolved"), g.map { it.first })
        assertEquals(listOf("d", "d2"), g[0].second.map { it.id })
        assertEquals(2, draftCount(all))
        assertEquals(emptyList<Any>(), groupComments(emptyList()))
        assertEquals("a.kt:3-5", commentRange(CommentAnchor(path = "a.kt", start = 3, end = 5)))
        assertEquals("a.kt:3", commentRange(CommentAnchor(path = "a.kt", start = 3, end = 3)))
    }

    private val paths = listOf("README.md", "src/main/App.kt", "src/main/util/Str.kt", "src/test/AppTest.kt", "build.gradle")

    @Test fun treeShowsDirectoriesFirstAndOnlyExpandedChildren() {
        val collapsed = buildTreeRows(paths, emptySet())
        assertEquals(listOf("src", "README.md", "build.gradle"), collapsed.map { it.name })
        val open = buildTreeRows(paths, setOf("src", "src/main"))
        assertEquals(listOf("src", "main", "util", "App.kt", "test", "README.md", "build.gradle"), open.map { it.name })
        assertEquals(listOf(0, 1, 2, 2, 1, 0, 0), open.map { it.depth })
        assertTrue(open[0].isDir && open[0].expanded)
        assertFalse(open[4].expanded)
        assertEquals("src/main/App.kt", open[3].path)
    }

    @Test fun filterOpensEveryParentOfAMatch() {
        val rows = buildTreeRows(paths, emptySet(), "app")
        assertEquals(listOf("src", "main", "App.kt", "test", "AppTest.kt"), rows.map { it.name })
        assertEquals(listOf(0, 1, 2, 1, 2), rows.map { it.depth })
        assertTrue(buildTreeRows(paths, emptySet(), "zzz").isEmpty())
        assertEquals(3, buildTreeRows(paths, emptySet(), "").size)
    }

    @Test fun sizesRead() {
        assertEquals("12 B", humanSize(12))
        assertEquals("3 KB", humanSize(3 * 1024L + 5))
        assertEquals("2 MB", humanSize(2 * 1024 * 1024L))
    }
}
