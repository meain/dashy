package dev.meain.dashy

import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

class QuickAskTest {
    private fun q(s: String): QuickAsk = ProtoJson.parseToJsonElement(s).decode()

    @Test fun parsesEachState() {
        val w = q("""{"id":"ab12cd34","state":"working","question":"capital of France?","text":"Par","activity":"Searching"}""")
        assertTrue(w.busy)
        assertEquals("Searching", w.activity)
        val a = q("""{"id":"ab12cd34","state":"answered","question":"capital of France?","text":"Paris","sources":["web"]}""")
        assertFalse(a.busy)
        assertEquals(listOf("web"), a.sources)
        val t = q("""{"id":"t1","state":"task","question":"fix the bug","text":"",
            "task":{"project":"/Users/me/dev/x","name":"x","isolation":"jjWorkspace","summary":"Fix it","model":"opus"}}""")
        assertEquals("x", t.task?.name)
        assertEquals("opus", t.task?.model)
        assertNull(t.task?.mode)
        val s = q("""{"id":"t1","state":"started","question":"fix the bug","text":"","agent":"6F1D-UUID"}""")
        assertEquals("6F1D-UUID", quickStartedAgent(s))
        val f = q("""{"id":"t1","state":"failed","question":"fix the bug","text":"","error":"No project"}""")
        assertEquals("No project", f.error)
        assertNull(quickStartedAgent(f))
    }

    @Test fun actionsPerState() {
        fun acts(state: String) = quickActions(QuickAsk("i", state = state))
        assertEquals(setOf(QuickAction.MakeAgent, QuickAction.Dismiss), acts("working"))
        assertEquals(setOf(QuickAction.MakeAgent, QuickAction.FollowUp, QuickAction.Dismiss), acts("answered"))
        assertEquals(setOf(QuickAction.Start, QuickAction.Cancel), acts("task"))
        assertEquals(setOf(QuickAction.Dismiss), acts("starting"))
        assertTrue(acts("started").isEmpty())
        assertTrue(QuickAction.MakeAgent in acts("failed"))
    }

    @Test fun mergeKeepsTheAskOnScreen() {
        val cur = QuickAsk("a", state = "working", text = "Pa")
        // A streamed update for the same ask replaces it.
        assertEquals("Par", mergeQuickAsk(cur, cur.copy(text = "Par"))?.text)
        // An event for another ask (the one a follow-up replaced) is dropped.
        assertSame(cur, mergeQuickAsk(cur, QuickAsk("old", state = "answered")))
        // Nothing on screen: nothing to update.
        assertNull(mergeQuickAsk(null, cur))
        // A late "starting" never undoes "started".
        val started = QuickAsk("a", state = "started", agent = "g")
        assertSame(started, mergeQuickAsk(started, QuickAsk("a", state = "starting")))
        // Failed can go back to starting (Make it an agent after a failure).
        assertEquals("starting", mergeQuickAsk(QuickAsk("a", state = "failed"), QuickAsk("a", state = "starting"))?.state)
    }

    @Test fun args() {
        val a = quickAskArgs("  and China? ", "ab12")
        assertEquals("and China?", a["text"]!!.jsonPrimitive.content)
        assertEquals("ab12", a["previous"]!!.jsonPrimitive.content)
        assertNull(quickAskArgs("hi")["previous"])
    }
}
