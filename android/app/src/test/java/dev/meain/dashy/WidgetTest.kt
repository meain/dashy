package dev.meain.dashy

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class WidgetTest {
    private val up = ConnectionState.Connected

    @Test fun countsAndPicksAnOpenRequestFirst() {
        val err = AgentCard(id = "e", title = "Broken", state = "error", error = "crashed")
        val ask = AgentCard(id = "a", title = "Fix login", state = "needs-you", pendingRequests = listOf(Request(id = "r", summary = "Run go test", command = "go test")))
        val s = widgetSummary(listOf(err, AgentCard(id = "w", state = "working"), ask), up)
        assertEquals("2 need you", s.headline)
        assertEquals("a", s.agentId)
        assertEquals("Fix login", s.title)
        assertEquals("Run go test", s.detail)
        assertEquals("", s.status)
    }

    @Test fun questionsShowTheirSummary() {
        val q = AgentCard(id = "q", title = "Plan", state = "needs-you", pendingRequests = listOf(Request(id = "r", kind = "question", summary = "Which DB?")))
        assertEquals("Which DB?", widgetSummary(listOf(q), up).detail)
        assertEquals("1 needs you", widgetSummary(listOf(q), up).headline)
    }

    @Test fun nothingNeedsYou() {
        val s = widgetSummary(listOf(AgentCard(id = "w", state = "working")), up)
        assertEquals("Nothing needs you", s.headline)
        assertNull(s.agentId)
        assertEquals("1 agent", s.status)
    }

    @Test fun statusFollowsTheConnection() {
        assertEquals("Mac unreachable", widgetSummary(emptyList(), ConnectionState.Unreachable(null)).status)
        assertEquals("Not paired", widgetSummary(null, ConnectionState.Unpaired).status)
        assertEquals("Open Dashy to connect", widgetSummary(null, up).status)
    }
}

class WidgetTickTest {
    private val list = listOf(
        AgentWidget(id = "w", blocks = listOf(
            WidgetBlock(type = "stats", index = 0),
            WidgetBlock(type = "checklist", index = 1, items = listOf(WidgetItem(text = "a", done = false), WidgetItem(text = "b", done = true))),
            WidgetBlock(type = "markdown", index = 2, text = "intro\n- [ ] one\n- [x] two"),
        )),
        AgentWidget(id = "other", blocks = listOf(WidgetBlock(type = "checklist", index = 0, items = listOf(WidgetItem(text = "z", done = false))))),
    )

    @Test fun ticksAChecklistItem() {
        val r = tickedWidgets(list, "w", 1, 0, true)
        assertEquals(listOf(true, true), r[0].blocks[1].items.map { it.done })
        assertEquals(false, r[1].blocks[0].items[0].done)
    }

    @Test fun unticksAMarkdownLine() {
        assertEquals("intro\n- [ ] one\n- [ ] two", tickedWidgets(list, "w", 2, 2, false)[0].blocks[2].text)
        assertEquals("intro\n- [x] one\n- [x] two", tickedWidgets(list, "w", 2, 1, true)[0].blocks[2].text)
    }

    @Test fun otherBlocksAndUnknownWidgetsStay() {
        assertEquals(list, tickedWidgets(list, "w", 0, 0, true))
        assertEquals(list, tickedWidgets(list, "nope", 1, 0, true))
    }

    @Test fun tablesFillTheWidthUntilTheyOverflow() {
        assertEquals(400f, tableColumnDp(2, 800f), 0.01f)
        assertEquals(110f, tableColumnDp(10, 800f), 0.01f)
    }
}
