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
}
