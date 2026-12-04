package dev.meain.dashy

import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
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

    @Test fun breakdownDecodesAndSummarizeIsOfferedFromEightPercent() {
        val json = """{"used":740,"size":1000,"canCompact":true,"rows":[
            {"kind":"rest","title":"System prompt, tools and the rest","tokens":180,"count":0},
            {"kind":"files","title":"Files read","tokens":240,"count":3,"top":{"label":"schema.sql","tokens":120,"count":1}}],
            "suggestion":{"entry":"m4","label":"schema.sql"}}"""
        val b = ProtoJson.parseToJsonElement(json).jsonObject.decode<ContextBreakdown>()
        assertEquals(2, b.rows.size)
        assertEquals("schema.sql", summarizeOffer(b)?.label)
        assertEquals("m4", summarizeOffer(b)?.entry)
        // 79 of 1000 is under 8%: no offer even when the Mac suggested it.
        val small = b.copy(rows = listOf(BreakdownRow("files", "Files read", 240, 3, BreakdownTop("schema.sql", 79, 1))))
        assertNull(summarizeOffer(small))
        assertNull(summarizeOffer(b.copy(suggestion = null)))
        // Before any usage the Mac sends no rows.
        assertEquals(emptyList<BreakdownRow>(), ProtoJson.parseToJsonElement("""{"canCompact":false}""").jsonObject.decode<ContextBreakdown>().rows)
    }

    @Test fun tokenAndShareLabelsMatchTheMac() {
        assertEquals("152K", tokensLabel(152_300))
        assertEquals("1.2M", tokensLabel(1_240_000))
        assertEquals("900", tokensLabel(900))
        assertEquals(0.24, windowShare(240, 1000), 0.0001)
        assertEquals(0.0, windowShare(5, 0), 0.0)
        assertEquals(1.0, windowShare(5000, 1000), 0.0)
    }

    @Test fun theCardChipCountsDownInTheLastTenMinutesOnly() {
        val now = java.time.Instant.parse("2026-12-04T10:00:00Z")
        fun soon(secs: Long) = CompactionChip("soon", at = now.plusSeconds(secs).toString())
        assertEquals("compacts in 2m", compactionChipText(soon(100), now))
        assertEquals("compacts in 1m", compactionChipText(soon(5), now))
        assertEquals("compacts in 10m", compactionChipText(soon(600), now))
        assertNull(compactionChipText(soon(601), now))
        assertNull(compactionChipText(soon(-5), now))
        assertEquals("compacting…", compactionChipText(CompactionChip("compacting"), now))
        assertEquals("compacted", compactionChipText(CompactionChip("undo", id = "c1"), now))
        assertEquals("restored", compactionChipText(CompactionChip("redo", id = "c1"), now))
        assertNull(compactionChipText(null, now))
        val card = ProtoJson.parseToJsonElement("""{"id":"a","compaction":{"kind":"undo","id":"c1"}}""").jsonObject.decode<AgentCard>()
        assertEquals("c1", card.compaction?.id)
    }

    @Test fun btwIsOfferedAndParsedFromTheComposer() {
        val cmds = withBtw(listOf(SlashCommand("/compact", "compact")))
        assertEquals(listOf("btw"), slashMatches("/bt", cmds).map { commandName(it) })
        assertEquals(1, withBtw(cmds).count { commandName(it) == "btw" })
        assertEquals("where is the retry logic?", btwQuestion("/btw where is the retry logic? "))
        assertEquals("a\nb", btwQuestion("/btw a\nb"))
        assertEquals("", btwQuestion("/btw"))
        assertEquals("", btwQuestion("/btw   "))
        assertNull(btwQuestion("/btwx hi"))
        assertNull(btwQuestion("hello /btw"))
        assertNull(btwQuestion("/compact"))
    }

    @Test fun btwChatsDecodeAndFollowUpsRespectTheCap() {
        val chat = ProtoJson.parseToJsonElement(
            """{"chat":{"id":"c1","title":"q","answering":true,"turns":[{"question":"q","answer":"a","tools":[{"id":"t","kind":"read","title":"Read net/client.go","subject":"net/client.go","failed":false},{"id":"u","title":"Bash","subject":"ls","failed":true}]}]}}""",
        ).jsonObject.decode<BtwResult>().chat!!
        assertTrue(chat.answering)
        assertEquals("Read net/client.go", btwToolLine(chat.turns[0].tools[0]))
        assertEquals("Bash ls (failed)", btwToolLine(chat.turns[0].tools[1]))
        assertEquals(null, chat.turns[0].error)
        assertFalse(btwContinues(null))
        assertFalse(btwContinues(chat))
        val done = chat.copy(answering = false)
        assertTrue(btwContinues(done))
        assertFalse(btwContinues(done.copy(turns = List(BTW_MAX_TURNS) { chat.turns[0] })))
        assertEquals(emptyList<BtwChat>(), ProtoJson.parseToJsonElement("""{}""").jsonObject.decode<BtwList>().chats)
    }

    @Test fun contentSearchResultsDecodeSummariseAndHighlight() {
        val r = ProtoJson.parseToJsonElement(
            """{"repo":"/r","files":2,"truncated":false,"hits":[{"path":"a.go","line":3,"text":"    retry(3)","ranges":[[4,9]]},{"path":"a.go","line":9,"text":"x := Retry","ranges":[[5,10],[99,120],[2,2]]},{"path":"b.go","line":1,"text":"retry","ranges":[[0,5]]}]}""",
        ).jsonObject.decode<FsSearch>()
        assertEquals("2 files · 3 matches", searchSummary(r))
        assertEquals("1 file · 1 match", searchSummary(FsSearch(hits = listOf(r.hits[0]), files = 1)))
        assertEquals("No matches.", searchSummary(FsSearch()))
        assertTrue(searchSummary(r.copy(truncated = true)).contains("first 3 matches"))
        assertEquals(listOf(5 until 10), hitRanges(r.hits[1]).filter { it.first == 5 })
        assertEquals(listOf(5 until 10), hitRanges(r.hits[1]))
        val t = trimHit(r.hits[0])
        assertEquals("retry(3)", t.text)
        assertEquals(listOf(0 until 5), hitRanges(t))
        assertEquals(listOf("a.go", "b.go"), groupHits(r.hits).map { it.first })
        assertEquals(2, groupHits(r.hits)[0].second.size)
    }

    @Test fun shellCommandNeedsABangAndACommandAndALiteralBangIsPlainText() {
        assertEquals("make test", shellCommand("! make test"))
        assertEquals("ls", shellCommand("!ls"))
        assertNull(shellCommand("!"))
        assertNull(shellCommand("!   "))
        assertNull(shellCommand("\\! not a command"))
        assertNull(shellCommand("make test"))
        assertTrue(isShellText("! x"))
        assertFalse(isShellText("\\!x"))
    }

    @Test fun shellCardHeaderShowsExitCodeAndTime() {
        assertEquals("! make test · exit 0 · 12s", shellSummary(ShellInfo(command = "make test", exitCode = 0, seconds = 12.4)))
        assertEquals("! ls · exit 2 · 0.1s", shellSummary(ShellInfo(command = "ls", exitCode = 2, seconds = 0.14)))
        assertEquals("! sleep 500 · timed out · 120s", shellSummary(ShellInfo(command = "sleep 500", exitCode = 143, seconds = 120.0, timedOut = true)))
        val e = ProtoJson.parseToJsonElement("""{"id":"a","kind":"notice","text":"$ ls","shell":{"command":"ls","exitCode":1,"output":"x","kept":true}}""").jsonObject.decode<Entry>()
        assertEquals("ls", e.shell?.command)
        assertTrue(e.shell?.kept == true)
        assertNull(Entry(id = "b").shell)
    }
}
