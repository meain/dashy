package dev.meain.dashy

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class NotifyActionsTest {
    private fun needs(r: Request?) = Alert("1:${r?.id ?: "needs"}", "1", AlertKind.NEEDS_YOU, "A needs you", "x", r)

    @Test fun permissionGetsApproveAndDeny() {
        val r = Request(id = "req12345", kind = "permission", summary = "Run tests", command = "go test ./...")
        assertEquals(listOf(NotifAction.APPROVE, NotifAction.DENY), notificationActions(needs(r)))
    }

    @Test fun plansQuestionsAndBareNeedsYouOnlyOpenTheApp() {
        assertEquals(emptyList<NotifAction>(), notificationActions(needs(Request(id = "p", kind = "permission", plan = true))))
        assertEquals(emptyList<NotifAction>(), notificationActions(needs(Request(id = "q", kind = "question"))))
        assertEquals(emptyList<NotifAction>(), notificationActions(needs(null)))
    }

    @Test fun riskyCommandsCanOnlyBeDeniedFromTheShade() {
        val r = Request(id = "r", kind = "permission", command = "rm -rf build")
        assertEquals(listOf(NotifAction.DENY), notificationActions(needs(r)))
    }

    @Test fun doneGetsReplyAndArchive() {
        val a = Alert("1:done", "1", AlertKind.DONE, "A is done", "Finished")
        assertEquals(listOf(NotifAction.REPLY, NotifAction.ARCHIVE), notificationActions(a))
    }

    @Test fun actionsRouteToTheRightCommands() {
        assertEquals("approve" to mapOf("agent" to "a", "request" to "r"), notificationCommand(NotifAction.APPROVE, "a", "r", null))
        assertEquals("deny" to mapOf("agent" to "a", "request" to "r"), notificationCommand(NotifAction.DENY, "a", "r", null))
        assertEquals("send" to mapOf("agent" to "a", "text" to "go on"), notificationCommand(NotifAction.REPLY, "a", null, "  go on "))
        assertEquals("archive" to mapOf("agent" to "a"), notificationCommand(NotifAction.ARCHIVE, "a", null, null))
        // Approve without a request id would answer whatever is first; never send it.
        assertNull(notificationCommand(NotifAction.APPROVE, "a", null, null))
        assertNull(notificationCommand(NotifAction.REPLY, "a", null, "   "))
    }

    @Test fun expandedTextCarriesTheFullCommand() {
        val cmd = "kubectl delete pod web-1 --namespace prod --grace-period=0"
        val d = requestDetail(Request(id = "r", kind = "permission", summary = "Delete a pod", command = cmd))!!
        assertTrue(d.contains(cmd))
        assertTrue(d.startsWith("Delete a pod"))
        assertNull(requestDetail(Request(id = "q", kind = "question", summary = "Which?")))
    }

    @Test fun doneAlertShowsTheFirstLineOfTheReply() {
        val t = AlertTracker()
        t.update(listOf(AgentCard(id = "1", state = "working")))
        val u = t.update(listOf(AgentCard(id = "1", state = "done", lastMessage = "\nMoved the cache\nmore")))
        assertEquals("Moved the cache", u.alerts.single().text)
    }
}
