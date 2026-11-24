package dev.meain.dashy

import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class BoardTest {
    @Test fun decodesTheBoardReply() {
        val json = """{"board":[{"id":"ab12cd34","title":"Daily plan","summary":"4 PRs","kind":"decision","key":null,"source":"day-plan · 09:00","status":"unread","replies":2,"posted":"2026-11-24T08:02:00Z"}],"unread":1}"""
        val r = Json.parseToJsonElement(json).decode<BoardList>()
        assertEquals(1, r.unread)
        val l = r.board.single()
        assertTrue(l.unread)
        assertEquals("decision", l.kind)
        assertEquals(2, l.replies)
    }

    @Test fun decodesAnEntryWithThreadAndButtons() {
        val json = """{"id":"ab12cd34","title":"Audit","status":"read","body":"**Upgrade?**","links":["https://x.y"],"buttons":[{"label":"Upgrade","text":"Go ahead and upgrade"}],"poster":"archived","thread":[{"author":"user","text":"hi","date":"2026-11-24T08:00:00Z"}]}"""
        val e = Json.parseToJsonElement(json).decode<BoardEntry>()
        assertEquals("Go ahead and upgrade", e.buttons.single().text)
        assertEquals("archived", e.poster)
        assertEquals("user", e.thread.single().author)
        assertEquals("Reply, it wakes from the archive", boardReplyHint(e.poster))
    }

    @Test fun trackerSkipsTheFirstListAndOnlyReportsNewUnreadDecisions() {
        val t = BoardTracker()
        val old = BoardLine(id = "a", kind = "decision", status = "unread")
        assertEquals(emptyList<BoardLine>(), t.newDecisions(listOf(old)))
        val fyi = BoardLine(id = "b", kind = "fyi", status = "unread")
        val read = BoardLine(id = "c", kind = "decision", status = "read")
        val fresh = BoardLine(id = "d", kind = "decision", status = "unread")
        assertEquals(listOf("d"), t.newDecisions(listOf(old, fyi, read, fresh)).map { it.id })
        assertEquals(emptyList<BoardLine>(), t.newDecisions(listOf(old, fresh)))
        t.reset()
        assertEquals(emptyList<BoardLine>(), t.newDecisions(listOf(BoardLine(id = "e", kind = "decision", status = "unread"))))
    }
}
