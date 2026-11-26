package dev.meain.dashy

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ToolFoldTest {
    private fun tool(kind: String, status: String = "completed", title: String = "", paths: List<String> = emptyList(), command: String? = null, description: String? = null) =
        Entry(kind = "tool", tool = Tool(kind = kind, status = status, title = title, paths = paths, command = command, description = description))
    private fun e(kind: String) = Entry(kind = kind)

    @Test fun foldsFinishedRunsOfTwoOrMore() {
        val es = listOf(e("user"), tool("read"), e("thought"), tool("edit"), e("agent"))
        assertEquals(listOf(1..3), foldedRuns(es))
    }

    @Test fun inlineWidgetBreaksTheRun() {
        val w = Entry(kind = "tool", tool = Tool(kind = "other", widget = AgentWidget(id = "inline")))
        val es = listOf(tool("read"), tool("read"), w, tool("edit"), tool("edit"), e("agent"))
        assertEquals(listOf(0..1, 3..4), foldedRuns(es))
    }

    @Test fun lastRunStaysOpen() {
        assertEquals(emptyList<IntRange>(), foldedRuns(listOf(e("user"), tool("read"), tool("edit"))))
    }

    @Test fun singleToolCallIsNotFolded() {
        assertEquals(emptyList<IntRange>(), foldedRuns(listOf(tool("read"), e("thought"), e("agent"))))
    }

    @Test fun foldsEachRunSeparatelyAndAtTurnEnd() {
        val es = listOf(tool("read"), tool("read"), e("agent"), tool("edit"), tool("edit"), e("turnEnd"))
        assertEquals(listOf(0..1, 3..4), foldedRuns(es))
    }

    @Test fun summaryCountsKindsAndFailures() {
        val s = foldSummary(listOf(tool("edit"), tool("edit"), tool("execute", "failed"), tool("read"), tool("mcp")).map { it.tool!! })
        assertEquals("5 tool calls · 2 edits · 1 command · 1 read · 1 other", s.text)
        assertEquals(1, s.failed)
    }

    @Test fun namesAndArguments() {
        val bash = tool("execute", title = "nix develop --command ./gradlew test", command = "nix develop --command ./gradlew test", description = "Run unit tests").tool!!
        assertEquals("Bash", toolName(bash))
        assertEquals("Run unit tests", toolArg(bash))
        assertEquals("nix develop --command ./gradlew test", toolDetail(bash))
        val noDesc = tool("execute", title = "ls -la", command = "ls -la\npwd").tool!!
        assertEquals("ls -la", toolArg(noDesc))
        assertNull(toolDetail(noDesc))
        val edit = tool("edit", title = "Edit /a/b/c/Thread.kt", paths = listOf("/a/b/c/Thread.kt")).tool!!
        assertEquals("Thread.kt", toolArg(edit))
        assertEquals("/a/b/c", toolDetail(edit))
        assertEquals("", toolName(tool("other", title = "Update todos").tool!!))
        assertEquals("Update todos", toolArg(tool("other", title = "Update todos").tool!!))
        assertEquals("src/x", toolArg(tool("read", title = "Read src/x").tool!!))
    }
}
