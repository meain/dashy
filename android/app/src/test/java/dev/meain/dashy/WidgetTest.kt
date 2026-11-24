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
