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
) {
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

    private suspend fun session(token: String): Outcome {
        val host = creds.host ?: return Outcome.FAILED
        val c = Conn(wsUrl(host), dispatch = true)
        try {
            withTimeoutOrNull(8000) { c.opened.await() } ?: return Outcome.FAILED
            val r = try {
                c.call("hello", buildJsonObject { put("protocol", PROTOCOL_VERSION); put("token", token) }, 8000)
            } catch (e: RemoteException) {
                // Only the Mac's exact "Not paired" means the token is dead; anything else keeps it.
                return if (e.message == NOT_PAIRED) Outcome.UNAUTHORIZED else Outcome.FAILED
            }
            _hostName.value = r["host"]?.jsonPrimitive?.contentOrNull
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

    /** Pairs with the Mac at [base] using the code shown there, stores the token and connects. */
    suspend fun pair(base: String, code: String, name: String) {
        stop()
        val c = Conn(wsUrl(base), dispatch = false)
        try {
            try {
                withTimeoutOrNull(8000) { c.opened.await() } ?: throw IOException("Can't reach the Mac")
            } catch (e: RemoteException) {
                throw e
            } catch (e: IOException) {
                throw IOException("Can't reach the Mac", e)
            }
            val r = c.call("pair", buildJsonObject { put("code", code.trim().uppercase()); put("name", name) }, 10_000)
            val token = r["token"]?.jsonPrimitive?.contentOrNull ?: throw RemoteException("No token in pair reply")
            creds.host = normalizeBase(base)
            creds.token = token
            creds.deviceName = name
            _hostName.value = r["host"]?.jsonPrimitive?.contentOrNull
        } finally {
            c.close()
            start()
        }
    }

    fun forget() {
        stop()
        creds.token = null
        creds.host = null
        _hostName.value = null
        _state.value = ConnectionState.Unpaired
    }
}
