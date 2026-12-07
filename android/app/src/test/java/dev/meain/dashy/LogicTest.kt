package dev.meain.dashy

import java.time.Instant
import java.time.ZoneOffset
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class LogicTest {
    private val cmds = listOf(SlashCommand("/review", "Review"), SlashCommand("compact", "Compact"), SlashCommand("init", "Init"), SlashCommand("pr-review", "PR"))

    @Test fun slashPrefixBeforeSubstring() {
        assertEquals(listOf("review", "pr-review"), slashMatches("/rev", cmds).map(::commandName))
        assertEquals(listOf("pr-review", "compact").size, 2)
        assertEquals(4, slashMatches("/", cmds).size)
        assertEquals(listOf("compact"), slashMatches("/COM", cmds).map(::commandName))
    }

    @Test fun slashOnlyAtStartWithoutSpace() {
        assertTrue(slashMatches("hello /rev", cmds).isEmpty())
        assertTrue(slashMatches("/review now", cmds).isEmpty())
        assertTrue(slashMatches("", cmds).isEmpty())
        assertEquals(2, slashMatches("/", cmds, limit = 2).size)
    }

    @Test fun quickChipsFollowState() {
        val q = listOf(
            QuickReply("a", "Keep going", "Keep going.", "while working"),
            QuickReply("b", "Run tests", "Run the tests.", "when finished or idle"),
            QuickReply("c", "Dup", "Yes please", "when finished or idle"),
        )
        assertEquals(listOf("Yes please", "Keep going."), quickChips(listOf("Yes please", " "), q, working = true).map { it.prompt })
        val idle = quickChips(listOf("Yes please"), q, working = false)
        assertEquals(listOf("Yes please", "Run the tests."), idle.map { it.prompt })
        assertEquals("Run tests", idle[1].label)
    }

    @Test fun quietHoursWrapAroundMidnight() {
        val q = QuietHours(true, 22 * 60, 7 * 60)
        assertTrue(q.isQuiet(23 * 60))
        assertTrue(q.isQuiet(0))
        assertTrue(q.isQuiet(6 * 60 + 59))
        assertFalse(q.isQuiet(7 * 60))
        assertFalse(q.isQuiet(12 * 60))
        assertTrue(q.isQuiet(22 * 60))
    }

    @Test fun quietHoursSameDayAndDisabled() {
        val q = QuietHours(true, 13 * 60, 14 * 60)
        assertTrue(q.isQuiet(13 * 60 + 30))
        assertFalse(q.isQuiet(14 * 60))
        assertFalse(QuietHours(false, 0, 1439).isQuiet(10))
        assertFalse(QuietHours(true, 60, 60).isQuiet(60))
        assertEquals("07:05", formatMinutes(7 * 60 + 5))
    }

    private fun agent(id: String, state: String, vararg reqs: Request) = AgentCard(id = id, title = "T$id", state = state, pendingRequests = reqs.toList())
    private fun perm(id: String) = Request(id = id, kind = "permission", summary = "Run rm -rf /", command = "rm -rf /")

    @Test fun firstListIsBaseline() {
        val t = AlertTracker()
        val u = t.update(listOf(agent("1", "needs-you", perm("r1")), agent("2", "done")))
        assertTrue(u.alerts.isEmpty())
        // Still deduplicated afterwards.
        assertTrue(t.update(listOf(agent("1", "needs-you", perm("r1")), agent("2", "done"))).alerts.isEmpty())
    }

    @Test fun needsYouAlertsOncePerRequestAndNeverLeaksCommand() {
        val t = AlertTracker()
        t.update(listOf(agent("1", "working")))
        val u = t.update(listOf(agent("1", "needs-you", perm("r1"))))
        assertEquals(1, u.alerts.size)
        val a = u.alerts[0]
        assertEquals("T1 needs you", a.title)
        assertEquals("Wants permission", a.text)
        assertFalse(a.text.contains("rm -rf") || a.title.contains("rm -rf"))
        assertEquals("1:r1", a.key)
        assertTrue(t.update(listOf(agent("1", "needs-you", perm("r1")))).alerts.isEmpty())
        // A second request is a new alert.
        val u2 = t.update(listOf(agent("1", "needs-you", perm("r1"), perm("r2"))))
        assertEquals(listOf("1:r2"), u2.alerts.map { it.key })
    }

    @Test fun planAndQuestionShowSummary() {
        assertEquals("Add caching", requestBody(Request(id = "p", kind = "permission", plan = true, summary = " Add caching ")))
        assertEquals("Which db?", requestBody(Request(id = "q", kind = "question", summary = "Which db?")))
        assertEquals("Wants permission", requestBody(perm("x")))
        assertEquals("Needs you", requestBody(Request(id = "f", kind = "form")))
        assertEquals("Waiting for you", requestBody(null))
    }

    @Test fun clearedWhenRequestDisappears() {
        val t = AlertTracker()
        t.update(listOf(agent("1", "working")))
        t.update(listOf(agent("1", "needs-you", perm("r1"))))
        val u = t.update(listOf(agent("1", "working")))
        assertEquals(listOf("1:r1"), u.cleared)
        assertTrue(t.update(listOf(agent("1", "working"))).cleared.isEmpty())
        // Gone agent clears too.
        t.update(listOf(agent("1", "needs-you", perm("r9"))))
        assertEquals(listOf("1:r9"), t.update(emptyList()).cleared)
    }

    @Test fun doneAlertOnlyAfterWorking() {
        val t = AlertTracker()
        t.update(listOf(agent("1", "working"), agent("2", "idle")))
        val u = t.update(listOf(agent("1", "done"), agent("2", "done")))
        assertEquals(listOf("1:done"), u.alerts.map { it.key })
        assertEquals("T1 is done", u.alerts[0].title)
        assertTrue(t.update(listOf(agent("1", "done"), agent("2", "done"))).alerts.isEmpty())
        // Works again for the next turn.
        t.update(listOf(agent("1", "working")))
        assertEquals(1, t.update(listOf(agent("1", "done"))).alerts.size)
    }

    @Test fun needsYouWithoutRequestUsesStateKey() {
        val t = AlertTracker()
        t.update(listOf(agent("1", "working")))
        assertEquals(listOf("1:needs"), t.update(listOf(agent("1", "needs-you"))).alerts.map { it.key })
    }

    @Test fun specInWords() {
        assertEquals("Every 30 minutes", specWords("every 30m"))
        assertEquals("Every minute", specWords("every 1m"))
        assertEquals("Every hour", specWords("every 1h"))
        assertEquals("Every 2 days", specWords("every 2d"))
        assertEquals("Every hour", specWords("hourly"))
        assertEquals("Daily at 09:00", specWords("daily 09:00"))
        assertEquals("Weekdays at 09:00", specWords("Weekdays 09:00"))
        assertEquals("Weekdays at 09:00", specWords("0 9 * * 1-5"))
        assertEquals("Daily at 08:05", specWords("5 8 * * *"))
        assertEquals("Every 15 minutes", specWords("*/15 * * * *"))
        assertEquals("Every hour", specWords("0 * * * *"))
        assertEquals("Mondays at 10:30", specWords("30 10 * * 1"))
        assertEquals("Weekends at 10:00", specWords("0 10 * * 0,6"))
        assertEquals("0 9 1 * *", specWords("0 9 1 * *"))
        assertEquals("whenever", specWords("whenever"))
    }

    private val now = Instant.parse("2026-10-28T10:00:00Z")

    @Test fun nextRunFormatting() {
        assertEquals("in 3h · Wed 13:00", nextRunText("2026-10-28T13:00:00Z", now, ZoneOffset.UTC))
        assertEquals("in 25m · Wed 10:25", nextRunText("2026-10-28T10:25:00Z", now, ZoneOffset.UTC))
        assertEquals("in 2d · Fri 10:00", nextRunText("2026-10-30T10:00:00+00:00", now, ZoneOffset.UTC))
        assertEquals("now · Wed 09:00", nextRunText("2026-10-28T09:00:00Z", now, ZoneOffset.UTC))
        assertEquals("-", nextRunText(null, now))
        assertEquals("-", nextRunText("garbage", now))
    }

    @Test fun lastRunFormatting() {
        assertEquals("started · 2h ago", lastRunText("started", "2026-10-28T08:00:00Z", now))
        assertEquals("failed: boom · 5m ago", lastRunText("failed: boom", "2026-10-28T09:55:00Z", now))
        assertEquals("ran just now", lastRunText(null, "2026-10-28T09:59:59Z", now))
        assertEquals("never run", lastRunText(null, null, now))
        assertEquals("skipped: busy", lastRunText("skipped: busy", null, now))
    }

    @Test fun appLockGracePeriod() {
        assertFalse(shouldLock(false, 0, 100_000))
        assertFalse(shouldLock(true, null, 100_000))
        assertFalse(shouldLock(true, 80_000, 100_000))
        assertFalse(shouldLock(true, 70_000, 100_000))
        assertTrue(shouldLock(true, 69_999, 100_000))
    }

    @Test fun initialLockDecision() {
        assertFalse(initialLocked(false, null, false))
        assertTrue(initialLocked(true, null, false)) // fresh launch
        assertTrue(initialLocked(true, null, true))
        assertFalse(initialLocked(true, false, true)) // rotation while unlocked
        assertTrue(initialLocked(true, true, true)) // rotation while locked
        assertTrue(initialLocked(true, false, false)) // process death: new process, never unlocked
        assertTrue(initialLocked(true, true, false))
    }

    @Test fun onlyContentUrisAreAccepted() {
        assertTrue(isContentUri("content"))
        assertTrue(isContentUri("CONTENT"))
        assertFalse(isContentUri("file"))
        assertFalse(isContentUri(null))
    }

    @Test fun warnsOnlyForUntrustedPlainHttpHosts() {
        assertFalse(isUnencryptedExposed("100.64.0.1:7878"))
        assertFalse(isUnencryptedExposed("http://100.127.255.255:7878"))
        assertTrue(isUnencryptedExposed("100.128.0.1"))
        assertTrue(isUnencryptedExposed("100.63.0.1"))
        assertFalse(isUnencryptedExposed("127.0.0.1:7878"))
        assertFalse(isUnencryptedExposed("localhost:7878"))
        assertFalse(isUnencryptedExposed("[::1]:7878"))
        assertFalse(isUnencryptedExposed("192.168.1.6:7878"))
        assertFalse(isUnencryptedExposed("http://10.0.0.5:7878/"))
        assertFalse(isUnencryptedExposed("172.16.0.1"))
        assertTrue(isUnencryptedExposed("172.32.0.1"))
        assertFalse(isUnencryptedExposed("mac.local:7878"))
        assertTrue(isUnencryptedExposed("8.8.8.8:7878"))
        assertTrue(isUnencryptedExposed("example.com"))
        assertFalse(isUnencryptedExposed("https://example.com"))
        assertFalse(isUnencryptedExposed(""))
        assertFalse(isUnencryptedExposed(null))
    }

    @Test fun turnEndLabels() {
        assertEquals("Turn 3 done · 14:32", turnEndLabel("end_turn", 3, "2026-12-07T14:32:10Z", ZoneOffset.UTC))
        assertEquals("Cancelled · 09:05", turnEndLabel("cancelled", 1, "2026-12-07T09:05:00Z", ZoneOffset.UTC))
        assertEquals("Stopped: max tokens", turnEndLabel("max_tokens", 2, "", ZoneOffset.UTC))
        assertEquals("Turn 4", turnEndLabel("", 4, null, ZoneOffset.UTC))
    }

    @Test fun searchAndLabels() {
        val a = AgentCard(id = "1", title = "Fix login", project = "web-app", lastMessage = "Updated the Auth flow")
        assertTrue(matchesQuery(a, ""))
        assertTrue(matchesQuery(a, "LOGIN"))
        assertTrue(matchesQuery(a, "web"))
        assertTrue(matchesQuery(a, " auth "))
        assertFalse(matchesQuery(a, "zzz"))
        assertEquals("Docs", linkLabel(LinkItem("https://example.com/a", "Docs")))
        assertEquals("example.com", linkLabel(LinkItem("https://example.com/a")))
        assertEquals("not a url", linkLabel(LinkItem("not a url")))
        assertEquals("$1.50", formatCost(1.5))
        assertEquals("", formatCost(0.0))
        assertEquals("28 Oct 2026", shortDate("2026-10-28T23:00:00Z", ZoneOffset.UTC))
        assertEquals("", shortDate("nope"))
    }
}
