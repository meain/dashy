package dev.meain.dashy

import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import dev.meain.dashy.ui.versionNote

/** Argument building, parsing of the newer reply shapes, and the new commands against a mock Mac. */
class ApiManageTest {
    private val server = MockWebServer()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val received = ConcurrentHashMap<String, JsonObject>()

    private val mac = object : WebSocketListener() {
        override fun onMessage(webSocket: WebSocket, text: String) {
            val o = ProtoJson.parseToJsonElement(text).jsonObject
            val id = o["id"]!!.jsonPrimitive.int
            val cmd = o["cmd"]!!.jsonPrimitive.content
            received[cmd] = o["args"] as? JsonObject ?: JsonObject(emptyMap())
            if (cmd == "fs.write" && received[cmd]!!["etag"]?.jsonPrimitive?.content == "stale") {
                webSocket.send("""{"id":$id,"ok":false,"error":"The file changed on the Mac since you opened it. Reload it first."}""")
                return
            }
            val result = when (cmd) {
                "hello" -> """{"protocol":1,"host":"Mac","device":{"id":"d","name":"n"}}"""
                "review.repos" -> """{"repos":[{"root":"/r","name":"r","kind":"jj","commits":[
                    {"id":"c1","commitId":"abc","shortId":"ab","subject":"One","author":"me","date":"2026-10-28T10:00:00Z","isWorkingCopy":false,"state":"partial","files":3,"done":1},
                    {"id":"@","commitId":"def","shortId":"de","subject":"","author":"me","date":"2026-10-28T11:00:00Z","isWorkingCopy":true,"state":"new"}]}]}"""
                "review.commit" -> """{"commit":"c1","body":"why","files":[{"path":"a.kt","status":"M","added":2,"removed":1,"isBinary":false,"reviewed":true},{"path":"b.png","status":"A","added":0,"removed":0,"isBinary":true,"reviewed":false}]}"""
                "review.diff" -> """{"path":"a.kt","status":"M","added":1,"removed":1,"isBinary":false,"reviewed":false,"truncated":true,"lines":[{"t":"@","text":"@@ -1 +1 @@"},{"t":"-","old":1,"text":"a"},{"t":"+","new":1,"text":"b"}]}"""
                "review.comments" -> """{"comments":[{"id":"u1","state":"sent","hint":"x","body":"fix","createdAt":"2026-10-28T10:00:00Z",
                    "anchor":{"repo":"/r","path":"a.kt","start":1,"end":2,"oldSide":true,"change":"c1","commitId":"abc","subject":"One","quoted":["a","b"]},
                    "replies":[{"id":"r1","author":"Claude","text":"done","date":"2026-10-28T10:05:00Z"}]}]}"""
                "review.comment" -> """{"comment":{"id":"u2","state":"draft","body":"hm","anchor":{"path":"a.kt","start":1,"end":1,"quoted":[]},"replies":[]}}"""
                "review.send" -> """{"sent":2}"""
                "fs.list" -> """{"repo":"/r","files":["a.kt","src/b.kt"],"truncated":false}"""
                "fs.read" -> """{"path":"a.kt","size":4,"binary":false,"text":"hi\n","etag":"e1"}"""
                "fs.write" -> """{"etag":"e2"}"""
                "options" -> """{"modes":[{"value":"default","name":"Manual"},{"value":"plan","name":"Plan"}],"models":[{"value":"opus","name":"Opus"}],
                    "efforts":[{"value":"high","name":"high"}],"isolations":[{"value":"sameDirectory","name":"Same directory"}],
                    "defaults":{"mode":"acceptEdits","model":"default","effort":"default","isolation":"sameDirectory"}}"""
                "past-chats" -> """{"chats":[{"sessionId":"s1","title":"Old chat","updated":"2026-10-01T00:00:00Z"}]}"""
                "start" -> """{"agent":{"id":"n1","title":"New","state":"planned"}}"""
                "rewind" -> """{"text":"the user text"}"""
                "versions", "switch", "branch" -> """{"id":"a1","versions":[
                    {"id":"v1","label":"Original","kind":"original","depth":0,"current":false,"turns":4,"activity":"needs you","detail":"Run rm"},
                    {"id":"v2","label":"Rewound","kind":"rewind","depth":1,"current":true,"turns":2},
                    {"id":"v3","label":"Old","kind":"fork","depth":1,"current":false,"gone":true}]}"""
                "fork" -> """{"agent":{"id":"c2","title":"X (fork)","state":"idle"}}"""
                "schedule.runs" -> """[{"id":"x","title":"Morning · Oct 28","state":"done","started":"2026-10-28T09:00:00Z","cost":0.5,"archived":false}]"""
                "schedule.add", "schedule.edit" -> """{"id":"s","name":"N"}"""
                else -> "{}"
            }
            webSocket.send("""{"id":$id,"ok":true,"result":$result}""")
        }
        override fun onClosing(webSocket: WebSocket, code: Int, reason: String) { webSocket.close(1000, null) }
        override fun onOpen(webSocket: WebSocket, response: Response) {}
    }

    @Before fun setUp() { server.start() }
    @After fun tearDown() { scope.cancel(); server.shutdown() }

    private fun connected(): RemoteClient {
        server.enqueue(MockResponse().withWebSocketUpgrade(mac))
        val creds = MemCreds().apply { host = "http://${server.hostName}:${server.port}"; token = "tok" }
        return RemoteClient(scope, creds).also { it.start() }
    }

    private fun args(cmd: String) = received[cmd]!!
    private fun str(cmd: String, key: String) = args(cmd)[key]!!.jsonPrimitive.content

    @Test fun reviewCommandsSendAndParse() = runBlocking {
        val c = connected()
        withTimeout(10_000) {
            c.state.first { it is ConnectionState.Connected }

            val repos = c.reviewRepos("a1")
            assertEquals("a1", str("review.repos", "agent"))
            assertEquals("jj", repos[0].kind)
            assertEquals(2, repos[0].commits.size)
            assertEquals("partial", repos[0].commits[0].state)
            assertEquals(3, repos[0].commits[0].files)
            assertEquals(1, repos[0].commits[0].done)
            assertTrue(repos[0].commits[1].isWorkingCopy)
            assertNull(repos[0].commits[1].files)

            val files = c.reviewCommit("a1", "/r", "c1")
            assertEquals("/r", str("review.commit", "repo"))
            assertEquals("c1", str("review.commit", "commit"))
            assertEquals("why", files.body)
            assertTrue(files.files[0].reviewed)
            assertTrue(files.files[1].isBinary)

            val d = c.reviewDiff("a1", "/r", "c1", "a.kt")
            assertEquals("a.kt", str("review.diff", "path"))
            assertTrue(d.truncated)
            assertEquals(1, d.lines[1].old)
            assertNull(d.lines[1].new)
            assertEquals(1, d.lines[2].new)

            c.reviewMark("a1", "/r", "c1", "a.kt", true)
            assertEquals("a.kt", str("review.mark", "path"))
            assertTrue(args("review.mark")["reviewed"]!!.jsonPrimitive.boolean)
            c.reviewMark("a1", "/r", "c1", null, false)
            assertFalse(args("review.mark").containsKey("path"))
            assertFalse(args("review.mark")["reviewed"]!!.jsonPrimitive.boolean)

            val comments = c.reviewComments("a1")
            val cm = comments[0]
            assertEquals("sent", cm.state)
            assertTrue(cm.anchor.oldSide)
            assertEquals("c1", cm.anchor.change)
            assertEquals(listOf("a", "b"), cm.anchor.quoted)
            assertEquals("Claude", cm.replies[0].author)

            val added = c.reviewComment("a1", "/r", "c1", "a.kt", 3, 5, true, listOf("x", "y"), "why?")
            assertEquals("u2", added?.id)
            val a = args("review.comment")
            assertEquals("c1", a["commit"]!!.jsonPrimitive.content)
            assertEquals(3, a["start"]!!.jsonPrimitive.int)
            assertEquals(5, a["end"]!!.jsonPrimitive.int)
            assertTrue(a["oldSide"]!!.jsonPrimitive.boolean)
            assertEquals(listOf("x", "y"), a["quoted"]!!.jsonArray.map { it.jsonPrimitive.content })
            assertEquals("why?", a["body"]!!.jsonPrimitive.content)

            c.reviewComment("a1", "/r", null, "a.kt", 1, 1, false, emptyList(), "wc")
            assertFalse(args("review.comment").containsKey("commit"))

            c.reviewCommentEdit("u1", reply = "ok")
            assertEquals("ok", str("review.comment.edit", "reply"))
            assertFalse(args("review.comment.edit").containsKey("body"))
            c.reviewCommentEdit("u1", resolved = true)
            assertTrue(args("review.comment.edit")["resolved"]!!.jsonPrimitive.boolean)
            c.reviewCommentDelete("u1")
            assertEquals("u1", str("review.comment.delete", "id"))

            assertEquals(2, c.reviewSend("a1"))
            assertFalse(args("review.send").containsKey("ids"))
            c.reviewSend("a1", listOf("u2"))
            assertEquals(listOf("u2"), args("review.send")["ids"]!!.jsonArray.map { it.jsonPrimitive.content })
        }
    }

    @Test fun filesCommands() = runBlocking {
        val c = connected()
        withTimeout(10_000) {
            c.state.first { it is ConnectionState.Connected }
            val l = c.fsList("a1")
            assertFalse(args("fs.list").containsKey("repo"))
            assertEquals(listOf("a.kt", "src/b.kt"), l.files)
            c.fsList("a1", "/r")
            assertEquals("/r", str("fs.list", "repo"))

            val f = c.fsRead("a1", "/r", "a.kt")
            assertEquals("hi\n", f.text)
            assertEquals("e1", f.etag)
            assertEquals("a.kt", str("fs.read", "path"))

            assertEquals("e2", c.fsWrite("a1", "/r", "a.kt", "new", "e1"))
            assertEquals("new", str("fs.write", "text"))
            assertEquals("e1", str("fs.write", "etag"))

            val err = runCatching { c.fsWrite("a1", null, "a.kt", "x", "stale") }.exceptionOrNull()
            assertTrue(err is RemoteException)
            assertTrue("changed on the Mac" in err!!.message!!)
        }
    }

    @Test fun manageCommands() = runBlocking {
        val c = connected()
        withTimeout(10_000) {
            c.state.first { it is ConnectionState.Connected }
            val o = c.startOptions()
            assertEquals("plan", o.modes[1].value)
            assertEquals("acceptEdits", o.defaults.mode)
            assertEquals("sameDirectory", o.defaults.isolation)

            assertEquals("Old chat", c.pastChats("/p")[0].title)
            assertEquals("/p", str("past-chats", "project"))

            val card = c.startAgent(StartParams("/p", "go", planOnly = true, mode = "plan", resume = "s1", title = " T "))
            assertEquals("planned", card?.state)
            val s = args("start")
            assertTrue(s["planOnly"]!!.jsonPrimitive.boolean)
            assertEquals("s1", s["resume"]!!.jsonPrimitive.content)
            assertEquals("T", s["title"]!!.jsonPrimitive.content)
            assertFalse(s.containsKey("plan"))
            assertFalse(s.containsKey("model"))

            c.begin("a1", "plan")
            assertEquals("plan", str("begin", "mode"))
            c.begin("a1")
            assertFalse(args("begin").containsKey("mode"))
            c.rename("a1", "New name")
            assertEquals("New name", str("rename", "title"))
            c.tag("a1", "urgent")
            assertEquals("urgent", str("tag", "tag"))
            c.unarchive("z")
            assertEquals("z", str("unarchive", "id"))
            c.deleteArchived("z")
            assertEquals("z", str("delete", "id"))

            assertEquals("the user text", c.rewind("a1", "e7"))
            assertEquals("e7", str("rewind", "entry"))
            c.summarize("a1", "e8")
            assertEquals("e8", str("summarize", "entry"))
        }
    }

    @Test fun scheduleCommands() = runBlocking {
        val c = connected()
        withTimeout(10_000) {
            c.state.first { it is ConnectionState.Connected }
            val d = ScheduleDraft(name = " Morning ", prompt = "do it", `when` = "weekdays 09:00", project = "/p", isolation = "jjWorkspace", model = "opus", catchUp = true)
            c.scheduleAdd(d)
            val add = args("schedule.add")
            assertEquals("Morning", add["name"]!!.jsonPrimitive.content)
            assertEquals("jj", add["isolation"]!!.jsonPrimitive.content)
            assertEquals("opus", add["model"]!!.jsonPrimitive.content)
            assertFalse(add.containsKey("mode"))
            assertTrue(add["catchUp"]!!.jsonPrimitive.boolean)

            c.scheduleEdit("Morning", d.copy(name = "Evening"))
            assertEquals("Morning", str("schedule.edit", "name"))
            assertEquals("Evening", str("schedule.edit", "newName"))
            assertEquals("default", str("schedule.edit", "mode"))

            c.scheduleRemove("Morning")
            assertEquals("Morning", str("schedule.rm", "name"))

            val runs = c.scheduleRuns("Morning")
            assertEquals("Morning", str("schedule.runs", "name"))
            assertEquals(1, runs.size)
            assertEquals("done", runs[0].state)
            assertEquals(0.5, runs[0].cost, 0.0)
        }
    }

    // Pure pieces

    @Test fun startArgsOmitBlankAndDefaultsStayOut() {
        val a = startArgs(StartParams("/p", "hi", model = "", mode = null, title = "  "))
        assertEquals(setOf("project", "prompt"), a.keys)
        val b = startArgs(StartParams("/p", "hi", plan = true, isolation = "gitWorktree", effort = "high"))
        assertTrue(b["plan"]!!.jsonPrimitive.boolean)
        assertEquals("gitWorktree", b["isolation"]!!.jsonPrimitive.content)
        assertEquals("high", b["effort"]!!.jsonPrimitive.content)
    }

    @Test fun editArgsOnlyRenameWhenChanged() {
        val d = ScheduleDraft(name = "Same", prompt = "p", `when` = "hourly", project = "/p")
        val e = scheduleEditArgs("Same", d, "/p")
        assertFalse(e.containsKey("newName"))
        assertFalse(e.containsKey("project"))
        assertEquals("/q", scheduleEditArgs("Same", d.copy(project = "/q"), "/p")["project"]!!.jsonPrimitive.content)
        assertEquals("default", e["model"]!!.jsonPrimitive.content)
        assertEquals("same", e["isolation"]!!.jsonPrimitive.content)
        assertFalse(e["catchUp"]!!.jsonPrimitive.boolean)
    }

    @Test fun scheduleIsolationMapsRawValues() {
        assertEquals("same", scheduleIsolation("sameDirectory"))
        assertEquals("jj", scheduleIsolation("jjWorkspace"))
        assertEquals("git", scheduleIsolation("gitWorktree"))
        assertEquals("git", scheduleIsolation("git"))
        assertEquals("same", scheduleIsolation(""))
    }

    @Test fun draftOfReadsAScheduleBack() {
        val s = ProtoJson.parseToJsonElement(
            """{"id":"1","name":"N","spec":"every 30m","enabled":true,"prompt":"p","project":"/p","isolation":"gitWorktree","catchUp":true,"model":"opus"}""",
        ).decode<Schedule>()
        val d = draftOf(s)
        assertEquals("every 30m", d.`when`)
        assertEquals("git", d.isolation)
        assertEquals("opus", d.model)
        assertEquals("default", d.mode)
        assertTrue(d.catchUp)
    }

    @Test fun whenSpecsAreChecked() {
        listOf("hourly", "daily 09:00", "weekdays 9:30", "every 30m", "every 2h", "0 9 * * 1-5", "*/15 * * * *", "0,30 8-18 * * *").forEach { assertTrue(it, validWhen(it)) }
        listOf("", "daily", "daily 25:00", "every m", "every 30", "0 9 * *", "sometimes", "weekdays 09:99").forEach { assertFalse(it, validWhen(it)) }
    }

    @Test fun scheduleProblemsComeInOrder() {
        val ok = ScheduleDraft(name = "n", prompt = "p", project = "/p")
        assertNull(scheduleProblem(ok))
        assertEquals("Give it a name", scheduleProblem(ok.copy(name = " ")))
        assertEquals("Write a prompt", scheduleProblem(ok.copy(prompt = "")))
        assertEquals("Pick a project", scheduleProblem(ok.copy(project = "")))
        assertTrue(scheduleProblem(ok.copy(`when` = "nope"))!!.startsWith("Use hourly"))
    }

    @Test fun planedStateAndNewScheduleFieldsParse() {
        val card = ProtoJson.parseToJsonElement("""{"agents":[{"id":"p","title":"Later","state":"planned","lastMessage":"do x"}]}""").jsonObject
        assertEquals("planned", parseAgents(card)[0].state)
        val arr = ProtoJson.parseToJsonElement("""{"comments":[{"id":5,"state":"draft","anchor":{"path":"a","start":1,"end":1},"replies":[{"id":7,"text":"t"}]}]}""")
            .decode<CommentList>()
        assertEquals("5", arr.comments[0].id)
        assertEquals("7", arr.comments[0].replies[0].id)
        assertEquals(emptyList<String>(), arr.comments[0].anchor.quoted)
        assertTrue(JsonArray(emptyList()).isEmpty())
    }

    @Test fun versionCommandsSendAndParse() = runBlocking {
        val c = connected()
        withTimeout(10_000) {
            c.state.first { it is ConnectionState.Connected }

            val vs = c.versions("a1")
            assertEquals("a1", str("versions", "agent"))
            assertEquals(3, vs.size)
            assertEquals("needs you", vs[0].activity)
            assertEquals("Run rm", vs[0].detail)
            assertTrue(vs[1].current)
            assertEquals(1, vs[1].depth)
            assertTrue(vs[2].gone)
            assertNull(vs[1].activity)

            c.switchVersion("a1", "v1")
            assertEquals("v1", str("switch", "version"))
            c.branch("a1")
            assertEquals("a1", str("branch", "agent"))

            c.forkVersion("a1", "e5")
            assertEquals("fork", str("rewind", "kind"))
            assertEquals("e5", str("rewind", "entry"))

            assertEquals("c2", c.forkCard("a1", "e5")!!.id)
            assertEquals("e5", str("fork", "entry"))
            c.forkCard("a1")
            assertFalse(args("fork").containsKey("entry"))
        }
    }

    @Test fun versionRowsSayWhatEachIsDoing() {
        assertEquals("showing · 2 turns", versionNote(VersionItem(current = true, turns = 2)))
        assertEquals("needs you · 4 turns", versionNote(VersionItem(activity = "needs you", turns = 4)))
        assertEquals("working", versionNote(VersionItem(activity = "working")))
        assertEquals("3 turns", versionNote(VersionItem(turns = 3)))
        assertEquals("not available", versionNote(VersionItem(gone = true, turns = 3)))
    }

    @Test fun metaReadsVersionFields() {
        val m = ProtoJson.decodeFromString<Meta>("""{"versionCount":3,"versionsActivity":"working"}""")
        assertEquals(3, m.versionCount)
        assertEquals("working", m.versionsActivity)
        assertEquals(0, ProtoJson.decodeFromString<Meta>("{}").versionCount)
    }
}
