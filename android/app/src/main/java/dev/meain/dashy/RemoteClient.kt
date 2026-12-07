package dev.meain.dashy

import java.io.IOException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener

const val PROTOCOL_VERSION = 1
const val NOT_PAIRED = "Not paired"

/** Where the host, token and device name live (SharedPreferences on the phone). */
interface Credentials {
    var host: String?
    var token: String?
    var deviceName: String
    /** The Mac's iroh endpoint id, when it was paired through one (reachable away from the LAN). */
    var node: String?
        get() = null
        set(_) {}

    /** Which route reached the Mac last time ("lan" or "iroh") for the active instance, so the next start tries it first. */
    var lastRoute: String?
        get() = null
        set(_) {}

    /** A pairing succeeded: save it (the phone keeps one entry per instance) and make it the active one. */
    fun paired(host: String?, node: String?, token: String, name: String, hostName: String?, debug: Boolean) {
        this.host = host
        this.node = node
        this.token = token
        this.deviceName = name
    }

    /** What the Mac says it is, learned on every hello. */
    fun hostInfo(hostName: String?, debug: Boolean) {}

    /** Forgets the active instance; the phone falls back to another saved one when there is one. */
    fun forgetActive() {
        token = null
        host = null
        node = null
    }
}

sealed interface ConnectionState {
    data object Connected : ConnectionState
    data object Connecting : ConnectionState
    data class Reconnecting(val attempt: Int) : ConnectionState
    data class Unreachable(val lastSeen: Long?) : ConnectionState
    data object Unpaired : ConnectionState
}

class RemoteException(message: String) : Exception(message)

data class RemoteEvent(val name: String, val data: JsonObject)

/** "192.168.1.6" or "http://192.168.1.6:7878/" to "http://192.168.1.6:7878". */
fun normalizeBase(input: String): String {
    var s = input.trim().trimEnd('/')
    if (!s.contains("://")) s = "http://$s"
    val authority = s.substringAfter("://").substringBefore('/')
    if (!authority.contains(':')) s = s.substringBefore("://") + "://" + authority + ":7878"
    else s = s.substringBefore("://") + "://" + authority
    return s
}

fun wsUrl(base: String): String = normalizeBase(base).replaceFirst("http", "ws") + "/ws"

/** Parses a pairing QR like http://192.168.1.6:7878/#pair=ABCD2345 into (base url, code). */
fun parsePairLink(text: String): Pair<String, String>? {
    val m = Regex("""^\s*(https?://[^/#?\s]+)[^#\s]*#pair=([A-Za-z0-9]+)""").find(text) ?: return null
    return m.groupValues[1] to m.groupValues[2]
}

class RemoteClient(
    private val scope: CoroutineScope,
    private val creds: Credentials,
    private val http: OkHttpClient = OkHttpClient.Builder().readTimeout(0, TimeUnit.MILLISECONDS).build(),
    private val backoffMs: List<Long> = listOf(1000, 2000, 4000, 8000, 15000),
    private val pingEveryMs: Long = 20_000,
    private val clock: () -> Long = System::currentTimeMillis,
    private val tunnel: IrohTunnel? = null,
    private val lanTimeoutMs: Long = 3000,
    private val irohTimeoutMs: Long = 30_000,
    /** How long the second route waits for the first before it also starts dialling. */
    private val raceDelayMs: Long = 300,
    /** Connect timings, for logcat (tag DashyConnect); silent by default. */
    private val log: (String) -> Unit = {},
) {
    /** How the current (or last) connection reaches the Mac: "lan" or "iroh". */
    private val _route = MutableStateFlow<String?>(null)
    val route: StateFlow<String?> = _route
    @Volatile private var preferIroh = creds.lastRoute == "iroh"

    private val _state = MutableStateFlow<ConnectionState>(
        if (creds.token == null) ConnectionState.Unpaired else ConnectionState.Connecting,
    )
    val state: StateFlow<ConnectionState> = _state

    private val _events = MutableSharedFlow<RemoteEvent>(extraBufferCapacity = 256)
    val events: SharedFlow<RemoteEvent> = _events

    private val _hostName = MutableStateFlow<String?>(null)
    val hostName: StateFlow<String?> = _hostName

    @Volatile var lastSeen: Long? = null
        private set

    private val ids = AtomicInteger()
    private val wake = Channel<Unit>(Channel.CONFLATED)
    @Volatile private var conn: Conn? = null
    private var loop: Job? = null

    private inner class Conn(url: String, private val dispatch: Boolean) : WebSocketListener() {
        private val pending = ConcurrentHashMap<Int, CompletableDeferred<JsonObject>>()
        val opened = CompletableDeferred<Unit>()
        val closed = CompletableDeferred<Unit>()
        private val ws: WebSocket = http.newWebSocket(Request.Builder().url(url).build(), this)

        override fun onOpen(webSocket: WebSocket, response: Response) {
            opened.complete(Unit)
        }

        override fun onMessage(webSocket: WebSocket, text: String) {
            val obj = runCatching { ProtoJson.parseToJsonElement(text).jsonObject }.getOrNull() ?: return
            lastSeen = clock()
            val id = obj["id"]?.jsonPrimitive?.intOrNull
            if (id != null) {
                pending.remove(id)?.complete(obj)
            } else {
                val name = obj["event"]?.jsonPrimitive?.contentOrNull ?: return
                if (dispatch) _events.tryEmit(RemoteEvent(name, obj["data"] as? JsonObject ?: JsonObject(emptyMap())))
            }
        }

        override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
            webSocket.close(1000, null)
            fail(IOException("closed"))
        }

        override fun onClosed(webSocket: WebSocket, code: Int, reason: String) = fail(IOException("closed"))
        override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) = fail(t)

        private fun fail(t: Throwable) {
            opened.completeExceptionally(t)
            closed.complete(Unit)
            pending.values.forEach { it.completeExceptionally(t) }
            pending.clear()
        }

        suspend fun call(cmd: String, args: JsonObject, timeoutMs: Long): JsonObject =
            callRaw(cmd, args, timeoutMs) as? JsonObject ?: JsonObject(emptyMap())

        /** Like [call] but keeps non-object results (a few commands reply with an array). */
        suspend fun callRaw(cmd: String, args: JsonObject, timeoutMs: Long): JsonElement {
            val id = ids.incrementAndGet()
            val reply = CompletableDeferred<JsonObject>()
            pending[id] = reply
            val frame = buildJsonObject {
                put("id", id)
                put("cmd", cmd)
                put("args", args)
            }
            if (!ws.send(frame.toString())) {
                pending.remove(id)
                throw IOException("socket closed")
            }
            val r = withTimeoutOrNull(timeoutMs) { reply.await() }
            if (r == null) {
                pending.remove(id)
                throw IOException("timeout waiting for $cmd")
            }
            if (r["ok"]?.jsonPrimitive?.booleanOrNull == true) return r["result"] ?: JsonObject(emptyMap())
            throw RemoteException(r["error"]?.jsonPrimitive?.contentOrNull ?: "request failed")
        }

        fun close() {
            ws.cancel()
            fail(IOException("closed"))
        }
    }

    private enum class Outcome { FAILED, WAS_CONNECTED, UNAUTHORIZED }

    /** Waits for a socket to open; a failed attempt returns false instead of throwing. */
    private suspend fun Conn.becameOpen(timeoutMs: Long): Boolean =
        try { withTimeoutOrNull(timeoutMs) { opened.await() } != null } catch (e: IOException) { false }

    /** Opens the socket and returns this [Conn], or closes it and returns null (also when cancelled mid-wait). */
    private suspend fun Conn.openOrClose(timeoutMs: Long): Conn? {
        var ok = false
        try { ok = becameOpen(timeoutMs) } finally { if (!ok) close() }
        return if (ok) this else null
    }

    /**
     * Opens a socket to the Mac. With only one route it just dials it. With both, the route that worked last goes
     * first and the other joins after [raceDelayMs] (at once if the first fails), and the first to open wins, so
     * a dead LAN address costs the head start instead of the whole LAN timeout.
     */
    private suspend fun open(dispatch: Boolean, base: String? = creds.host, node: String? = creds.node): Conn? {
        val hasIroh = tunnel != null && node != null
        val t0 = clock()
        suspend fun dialLan(timeoutMs: Long): Conn? {
            val b = base ?: return null
            return Conn(wsUrl(b), dispatch).openOrClose(timeoutMs)
        }
        suspend fun dialIroh(): Conn? {
            if (!hasIroh) return null
            val port = tunnel!!.ensure(node!!) ?: return null
            return Conn("ws://127.0.0.1:$port/ws", dispatch).openOrClose(irohTimeoutMs)
        }
        fun won(route: String, c: Conn): Conn {
            _route.value = route
            preferIroh = route == "iroh"
            creds.lastRoute = route
            log("route $route open after ${clock() - t0} ms")
            return c
        }
        if (!hasIroh) return dialLan(8000)?.let { won("lan", it) }
        if (base == null) return dialIroh()?.let { won("iroh", it) }
        val order = if (preferIroh) listOf("iroh", "lan") else listOf("lan", "iroh")
        val winner = CompletableDeferred<Pair<String, Conn>?>()
        val firstFailed = CompletableDeferred<Unit>()
        val failures = AtomicInteger()
        val result = coroutineScope {
            val jobs = order.mapIndexed { i, route ->
                launch {
                    if (i == 1) withTimeoutOrNull(raceDelayMs) { firstFailed.await() }
                    val c = if (route == "lan") dialLan(lanTimeoutMs) else dialIroh()
                    if (c != null) {
                        if (!winner.complete(route to c)) c.close()
                    } else {
                        log("route $route failed after ${clock() - t0} ms")
                        if (i == 0) firstFailed.complete(Unit)
                        if (failures.incrementAndGet() == order.size) winner.complete(null)
                    }
                }
            }
            winner.await().also { jobs.forEach { it.cancel() } }
        }
        return result?.let { won(it.first, it.second) }
    }

    private suspend fun session(token: String): Outcome {
        if (creds.host == null && creds.node == null) return Outcome.FAILED
        val t0 = clock()
        val c = open(dispatch = true) ?: return Outcome.FAILED
        val t1 = clock()
        try {
            val r = try {
                c.call("hello", buildJsonObject { put("protocol", PROTOCOL_VERSION); put("token", token) }, 8000)
            } catch (e: RemoteException) {
                // Only the Mac's exact "Not paired" means the token is dead; anything else keeps it.
                return if (e.message == NOT_PAIRED) Outcome.UNAUTHORIZED else Outcome.FAILED
            }
            log("connected: socket ${t1 - t0} ms, hello ${clock() - t1} ms")
            _hostName.value = r["host"]?.jsonPrimitive?.contentOrNull
            creds.hostInfo(_hostName.value, r["debug"]?.jsonPrimitive?.booleanOrNull == true)
            lastSeen = clock()
            conn = c
            _state.value = ConnectionState.Connected
            val pinger = scope.launch {
                while (true) {
                    delay(pingEveryMs)
                    try {
                        c.call("ping", JsonObject(emptyMap()), 10_000)
                    } catch (e: Exception) {
                        currentCoroutineContext().ensureActive()
                        c.close()
                        break
                    }
                }
            }
            try {
                c.closed.await()
            } finally {
                pinger.cancel()
            }
            return Outcome.WAS_CONNECTED
        } catch (e: Exception) {
            currentCoroutineContext().ensureActive()
            return Outcome.FAILED
        } finally {
            if (conn === c) conn = null
            c.close()
        }
    }

    fun start() {
        if (loop?.isActive == true) return
        if (creds.token == null) {
            _state.value = ConnectionState.Unpaired
            return
        }
        loop = scope.launch {
            var attempt = 0
            while (isActive) {
                val token = creds.token
                if (token == null) {
                    _state.value = ConnectionState.Unpaired
                    break
                }
                _state.value = when {
                    attempt == 0 -> ConnectionState.Connecting
                    attempt <= 3 -> ConnectionState.Reconnecting(attempt)
                    else -> ConnectionState.Unreachable(lastSeen)
                }
                when (session(token)) {
                    Outcome.UNAUTHORIZED -> {
                        creds.token = null
                        _state.value = ConnectionState.Unpaired
                        break
                    }
                    Outcome.WAS_CONNECTED -> attempt = 1
                    Outcome.FAILED -> attempt++
                }
                if (attempt > 3) _state.value = ConnectionState.Unreachable(lastSeen)
                else _state.value = ConnectionState.Reconnecting(attempt)
                withTimeoutOrNull(backoffMs[minOf(attempt - 1, backoffMs.size - 1)]) { wake.receive() }
            }
        }
    }

    fun stop() {
        loop?.cancel()
        loop = null
        conn?.close()
        conn = null
    }

    /** The network changed: drop the socket (it is probably dead) and reconnect right away. */
    fun onNetworkChanged() {
        conn?.close()
        wake.trySend(Unit)
    }

    fun onForeground() {
        if (_state.value !is ConnectionState.Connected) {
            wake.trySend(Unit)
        } else {
            scope.launch {
                try {
                    call("ping")
                } catch (e: Exception) {
                    currentCoroutineContext().ensureActive()
                    conn?.close()
                }
            }
        }
    }

    suspend fun call(cmd: String, args: JsonObject = JsonObject(emptyMap()), timeoutMs: Long = 15_000): JsonObject {
        val c = conn ?: throw IOException("Not connected")
        return c.call(cmd, args, timeoutMs)
    }

    suspend fun callRaw(cmd: String, args: JsonObject = JsonObject(emptyMap()), timeoutMs: Long = 15_000): JsonElement {
        val c = conn ?: throw IOException("Not connected")
        return c.callRaw(cmd, args, timeoutMs)
    }

    /**
     * Pairs with the Mac at [base] (a LAN address) and/or its iroh endpoint [node], using the code shown there,
     * stores the token and connects. Either may be missing; the LAN is tried first, then iroh.
     */
    suspend fun pair(base: String?, code: String, name: String, node: String? = null, debugHint: Boolean = false) {
        stop()
        val lanBase = base?.takeIf { it.isNotBlank() }
        val c = try {
            open(dispatch = false, base = lanBase, node = node?.takeIf { tunnel != null })
        } catch (e: IOException) {
            null
        } ?: run {
            start()
            throw IOException("Can't reach the Mac")
        }
        try {
            val r = c.call("pair", buildJsonObject { put("code", code.trim().uppercase()); put("name", name) }, 10_000)
            val token = r["token"]?.jsonPrimitive?.contentOrNull ?: throw RemoteException("No token in pair reply")
            val hostName = r["host"]?.jsonPrimitive?.contentOrNull
            creds.paired(
                lanBase?.let(::normalizeBase), node, token, name, hostName,
                debug = r["debug"]?.jsonPrimitive?.booleanOrNull == true || debugHint,
            )
            _hostName.value = hostName
        } finally {
            c.close()
            start()
        }
    }

    /** Drops the connection and the route so the next [start] dials whatever [creds] now points at. */
    private fun reset() {
        stop()
        tunnel?.stop()
        preferIroh = creds.lastRoute == "iroh"
        _route.value = null
        _hostName.value = null
        lastSeen = null
        _state.value = if (creds.token == null) ConnectionState.Unpaired else ConnectionState.Connecting
    }

    /** The active instance changed (switch or forget): reconnect to the new one. */
    fun reload() {
        reset()
        start()
    }

    fun forget() {
        creds.forgetActive()
        reload()
    }
}
