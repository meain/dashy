package dev.meain.dashy

import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

class ApiTest {
    private val server = MockWebServer()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val received = ConcurrentHashMap<String, JsonObject>()

    private val mac = object : WebSocketListener() {
        override fun onMessage(webSocket: WebSocket, text: String) {
            val o = ProtoJson.parseToJsonElement(text).jsonObject
            val id = o["id"]!!.jsonPrimitive.int
            val cmd = o["cmd"]!!.jsonPrimitive.content
            val args = o["args"] as? JsonObject ?: JsonObject(emptyMap())
            received[cmd] = args
            val result = when (cmd) {
                "hello" -> """{"protocol":1,"host":"Mac","device":{"id":"d","name":"n"}}"""
                "agents" -> if (args["archived"]?.jsonPrimitive?.boolean == true)
                    """{"agents":[{"id":"z","title":"Old","state":"archived","cost":1.25,"bookmarked":true}]}""" else """{"agents":[]}"""
                "schedules" -> """{"schedules":[{"id":"s","name":"Morning","spec":"daily 09:00","enabled":true,"next":"2026-10-29T09:00:00Z"}]}"""
                "files" -> """{"files":[{"path":"a.kt","added":2,"removed":1,"isNew":false}]}"""
                "diff" -> """{"path":"a.kt","added":1,"removed":0,"lines":[{"t":"@","text":"@@"},{"t":"+","text":"x"}]}"""
                "set" -> """{"agent":{"id":"a1","title":"T","mode":"plan"}}"""
                "quick-replies" -> """{"replies":[{"id":"commit","label":"Commit","prompt":"Commit it.","when":"when finished or idle"}]}"""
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

    @Test fun newCommandsSendTheDocumentedArgs() = runBlocking {
        val c = connected()
        withTimeout(10_000) {
            c.state.first { it is ConnectionState.Connected }

            val archived = c.archivedAgents()
            assertTrue(args("agents")["archived"]!!.jsonPrimitive.boolean)
            assertEquals("archived", archived[0].state)
            assertEquals(1.25, archived[0].cost, 0.0)

            val sched = c.schedules()
            assertEquals("Morning", sched[0].name)
            assertEquals("2026-10-29T09:00:00Z", sched[0].next)

            c.scheduleAction("Morning", "pause")
            assertEquals("Morning", args("schedule")["name"]!!.jsonPrimitive.content)
            assertEquals("pause", args("schedule")["action"]!!.jsonPrimitive.content)
            c.scheduleAction("Morning", "run")
            assertEquals("run", args("schedule")["action"]!!.jsonPrimitive.content)

            val files = c.files("a1")
            assertEquals("a1", args("files")["agent"]!!.jsonPrimitive.content)
            assertEquals(2, files[0].added)

            val d = c.diff("a1", "a.kt")
            assertEquals("a.kt", args("diff")["path"]!!.jsonPrimitive.content)
            assertEquals("+", d.lines[1].t)

            c.stopProcess("a1", "42")
            assertEquals("42", args("stop-process")["id"]!!.jsonPrimitive.content)
            assertEquals("a1", args("stop-process")["agent"]!!.jsonPrimitive.content)

            val card = c.setOption("a1", "mode", "plan")
            assertEquals("mode", args("set")["option"]!!.jsonPrimitive.content)
            assertEquals("plan", args("set")["value"]!!.jsonPrimitive.content)
            assertEquals("plan", card?.mode)

            val q = c.quickReplies()
            assertEquals("Commit it.", q[0].prompt)
            assertEquals("when finished or idle", q[0].`when`)
        }
    }
}
