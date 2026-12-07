package dev.meain.dashy

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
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
import org.junit.Test

private const val NODE = "cc0cffb227f28b6c620bf2d7a769295966b6a8ad7add1454ff59d4ba53dfa1d7"

class IrohCreds : Credentials {
    override var host: String? = null
    override var token: String? = null
    override var deviceName: String = "phone"
    override var node: String? = null
    override var lastRoute: String? = null
}

class IrohTest {
    @Test fun parsesIrohPairLink() {
        val t = parsePairTarget("dashy://pair?node=$NODE&code=ABCD2345&lan=http%3A%2F%2F192.168.1.9%3A7879&name=My%20Mac")!!
        assertEquals(NODE, t.node)
        assertEquals("ABCD2345", t.code)
        assertEquals("http://192.168.1.9:7879", t.lan)
        assertEquals("My Mac", t.name)
    }

    @Test fun debugFlagInLink() {
        assertEquals(true, parsePairTarget("dashy://pair?node=$NODE&code=ABCD2345&debug=1")!!.debug)
        assertEquals(false, parsePairTarget("dashy://pair?node=$NODE&code=ABCD2345")!!.debug)
    }

    @Test fun parsesLanOnlyAndOldLinks() {
        val t = parsePairTarget("http://192.168.1.6:7878/#pair=ABCD2345")!!
        assertEquals("http://192.168.1.6:7878", t.lan)
        assertNull(t.node)
        assertEquals("ABCD2345", t.code)
        // lan given as a plain query value too
        val u = parsePairTarget("dashy://pair?code=XYZ&lan=http://h:1")!!
        assertEquals("http://h:1", u.lan)
    }

    @Test fun rejectsBrokenLinks() {
        assertNull(parsePairTarget("hello"))
        assertNull(parsePairTarget("dashy://pair?code=ABC"))
        assertNull(parsePairTarget("dashy://pair?node=nothex&code=ABC"))
        assertNull(parsePairTarget("dashy://pair?node=$NODE"))
    }

    @Test fun nodeIdsAreSixtyFourHex() {
        assertTrue(isNodeId(NODE))
        assertTrue(isNodeId(NODE.uppercase()))
        assertFalse(isNodeId(NODE.dropLast(1)))
        assertFalse(isNodeId(null))
    }

    @Test fun readsTheTunnelPort() {
        assertEquals(41234, parseReadyPort("""{"event":"ready","port":41234}"""))
        assertNull(parseReadyPort("""{"event":"connected"}"""))
        assertNull(parseReadyPort("not json"))
    }
}

/** The client prefers the LAN, falls back to iroh through the tunnel, and remembers what worked. */
class IrohRouteTest {
    private val server = MockWebServer()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private val mac = object : WebSocketListener() {
        override fun onMessage(webSocket: WebSocket, text: String) {
            val id = Regex(""""id":(\d+)""").find(text)!!.groupValues[1]
            when {
                text.contains("\"pair\"") -> webSocket.send("""{"id":$id,"ok":true,"result":{"token":"tok","deviceId":"d","host":"MacBook"}}""")
                text.contains("\"hello\"") -> webSocket.send("""{"id":$id,"ok":true,"result":{"protocol":1,"host":"MacBook"}}""")
                else -> webSocket.send("""{"id":$id,"ok":true,"result":{}}""")
            }
        }
        override fun onClosing(webSocket: WebSocket, code: Int, reason: String) { webSocket.close(1000, null) }
        override fun onOpen(webSocket: WebSocket, response: Response) {}
    }

    private class FakeTunnel(val port: Int?) : IrohTunnel {
        var asked = 0
        override suspend fun ensure(node: String): Int? { asked++; return port }
        override fun stop() {}
    }

    @After fun tearDown() { scope.cancel(); server.shutdown() }

    @Test fun pairsOverIrohWhenTheLanAddressIsDead() = runBlocking {
        server.start()
        server.enqueue(MockResponse().withWebSocketUpgrade(mac))
        server.enqueue(MockResponse().withWebSocketUpgrade(mac))
        val tunnel = FakeTunnel(server.port)
        val creds = IrohCreds()
        val client = RemoteClient(scope, creds, tunnel = tunnel, lanTimeoutMs = 300)
        withTimeout(15_000) {
            client.pair("http://127.0.0.1:1", "abcd2345", "phone", NODE)
            assertEquals("tok", creds.token)
            assertEquals(NODE, creds.node)
            client.state.first { it is ConnectionState.Connected }
            assertEquals("iroh", client.route.value)
        }
        assertTrue(tunnel.asked >= 1)
    }

    @Test fun irohOnlyPairingHasNoLanAddress() = runBlocking {
        server.start()
        server.enqueue(MockResponse().withWebSocketUpgrade(mac))
        server.enqueue(MockResponse().withWebSocketUpgrade(mac))
        val creds = IrohCreds()
        val client = RemoteClient(scope, creds, tunnel = FakeTunnel(server.port), lanTimeoutMs = 300)
        withTimeout(15_000) {
            client.pair(null, "abcd2345", "phone", NODE)
            client.state.first { it is ConnectionState.Connected }
        }
        assertNull(creds.host)
        assertEquals(NODE, creds.node)
    }

    @Test fun lanWinsWhenItWorks() = runBlocking {
        server.start()
        server.enqueue(MockResponse().withWebSocketUpgrade(mac))
        server.enqueue(MockResponse().withWebSocketUpgrade(mac))
        val tunnel = FakeTunnel(null)
        val creds = IrohCreds()
        val client = RemoteClient(scope, creds, tunnel = tunnel, lanTimeoutMs = 2000)
        withTimeout(15_000) {
            client.pair("http://${server.hostName}:${server.port}", "abcd2345", "phone", NODE)
            client.state.first { it is ConnectionState.Connected }
            assertEquals("lan", client.route.value)
        }
        assertEquals(0, tunnel.asked)
    }

    @Test fun aHungLanAddressDoesNotDelayIroh() = runBlocking {
        server.start()
        server.enqueue(MockResponse().withWebSocketUpgrade(mac))
        server.enqueue(MockResponse().withWebSocketUpgrade(mac))
        // Accepts the connection and never answers: the LAN attempt hangs until its timeout.
        val hung = java.net.ServerSocket(0)
        try {
            val creds = IrohCreds()
            val client = RemoteClient(scope, creds, tunnel = FakeTunnel(server.port), lanTimeoutMs = 10_000, raceDelayMs = 100)
            val t0 = System.currentTimeMillis()
            withTimeout(5_000) {
                client.pair("http://127.0.0.1:${hung.localPort}", "abcd2345", "phone", NODE)
                client.state.first { it is ConnectionState.Connected }
            }
            assertEquals("iroh", client.route.value)
            assertEquals("iroh", creds.lastRoute)
            assertTrue("took ${System.currentTimeMillis() - t0} ms", System.currentTimeMillis() - t0 < 5_000)
        } finally { hung.close() }
    }

    @Test fun theSavedRouteGoesFirst() = runBlocking {
        server.start()
        server.enqueue(MockResponse().withWebSocketUpgrade(mac))
        server.enqueue(MockResponse().withWebSocketUpgrade(mac))
        val tunnel = FakeTunnel(server.port)
        val creds = IrohCreds().apply { host = "http://127.0.0.1:1"; token = "tok"; node = NODE; lastRoute = "iroh" }
        val client = RemoteClient(scope, creds, tunnel = tunnel, lanTimeoutMs = 5_000, raceDelayMs = 5_000)
        client.start()
        withTimeout(5_000) { client.state.first { it is ConnectionState.Connected } }
        assertEquals("iroh", client.route.value)
        assertEquals(1, tunnel.asked)
    }

    @Test fun unreachableWithoutAnyRoute() = runBlocking {
        val client = RemoteClient(scope, IrohCreds(), tunnel = FakeTunnel(null), lanTimeoutMs = 200)
        val err = runCatching { withTimeout(15_000) { client.pair("http://127.0.0.1:1", "ABCD2345", "p", NODE) } }.exceptionOrNull()
        assertEquals("Can't reach the Mac", err?.message)
    }
}
