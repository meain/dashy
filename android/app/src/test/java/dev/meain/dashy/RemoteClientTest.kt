package dev.meain.dashy

import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

class MemCreds : Credentials {
    override var host: String? = null
    override var token: String? = null
    override var deviceName: String = "test phone"
}

class RemoteClientTest {
    private val server = MockWebServer()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val received = ConcurrentHashMap<String, JsonObject>()

    /** Mock Mac: pair, hello, agents, and an echo that answers out of order. */
    private val macListener = object : WebSocketListener() {
        private var held: Pair<Int, Int>? = null
        override fun onMessage(webSocket: WebSocket, text: String) {
            val o = ProtoJson.parseToJsonElement(text).jsonObject
            val id = o["id"]!!.jsonPrimitive.int
            val cmd = o["cmd"]!!.jsonPrimitive.content
            val args = o["args"] as? JsonObject ?: JsonObject(emptyMap())
            received[cmd] = args
            fun ok(id: Int, result: String) = webSocket.send("""{"id":$id,"ok":true,"result":$result}""")
            when (cmd) {
                "pair" -> if (args["code"]?.jsonPrimitive?.content == "ABCD2345") {
                    ok(id, """{"token":"tok123","deviceId":"d1","host":"MacBook"}""")
                } else webSocket.send("""{"id":$id,"ok":false,"error":"bad code"}""")
                "hello" -> if (args["token"]?.jsonPrimitive?.content == "tok123") {
                    ok(id, """{"protocol":1,"host":"MacBook","device":{"id":"d1","name":"x"}}""")
                    webSocket.send("""{"event":"agents","data":{"agents":[{"id":"a1","title":"One"}]}}""")
                } else if (args["token"]?.jsonPrimitive?.content == "oldproto") {
                    webSocket.send("""{"id":$id,"ok":false,"error":"Unsupported protocol"}""")
                } else webSocket.send("""{"id":$id,"ok":false,"error":"Not paired"}""")
                "agents" -> ok(id, """{"agents":[{"id":"a1","title":"One"}]}""")
                "echo" -> {
                    val n = args["n"]!!.jsonPrimitive.int
                    val h = held
                    if (h == null) held = id to n
                    else {
                        ok(id, """{"n":$n}""")
                        ok(h.first, """{"n":${h.second}}""")
                        held = null
                    }
                }
                else -> webSocket.send("""{"id":$id,"ok":false,"error":"nope"}""")
            }
        }
        override fun onClosing(webSocket: WebSocket, code: Int, reason: String) { webSocket.close(1000, null) }
        override fun onOpen(webSocket: WebSocket, response: Response) {}
    }

    @Before fun setUp() { server.start() }
    @After fun tearDown() { scope.cancel(); server.shutdown() }

    private fun enqueueSockets(n: Int) = repeat(n) { server.enqueue(MockResponse().withWebSocketUpgrade(macListener)) }
    private fun base() = "http://${server.hostName}:${server.port}"

    @Test fun pairThenHelloThenCorrelatedCalls() = runBlocking {
        enqueueSockets(2)
        val creds = MemCreds()
        val client = RemoteClient(scope, creds)
        assertEquals(ConnectionState.Unpaired, client.state.value)
        withTimeout(10_000) {
            val evJob = async(start = kotlinx.coroutines.CoroutineStart.UNDISPATCHED) { client.events.first { it.name == "agents" } }
            client.pair(base(), "abcd2345", "my phone")
            assertEquals("tok123", creds.token)
            assertEquals("ABCD2345", received["pair"]!!["code"]!!.jsonPrimitive.content)
            assertEquals("my phone", received["pair"]!!["name"]!!.jsonPrimitive.content)
            client.state.first { it is ConnectionState.Connected }
            val ev = evJob.await()
            assertEquals("a1", parseAgents(ev.data)[0].id)
            assertEquals("MacBook", client.hostName.value)

            val agents = parseAgents(client.call("agents"))
            assertEquals("One", agents[0].title)

            val replies = listOf(1, 2).map { n ->
                async { client.call("echo", buildJsonObject { put("n", n) })["n"]!!.jsonPrimitive.int }
            }.awaitAll()
            assertEquals(listOf(1, 2), replies)

            val err = runCatching { client.call("bogus") }.exceptionOrNull()
            assertTrue(err is RemoteException)
            assertEquals("nope", err!!.message)
        }
    }

    @Test fun badPairCodeIsReportedAndStaysUnpaired() = runBlocking {
        enqueueSockets(1)
        val creds = MemCreds()
        val client = RemoteClient(scope, creds)
        val err = runCatching { withTimeout(10_000) { client.pair(base(), "WRONG", "p") } }.exceptionOrNull()
        assertEquals("bad code", err?.message)
        assertNull(creds.token)
        assertEquals(ConnectionState.Unpaired, client.state.value)
    }

    @Test fun rejectedTokenUnpairs() = runBlocking {
        enqueueSockets(1)
        val creds = MemCreds().apply { host = base(); token = "stale" }
        val client = RemoteClient(scope, creds)
        client.start()
        withTimeout(10_000) { client.state.first { it is ConnectionState.Unpaired } }
        assertNull(creds.token)
    }

    @Test fun otherHelloErrorKeepsTheToken() = runBlocking {
        enqueueSockets(3)
        val creds = MemCreds().apply { host = base(); token = "oldproto" }
        val client = RemoteClient(scope, creds, backoffMs = listOf(50))
        client.start()
        withTimeout(10_000) { client.state.first { it is ConnectionState.Reconnecting } }
        assertEquals("oldproto", creds.token)
        assertTrue(client.state.value !is ConnectionState.Unpaired)
        client.stop()
    }

    @Test fun reconnectsAfterServerDrop() = runBlocking {
        enqueueSockets(2)
        val creds = MemCreds().apply { host = base(); token = "tok123" }
        val client = RemoteClient(scope, creds, backoffMs = listOf(50))
        client.start()
        withTimeout(10_000) {
            client.state.first { it is ConnectionState.Connected }
            client.onNetworkChanged()
            client.state.first { it is ConnectionState.Reconnecting }
            client.state.first { it is ConnectionState.Connected }
            assertEquals("One", parseAgents(client.call("agents"))[0].title)
        }
    }
}
