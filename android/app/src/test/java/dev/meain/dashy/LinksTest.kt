package dev.meain.dashy

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class LinksTest {
    private val node = "a".repeat(64)

    @Test fun pairLinksFillThePairingForm() {
        val l = parseDashyLink("dashy://pair?node=$node&code=ABCD2345&lan=http://192.168.1.6:7878&name=Mac&debug=1") as DashyLink.Pair
        assertEquals("ABCD2345", l.target.code)
        assertEquals(node, l.target.node)
        assertEquals("http://192.168.1.6:7878", l.target.lan)
        assertTrue(l.target.debug)
        assertTrue(parseDashyLink("dashy://pair?code=X") is DashyLink.Refused)
    }

    @Test fun sendKeepsAwkwardText() {
        val l = parseDashyLink("dashy://send?agent=Fix%20login&text=a%20%26%20b%2Bc%0Anext") as DashyLink.Send
        assertEquals("Fix login", l.agent)
        assertEquals("a & b+c\nnext", l.text)
        assertTrue(parseDashyLink("dashy://send?agent=x") is DashyLink.Refused)
        assertTrue(parseDashyLink("dashy://send?agent=x&text=" + "y".repeat(8001)) is DashyLink.Refused)
    }

    @Test fun openWithOptionalTab() {
        assertEquals(DashyLink.Open("ab12", "files"), parseDashyLink("dashy://open?agent=ab12&tab=files"))
        assertEquals(DashyLink.Open("ab12", null), parseDashyLink("dashy-debug://open?agent=ab12"))
        assertTrue(parseDashyLink("dashy://open?agent=ab12&tab=terminal") is DashyLink.Refused)
    }

    @Test fun otherLinks() {
        assertTrue(parseDashyLink("dashy://new?prompt=hi") is DashyLink.Refused)
        assertTrue(parseDashyLink("dashy://delete?agent=x") is DashyLink.Refused)
        assertNull(parseDashyLink("https://example.com"))
    }

    @Test fun agentMatchingFollowsTheMac() {
        val a = AgentCard(id = "ab12cd34-0000", title = "Fix login test")
        val b = AgentCard(id = "ff00aa11-0000", title = "Refactor store")
        val c = AgentCard(id = "99887766-0000", title = "Refactor docs")
        val all = listOf(a, b, c)
        assertEquals(a, matchAgent("ab12cd34-0000", all).getOrNull())
        assertEquals(b, matchAgent("ff00", all).getOrNull())
        assertEquals(a, matchAgent("fix login test", all).getOrNull())
        assertEquals(c, matchAgent("docs", all).getOrNull())
        assertTrue(matchAgent("refactor", all).isFailure)
        assertTrue(matchAgent("nothing", all).isFailure)
        // Under 4 characters an id prefix doesn't count; "ab1" is no title either.
        assertTrue(matchAgent("ab1", all).isFailure)
    }

    @Test fun projectGuessFromAGitHubLink() {
        val ps = listOf(Project("/Users/me/dev/org/dashy", "dashy"), Project("/Users/me/dev/org/web-app", "Web"))
        assertEquals("dashy", guessProject("look at https://github.com/meain/dashy/pull/812 please", ps)?.name)
        assertEquals("Web", guessProject("github.com/org/web-app.git", ps)?.name)
        assertNull(guessProject("https://github.com/org/other/issues/1", ps))
        assertNull(guessProject(null, ps))
    }
}
