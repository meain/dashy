package dev.meain.dashy

import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class SnapshotTest {
    @Test fun roundTripsTheAgentList() {
        val s = AgentSnapshot(1234, listOf(AgentCard(id = "a", title = "Fix", state = "needs-you", pendingRequests = listOf(Request(id = "r", command = "ls")))))
        assertEquals(s, decodeSnapshot(encodeSnapshot(s)))
        assertNull(decodeSnapshot("not json"))
        assertNull(decodeSnapshot(null))
    }

    @Test fun storeKeepsOneFilePerInstance() {
        val dir = Files.createTempDirectory("snap").toFile()
        val store = SnapshotStore(dir)
        store.save("one", AgentSnapshot(1, listOf(AgentCard(id = "a"))))
        store.save("two", AgentSnapshot(2, listOf(AgentCard(id = "b"))))
        assertEquals("a", store.load("one")!!.agents.single().id)
        assertEquals(2L, store.load("two")!!.savedAt)
        store.delete("one")
        assertNull(store.load("one"))
        // Ids are file names only after dropping anything that could climb out of the folder.
        store.save("../x", AgentSnapshot(3))
        assertEquals(3L, store.load("../x")!!.savedAt)
        assertEquals(false, java.io.File(dir.parentFile, "x.json").exists())
        dir.deleteRecursively()
    }

    @Test fun ago() {
        assertEquals("just now", agoText(0, 30_000))
        assertEquals("12 min ago", agoText(0, 12 * 60_000L))
        assertEquals("3 h ago", agoText(0, 3 * 3_600_000L))
        assertEquals("1 day ago", agoText(0, 86_400_000L))
        assertEquals("just now", agoText(10_000, 0))
    }
}
