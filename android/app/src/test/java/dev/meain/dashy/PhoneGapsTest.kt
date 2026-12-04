package dev.meain.dashy

import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class PhoneGapsTest {
    @Test fun retryGoesOnTheNewestErrorRowOnlyWhileTheMacOffersIt() {
        val entries = listOf(Entry(i = 0, id = "a", kind = "error"), Entry(i = 1, id = "b", kind = "agent"), Entry(i = 2, id = "c", kind = "error"))
        assertEquals("c", retryEntryId(entries, Meta(canRetry = true)))
        assertNull(retryEntryId(entries, Meta(canRetry = false)))
        assertNull(retryEntryId(listOf(Entry(id = "x", kind = "agent")), Meta(canRetry = true)))
        val meta = ProtoJson.parseToJsonElement("""{"canRetry":true,"continueEntry":"e9"}""").jsonObject.decode<Meta>()
        assertEquals("e9", meta.continueEntry)
        assertEquals(true, meta.canRetry)
    }

    @Test fun findInDiffSkipsHunkHeadersAndStepsRound() {
        val lines = listOf(RvLine(t = "@", text = "@@ retry @@"), RvLine(t = "+", text = "func Retry()"), RvLine(t = " ", text = "x"), RvLine(t = "-", text = "retry = 3"))
        assertEquals(listOf(1, 3), findLines(lines, "RETRY"))
        assertEquals(emptyList<Int>(), findLines(lines, "  "))
        assertEquals(1, stepMatch(0, 2, back = false))
        assertEquals(0, stepMatch(1, 2, back = false))
        assertEquals(1, stepMatch(0, 2, back = true))
        assertEquals(0, stepMatch(0, 0, back = true))
        val d = ProtoJson.parseToJsonElement("""{"path":"a","ignoresWhitespace":true,"whitespaceOnly":true}""").jsonObject.decode<RvDiff>()
        assertEquals(true, d.whitespaceOnly)
    }

    @Test fun exportSendsEverySwitchAndTheFormat() {
        val a = exportArgs("ag", ExportChoice(markdown = false, thinking = true))
        assertEquals("html", a["format"]?.toString()?.trim('"'))
        assertEquals("true", a["thinking"].toString())
        assertEquals("false", a["subagents"].toString())
        assertEquals("true", a["redact"].toString())
        assertEquals("markdown", exportArgs("ag", ExportChoice())["format"]?.toString()?.trim('"'))
    }

    @Test fun pinnedAgentsGetTheirOwnFirstSectionInEverySort() {
        val all = listOf(
            AgentCard(id = "a", state = "needs-you", updated = "2026-01-01T00:00:00Z"),
            AgentCard(id = "b", state = "idle", pinned = true, updated = "2026-01-02T00:00:00Z"),
            AgentCard(id = "c", state = "working", pinned = true, updated = "2026-01-03T00:00:00Z"),
        )
        for (sort in AgentSort.entries) {
            val s = sectionAgents(all, sort)
            assertEquals(PINNED_SECTION, s.first().first)
            assertEquals(listOf("c", "b"), s.first().second.map { it.id })
            assertEquals(listOf("a"), s.drop(1).flatMap { it.second }.map { it.id })
        }
        assertEquals(listOf("Needs you"), sectionAgents(all.map { it.copy(pinned = false) }.take(1), AgentSort.NEEDS).map { it.first })
    }

    @Test fun snoozedAgentsLeaveTheSectionsForLaterSoonestFirst() {
        val a = ProtoJson.parseToJsonElement("""{"id":"x","snoozed":{"kind":"date","until":"2026-12-05T09:00:00Z"}}""").jsonObject.decode<AgentCard>()
        assertEquals("date", a.snoozed?.kind)
        val all = listOf(
            AgentCard(id = "w", state = "idle"),
            AgentCard(id = "m", snoozed = Snoozed("message"), updated = "2026-01-02T00:00:00Z"),
            AgentCard(id = "t2", snoozed = Snoozed("date", "2026-12-06T09:00:00Z")),
            AgentCard(id = "t1", snoozed = Snoozed("date", "2026-12-05T09:00:00Z")),
        )
        val (now, later) = splitLater(all)
        assertEquals(listOf("w"), now.map { it.id })
        assertEquals(listOf("t1", "t2", "m"), later.map { it.id })
        val utc = java.time.ZoneOffset.UTC
        val at = java.time.Instant.parse("2026-12-04T08:00:00Z")
        assertEquals("until 09:00", snoozeLabel(Snoozed("date", "2026-12-04T09:00:00Z"), utc, at))
        assertEquals("until Sat 09:00", snoozeLabel(Snoozed("date", "2026-12-05T09:00:00Z"), utc, at))
        assertEquals("until its next message", snoozeLabel(Snoozed("message")))
        assertEquals("until it's done", snoozeLabel(Snoozed("done")))
    }

    @Test fun queuedEntriesDecodeAndAnEditedMessageGoesInFrontOfTheDraft() {
        val e = ProtoJson.parseToJsonElement("""{"i":3,"id":"u1","kind":"user","text":"later","queued":true}""").jsonObject.decode<Entry>()
        assertEquals(true, e.queued)
        assertEquals(false, Entry(kind = "user").queued)
        assertEquals("back", draftWithBack("  ", "back"))
        assertEquals("back\n\nnotes", draftWithBack("notes", "back"))
    }
}
