package dev.meain.dashy

import android.content.Context
import java.io.File
import java.net.URI
import java.net.URLDecoder
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

/** What a pairing QR carries: a LAN address and/or the Mac's iroh endpoint id, plus the one-time code. */
data class PairTarget(val lan: String?, val node: String?, val code: String, val name: String? = null, val debug: Boolean = false)

private val NODE_ID = Regex("^[0-9a-f]{64}$")

fun isNodeId(s: String?): Boolean = s != null && NODE_ID.matches(s.trim().lowercase())

/**
 * Parses either `dashy://pair?node=<id>&code=<code>&lan=<url>&name=<mac>` (shown when iroh is on) or the older
 * `http://192.168.1.6:7878/#pair=<code>` link. Returns null for anything else.
 */
fun parsePairTarget(text: String): PairTarget? {
    val t = text.trim()
    if (t.startsWith("dashy://pair", ignoreCase = true)) {
        val query = runCatching { URI(t).rawQuery }.getOrNull() ?: t.substringAfter('?', "")
        val q = query.split('&').filter { it.contains('=') }.associate {
            URLDecoder.decode(it.substringBefore('='), "UTF-8") to URLDecoder.decode(it.substringAfter('='), "UTF-8")
        }
        val code = q["code"]?.takeIf { it.isNotBlank() } ?: return null
        val node = q["node"]?.lowercase()?.takeIf { isNodeId(it) }
        val lan = q["lan"]?.takeIf { it.isNotBlank() }
        if (node == null && lan == null) return null
        return PairTarget(lan, node, code, q["name"], debug = q["debug"] == "1")
    }
    return parsePairLink(t)?.let { PairTarget(it.first, null, it.second) }
}

/** A way to reach the Mac that isn't a plain address: starts whatever is needed and returns a local WebSocket port. */
interface IrohTunnel {
    /** Starts (or reuses) the tunnel to [node] and returns the loopback port that reaches the Mac, or null. */
    suspend fun ensure(node: String): Int?
    fun stop()
}

/** Reads `{"event":"ready","port":N}` from the sidecar's stdout. */
fun parseReadyPort(line: String): Int? = runCatching {
    val o = ProtoJson.parseToJsonElement(line).jsonObject
    if (o["event"]?.jsonPrimitive?.contentOrNull == "ready") o["port"]?.jsonPrimitive?.intOrNull else null
}.getOrNull()

/**
 * Runs `dashy-iroh connect` (packaged as libdashy_iroh.so so Android extracts it into the native library
 * directory, where an app may execute it). The process pipes a loopback TCP port to the Mac's iroh endpoint, so
 * the WebSocket client just connects to ws://127.0.0.1:<port>/ws. It exits by itself when this app dies.
 */
class IrohProcess(private val ctx: Context) : IrohTunnel {
    private val lock = Mutex()
    private var proc: Process? = null
    private var node: String? = null
    private var port: Int? = null

    private fun binary(): File = File(ctx.applicationInfo.nativeLibraryDir, "libdashy_iroh.so")

    override suspend fun ensure(node: String): Int? = lock.withLock {
        val p = proc
        if (p != null && p.isAlive && this.node == node && port != null) return@withLock port
        stopLocked()
        val bin = binary()
        if (!bin.canExecute()) return@withLock null
        val started = withContext(Dispatchers.IO) {
            ProcessBuilder(bin.absolutePath, "connect", "--node", node, "--bind", "127.0.0.1:0").start()
        }
        // stderr must be drained or the process blocks once the pipe fills.
        Thread { runCatching { started.errorStream.copyTo(java.io.OutputStream.nullOutputStream()) } }.apply { isDaemon = true }.start()
        val ready = CompletableDeferred<Int?>()
        // A thread, not a coroutine: readLine blocks and can't be cancelled. It keeps draining after the port is known.
        Thread {
            runCatching {
                val reader = started.inputStream.bufferedReader()
                while (true) {
                    val line = reader.readLine() ?: break
                    parseReadyPort(line)?.let { ready.complete(it) }
                }
            }
            ready.complete(null)
        }.apply { isDaemon = true }.start()
        val found = withTimeoutOrNull(10_000) { ready.await() }
        if (found == null) {
            started.destroy()
            return@withLock null
        }
        proc = started
        this.node = node
        port = found
        found
    }

    override fun stop() {
        stopLocked()
    }

    private fun stopLocked() {
        proc?.destroy()
        proc = null
        port = null
        node = null
    }
}
