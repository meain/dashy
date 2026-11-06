package dev.meain.dashy

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class InstancesTest {
    private var n = 0
    private fun id() = "id${++n}"

    private fun two(): InstanceList {
        n = 0
        return InstanceList()
            .paired("http://h:7878", "aa", "t1", "MacBook", false, ::id)
            .paired("http://h:7879", "bb", "t2", "MacBook", true, ::id)
    }

    @Test fun pairingAddsAndActivates() {
        val l = two()
        assertEquals(2, l.items.size)
        assertEquals("id2", l.activeId)
        assertTrue(l.active!!.debug)
    }

    @Test fun repairingTheSameNodeUpdatesAndKeepsTheName() {
        val named = two().rename("id1", "Work").activate("id1")
        val again = named.paired("http://other:7878", "aa", "t9", "MacBook", false, ::id)
        assertEquals(2, again.items.size)
        assertEquals("id1", again.activeId)
        assertEquals("Work", again.active!!.name)
        assertEquals("t9", again.active!!.token)
    }

    @Test fun labelPrefersTheUsersName() {
        val l = two().rename("id2", "  Debug  ")
        assertEquals("Debug", l.items[1].label)
        assertEquals("MacBook", l.items[0].label)
        assertEquals("MacBook", l.rename("id2", "").items[1].label)
    }

    @Test fun switchingOnlyChangesTheActiveOne() {
        val l = two().activate("id1")
        assertEquals("id1", l.activeId)
        assertEquals("id1", l.activate("nope").activeId)
        assertEquals("t1", l.active!!.token)
    }

    @Test fun activeFieldsAreEditedInPlace() {
        val l = two().activate("id1").withToken(null).withHost("http://x:1")
        assertNull(l.items[0].token)
        assertEquals("http://x:1", l.items[0].host)
        assertEquals("t2", l.items[1].token)
    }

    @Test fun hostInfoMarksDebugAndKeepsNameOnNull() {
        val l = two().activate("id1").withHostInfo(null, true)
        assertTrue(l.active!!.debug)
        assertEquals("MacBook", l.active!!.hostName)
    }

    @Test fun forgettingTheActiveOneFallsBackToAnother() {
        val l = two().forget("id2")
        assertEquals(listOf("id1"), l.items.map { it.id })
        assertEquals("id1", l.activeId)
        assertNull(l.forget("id1").activeId)
        // Forgetting an inactive one leaves the active one alone.
        assertEquals("id2", two().forget("id1").activeId)
    }

    @Test fun roundTripsThroughJson() {
        val l = two().rename("id1", "Work")
        assertEquals(l, InstanceList.fromJson(l.toJson()))
        assertNull(InstanceList.fromJson("not json"))
        assertNull(InstanceList.fromJson(null))
    }

    @Test fun credentialsDefaultsBehaveLikeASingleInstance() {
        val c = MemCreds()
        c.paired("http://h:1", null, "tok", "phone", "Mac", false)
        assertEquals("tok", c.token)
        c.forgetActive()
        assertNull(c.token)
        assertNull(c.host)
    }
}
