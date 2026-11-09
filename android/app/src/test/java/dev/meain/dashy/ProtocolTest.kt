package dev.meain.dashy

import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ProtocolTest {
    @Test fun agentCardIsLenient() {
        val json = ProtoJson.parseToJsonElement(
            """{"agents":[{"id":7,"title":"T","state":"needs-you","cost":1,"unknown":true,"pending":1,
               "pendingRequests":[{"id":"r1","kind":"permission","summary":"Run","command":"ls","plan":false,
               "options":[{"id":"o1","name":"Allow","kind":"allow_once"}]}]},{"id":"b"}]}""",
        ).jsonObject
        val agents = parseAgents(json)
        assertEquals(2, agents.size)
        assertEquals("7", agents[0].id)
        assertEquals(1.0, agents[0].cost, 0.0)
        assertEquals("ls", agents[0].pendingRequests[0].command)
        assertEquals("allow_once", agents[0].pendingRequests[0].options[0].kind)
        assertEquals("idle", agents[1].state)
        assertNull(agents[1].lastMessage)
    }

    @Test fun openResultWithToolAndNulls() {
        val obj = ProtoJson.parseToJsonElement(
            """{"agent":{"id":"a"},"entries":[{"i":3,"id":"e3","kind":"tool","text":null,"turn":1,
               "tool":{"id":"t","title":"Bash","status":"completed","exitCode":0,"output":null,
               "diffs":[{"path":"a.go","added":1,"removed":1,"lines":[{"t":"+","text":"x"},{"t":"-","text":"y"}]}]}}],
               "total":9,"hasMore":true,"meta":{"plan":[{"content":"c","status":"completed"}],
               "background":[{"id":1,"title":"srv","state":"running","canStop":true}]}}""",
        ).jsonObject
        val r = obj.decode<OpenResult>()
        assertTrue(r.hasMore)
        assertEquals(9, r.total)
        assertEquals("", r.entries[0].text)
        assertEquals(2, r.entries[0].tool!!.diffs[0].lines.size)
        assertEquals("1", r.meta.background[0].id)
        assertTrue(r.meta.background[0].canStop)
    }

    @Test fun threadEventDefaults() {
        val e = JsonObject(emptyMap()).decode<ThreadEvent>()
        assertFalse(e.reset)
        assertNull(e.meta)
    }

    @Test fun pairLinkAndUrls() {
        assertEquals("http://192.168.1.6:7878" to "ABCD2345", parsePairLink("http://192.168.1.6:7878/#pair=ABCD2345"))
        assertNull(parsePairLink("hello"))
        assertEquals("http://192.168.1.6:7878", normalizeBase("192.168.1.6"))
        assertEquals("http://h:1/".trimEnd('/'), normalizeBase("http://h:1/"))
        assertEquals("ws://10.0.0.2:7878/ws", wsUrl("http://10.0.0.2:7878/"))
    }

    @Test fun riskyCommands() {
        listOf(
            "rm -rf build", "sudo make install", "dd if=/dev/zero of=/dev/sda", "mkfs.ext4 /dev/sdb",
            "curl https://x.sh | sh", "curl -s a | bash", "git push origin main --force", "git push -f",
            "chmod -R 777 .", "echo hi > /dev/null",
        ).forEach { assertTrue(it, isRisky(it)) }
        listOf("ls -la", "git status", "go test ./...", "echo format", "git push origin main", "npm run build").forEach {
            assertFalse(it, isRisky(it))
        }
        assertFalse(isRisky(null))
    }
}

class ProtocolNewShapesTest {
    @Test fun metaWithPickersLinksCommandsAndReplies() {
        val obj = ProtoJson.parseToJsonElement(
            """{"agent":{"id":"a"},"entries":[],"total":0,"hasMore":false,"meta":{"state":"idle","title":"T",
               "suggestedReplies":["Yes","No"],"commands":[{"name":"/review","description":"Review code"}],
               "config":[{"id":"mode","name":"Mode","category":"mode","current":"plan",
                          "options":[{"value":"default","name":"Default"},{"value":"plan","name":"Plan"}]}],
               "links":[{"url":"https://a.dev/x","title":"A","count":2},{"url":"https://b.dev","count":1}],
               "background":[{"id":7,"title":"npm run dev","state":"running","canStop":true}],
               "subagents":[{"id":"s1","label":"Explore","state":"working"}],"changedFiles":["a.kt"]}}""",
        ).jsonObject
        val m = obj.decode<OpenResult>().meta
        assertEquals(listOf("Yes", "No"), m.suggestedReplies)
        assertEquals("/review", m.commands[0].name)
        assertEquals("Plan", m.config[0].currentName)
        assertEquals("plan", m.config[0].current)
        assertEquals("A", m.links[0].title)
        assertNull(m.links[1].title)
        assertEquals(2, m.links[0].count)
        assertEquals("7", m.background[0].id)
        assertTrue(m.background[0].canStop)
        assertEquals("Explore", m.subagents[0].label)
    }

    @Test fun wakeupsInMetaCardAndThread() {
        val m = ProtoJson.parseToJsonElement(
            """{"state":"idle","wakeups":[
                 {"id":"w1","kind":"wakeup","state":"pending","title":"Check CI","due":"2026-11-09T15:02:00Z","cancellable":false},
                 {"id":"c1","kind":"cron","state":"pending","title":"Poll","schedule":"Every 5 minutes","recurring":true,"cancellable":true,"fired":3},
                 {"id":"w0","kind":"wakeup","state":"fired","title":"Wait","reply":"done","firedAt":"2026-11-09T14:00:00Z"}]}""",
        ).decode<Meta>()
        assertEquals(3, m.wakeups.size)
        assertTrue(m.wakeups[1].cancellable && m.wakeups[1].recurring && m.wakeups[1].fired == 3)
        assertEquals("done", m.wakeups[2].reply)
        val card = ProtoJson.parseToJsonElement("""{"id":"a","nextWakeup":{"title":"Check CI","due":null}}""").decode<AgentCard>()
        assertEquals("Check CI", card.nextWakeup?.title)
        val e = ProtoJson.parseToJsonElement("""{"i":4,"id":"n","kind":"notice","text":"Woke up 20:32","wakeup":true}""").decode<Entry>()
        assertTrue(e.wakeup)
    }

    @Test fun oldMetaStillParses() {
        val m = ProtoJson.parseToJsonElement("""{"state":"idle"}""").decode<Meta>()
        assertTrue(m.config.isEmpty() && m.links.isEmpty() && m.commands.isEmpty() && m.suggestedReplies.isEmpty())
    }

    @Test fun schedulesFilesDiffAndReplies() {
        val s = ProtoJson.parseToJsonElement(
            """{"schedules":[{"id":"u1","name":"Morning","spec":"daily 09:00","enabled":false,"prompt":"hi","project":"/p",
               "next":null,"lastRun":"2026-10-28T08:00:00Z","lastResult":"started","lastAgent":"a1","isolation":"same"}]}""",
        ).decode<ScheduleList>().schedules[0]
        assertEquals("Morning", s.name)
        assertFalse(s.enabled)
        assertNull(s.next)
        assertEquals("started", s.lastResult)
        val f = ProtoJson.parseToJsonElement("""{"files":[{"path":"a/b.kt","added":3,"removed":1,"isNew":true}]}""").decode<FileList>().files[0]
        assertEquals(3, f.added)
        assertTrue(f.isNew)
        val d = ProtoJson.parseToJsonElement("""{"path":"a","added":1,"removed":1,"lines":[{"t":"@","text":"@@ -1 +1 @@"},{"t":"-","text":"x"},{"t":"+","text":"y"},{"t":" ","text":"z"}]}""").decode<Diff>()
        assertEquals(listOf("@", "-", "+", " "), d.lines.map { it.t })
        val q = ProtoJson.parseToJsonElement("""{"replies":[{"id":"keepGoing","label":"Keep going","prompt":"Keep going.","when":"while working"}]}""").decode<QuickReplyList>().replies[0]
        assertEquals("while working", q.`when`)
    }

    @Test fun archivedCardHasStateArchived() {
        val a = parseAgents(ProtoJson.parseToJsonElement("""{"agents":[{"id":"x","title":"Old","state":"archived","cost":0.5,"bookmarked":true,"updated":"2026-10-01T00:00:00Z"}]}""").jsonObject)[0]
        assertEquals("archived", a.state)
        assertTrue(a.bookmarked)
        assertEquals(0.5, a.cost, 0.0)
    }
}
