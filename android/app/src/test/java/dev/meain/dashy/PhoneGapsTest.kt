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
}
