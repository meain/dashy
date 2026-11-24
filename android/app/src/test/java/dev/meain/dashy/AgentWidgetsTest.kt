package dev.meain.dashy

import kotlinx.serialization.json.int
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class AgentWidgetsTest {
    /** What `RemoteJSON.widget` sends for the widget in RemoteWidgetsTests.swift (unset fields left out). */
    private val deploy = """
        {"id":"deploy","title":"Deploy","pinned":true,"open":true,"updated":"2026-11-24T10:00:00Z",
         "summary":{"text":"half done"},
         "blocks":[
          {"type":"progress","index":0,"label":"Rollout","fraction":0.5},
          {"type":"checklist","index":1,"id":"todo","notify":true,"items":[{"text":"build"},{"text":"ship","done":true}]},
          {"type":"steps","index":2,"items":[{"text":"lint","state":"passed","status":"done"},{"text":"e2e","state":"wip","status":"running"}]},
          {"type":"markdown","index":3,"text":"intro\n- [ ] read logs\n- [x] page"},
          {"type":"buttons","index":4,"buttons":[
            {"label":"Roll back","confirm":true,"primary":false,"action":"roll back now"},
            {"label":"Dash","confirm":false,"primary":false,"open":"https://example.com"}]},
          {"type":"table","index":5,"columns":["a","b"],"rows":[["1","2"]]},
          {"type":"log","index":6,"lines":["x","y","z"],"max":2},
          {"type":"metric","index":7,"label":"p95","value":"120ms","trend":[1.0,2.0],"since":"2026-11-06T06:50:00Z"}
         ]}
    """.trimIndent()

    private fun parse(s: String): AgentWidget = ProtoJson.parseToJsonElement(s).decode()

    @Test fun parsesEveryBlock() {
        val w = parse(deploy)
        assertEquals("Deploy", w.title)
        assertTrue(w.pinned)
        assertEquals("half done", w.summary?.text)
        val b = w.blocks
        assertEquals(8, b.size)
        assertEquals(0.5, b[0].fraction!!, 0.0)
        assertEquals("todo", b[1].id)
        assertTrue(b[1].notify)
        assertNull(b[1].items[0].done)
        assertEquals(true, b[1].items[1].done)
        assertEquals(listOf("done", "running"), b[2].items.map { it.status })
        assertEquals("wip", b[2].items[1].state)
        assertEquals("roll back now", b[4].buttons[0].action)
        assertTrue(b[4].buttons[0].confirm)
        assertEquals(listOf(listOf("1", "2")), b[5].rows)
        assertEquals(listOf("y", "z"), logTail(b[6]))
        assertEquals(listOf(1.0, 2.0), b[7].trend)
        assertEquals("120ms", b[7].value)
        assertEquals(7, b[7].index)
    }

    @Test fun openResultAndEventCarryWidgets() {
        val open = ProtoJson.parseToJsonElement("""{"agent":{"id":"a"},"entries":[],"total":0,"meta":{},"widgets":[$deploy]}""").decode<OpenResult>()
        assertEquals("deploy", open.widgets.single().id)
        val ev = ProtoJson.parseToJsonElement("""{"agent":"a","widgets":[$deploy,{"id":"n","pinned":false,"open":false,"updated":"","blocks":[]}]}""").decode<WidgetsEvent>()
        assertEquals("a", ev.agent)
        assertEquals(2, ev.widgets.size)
        assertFalse(ev.widgets[1].open)
    }

    @Test fun cardSummary() {
        val c = ProtoJson.parseToJsonElement("""{"id":"a","widgetSummary":{"text":"Deploy: half done","callout":false,"progress":0.5}}""").decode<AgentCard>()
        assertEquals("Deploy: half done", c.widgetSummary?.text)
        assertEquals(0.5, c.widgetSummary?.progress!!, 0.0)
        val call = ProtoJson.parseToJsonElement("""{"id":"a","widgetSummary":{"text":"Disk low","tone":"error","callout":true}}""").decode<AgentCard>()
        assertTrue(call.widgetSummary!!.callout)
        assertEquals("error", call.widgetSummary!!.tone)
        assertNull(ProtoJson.parseToJsonElement("""{"id":"a"}""").decode<AgentCard>().widgetSummary)
    }

    @Test fun pinnedFirst() {
        val l = listOf(AgentWidget("a"), AgentWidget("b", pinned = true), AgentWidget("c"))
        assertEquals(listOf("b", "a", "c"), orderedWidgets(l).map { it.id })
    }

    @Test fun markdownTaskLines() {
        val parts = markdownParts("intro\n- [ ] read logs\n- [x] page\ntail")
        assertEquals(MdPart.Text("intro"), parts[0])
        assertEquals(MdPart.Task(1, "read logs", false), parts[1])
        assertEquals(MdPart.Task(2, "page", true), parts[2])
        assertEquals(MdPart.Text("tail"), parts[3])
        assertNull(markdownTask("- not a task"))
    }

    @Test fun checkArgsUseBlockIndex() {
        val a = widgetCheckArgs("ag", "deploy", 3, 1, true)
        assertEquals(3, a["block"]!!.jsonPrimitive.int)
        assertEquals(1, a["index"]!!.jsonPrimitive.int)
        assertTrue(a["on"]!!.jsonPrimitive.boolean)
        assertEquals("deploy", a["widget"]!!.jsonPrimitive.content)
    }

    @Test fun buttonRouting() {
        assertEquals(ButtonRoute.Send("go"), buttonRoute(WidgetButton("Go", action = "go")))
        assertEquals(ButtonRoute.Open("https://x.dev/a"), buttonRoute(WidgetButton("Open", open = "https://x.dev/a")))
        assertEquals(ButtonRoute.None, buttonRoute(WidgetButton("Bad", open = "file:///etc/passwd")))
        assertEquals(ButtonRoute.Copy("abc"), buttonRoute(WidgetButton("Copy", copy = "abc")))
        assertEquals(ButtonRoute.None, buttonRoute(WidgetButton("Empty")))
    }

    @Test fun confirmAsksFirst() {
        var asked: WidgetButton? = null
        val ran = mutableListOf<ButtonRoute>()
        val danger = WidgetButton("Roll back", confirm = true, action = "roll back now")
        pressButton(danger, { asked = it }, { ran += it })
        assertEquals(danger, asked)
        assertTrue(ran.isEmpty())
        pressButton(WidgetButton("Dash", open = "https://example.com"), { asked = null }, { ran += it })
        assertEquals(listOf<ButtonRoute>(ButtonRoute.Open("https://example.com")), ran)
        // A button that does nothing never asks.
        asked = null
        pressButton(WidgetButton("x", confirm = true), { asked = it }, { ran += it })
        assertNull(asked)
    }

    @Test fun unknownBlockFieldsAreIgnored() {
        val w = parse("""{"id":"w","pinned":false,"open":true,"updated":"","blocks":[{"type":"sparkle","index":0,"wat":1,"text":"hi"}]}""")
        assertEquals("sparkle", w.blocks[0].type)
        assertEquals("hi", w.blocks[0].text)
    }
}
