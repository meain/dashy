package dev.meain.dashy

import org.junit.Assert.assertEquals
import org.junit.Test

class SortFilterTest {
    private val a = AgentCard(id = "a", title = "Fix login", state = "needs-you", project = "web", updated = "2026-11-24T10:00:00Z", cost = 0.5, tag = "review")
    private val b = AgentCard(id = "b", title = "Refactor", state = "working", project = "api", updated = "2026-11-24T12:00:00Z", cost = 2.0)
    private val c = AgentCard(id = "c", title = "Docs", state = "idle", project = "web", updated = "2026-11-24T11:00:00Z", cost = 1.0)
    private val d = AgentCard(id = "d", title = "Later", state = "planned", project = "api", updated = "2026-11-23T11:00:00Z")
    private val e = AgentCard(id = "e", title = "Old", state = "done", project = "", updated = "2026-11-20T11:00:00Z", cost = 3.0, tag = "review")
    private val all = listOf(a, b, c, d, e)

    @Test fun filtersCombine() {
        assertEquals(listOf("c", "d"), filterAgents(all, "", "idle").map { it.id })
        assertEquals(listOf("a", "c"), filterAgents(all, "", "all", project = "web").map { it.id })
        assertEquals(listOf("a", "e"), filterAgents(all, "", "all", tag = "review").map { it.id })
        assertEquals(listOf("a"), filterAgents(all, "login", "need", tag = "review").map { it.id })
        assertEquals(emptyList<String>(), filterAgents(all, "", "work", project = "web").map { it.id })
    }

    @Test fun needsFirstKeepsTheSections() {
        assertEquals(listOf("Needs you", "Working", "Done", "Planned", "Idle"), sectionAgents(all, AgentSort.NEEDS).map { it.first })
    }

    @Test fun recentAndCostAreOneFlatList() {
        assertEquals(listOf("b", "c", "a", "d", "e"), sectionAgents(all, AgentSort.RECENT).single().second.map { it.id })
        assertEquals(listOf("e", "b", "c", "a", "d"), sectionAgents(all, AgentSort.COST).single().second.map { it.id })
        assertEquals("", sectionAgents(all, AgentSort.COST).single().first)
    }

    @Test fun projectGroupsWithNeedsYouFirst() {
        val s = sectionAgents(all, AgentSort.PROJECT)
        assertEquals(listOf("api", "No project", "web"), s.map { it.first })
        assertEquals(listOf("a", "c"), s.last().second.map { it.id })
        assertEquals(listOf("b", "d"), s.first().second.map { it.id })
    }

    @Test fun twoPaneFrom600dp() {
        assertEquals(false, twoPane(411))
        assertEquals(true, twoPane(600))
        assertEquals(true, twoPane(915))
    }

    @Test fun unknownSortFallsBackToNeedsFirst() {
        assertEquals(AgentSort.NEEDS, AgentSort.of(null))
        assertEquals(AgentSort.COST, AgentSort.of("COST"))
        assertEquals(AgentSort.NEEDS, AgentSort.of("bogus"))
    }
}
