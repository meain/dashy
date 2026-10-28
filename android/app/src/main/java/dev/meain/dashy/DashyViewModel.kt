package dev.meain.dashy

import android.app.Application
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.ConnectivityManager
import android.net.Network
import android.net.Uri
import android.os.Build
import android.util.Base64
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import java.io.ByteArrayOutputStream
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

class Prefs(ctx: Context) : Credentials {
    private val sp = ctx.getSharedPreferences("dashy", Context.MODE_PRIVATE)
    override var host: String?
        get() = sp.getString("host", null)
        set(v) = sp.edit().putString("host", v).apply()
    override var token: String?
        get() = sp.getString("token", null)
        set(v) = sp.edit().putString("token", v).apply()
    override var deviceName: String
        get() = sp.getString("device", null) ?: Build.MODEL
        set(v) = sp.edit().putString("device", v).apply()
}

data class ThreadState(
    val agentId: String? = null,
    val entries: List<Entry> = emptyList(),
    val meta: Meta = Meta(),
    val hasMore: Boolean = false,
    val loading: Boolean = false,
    val loadingMore: Boolean = false,
)

class DashyViewModel(app: Application) : AndroidViewModel(app) {
    val prefs = Prefs(app)
    val client = RemoteClient(viewModelScope, prefs)
    val connection: StateFlow<ConnectionState> = client.state
    val hostName: StateFlow<String?> = client.hostName

    private val _agents = MutableStateFlow<List<AgentCard>>(emptyList())
    val agents: StateFlow<List<AgentCard>> = _agents

    private val _thread = MutableStateFlow(ThreadState())
    val thread: StateFlow<ThreadState> = _thread
    private val held = LinkedHashMap<String, Entry>()

    private val _messages = MutableSharedFlow<String>(extraBufferCapacity = 8)
    val messages: SharedFlow<String> = _messages

    private val connected get() = connection.value is ConnectionState.Connected

    init {
        viewModelScope.launch {
            client.events.collect { ev ->
                runCatching {
                    when (ev.name) {
                        "agents" -> _agents.value = parseAgents(ev.data)
                        "thread" -> applyThreadEvent(ev.data.decode())
                    }
                }
            }
        }
        viewModelScope.launch {
            connection.map { it is ConnectionState.Connected }.distinctUntilChanged().collect { up ->
                if (up) {
                    refreshAgents()
                    _thread.value.agentId?.let { openCurrent(it) }
                }
            }
        }
        client.start()
        val cm = app.getSystemService(ConnectivityManager::class.java)
        var first = true
        cm.registerDefaultNetworkCallback(object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                if (first) first = false else client.onNetworkChanged()
            }
        })
    }

    fun onForeground() = client.onForeground()

    private fun say(msg: String?) {
        _messages.tryEmit(msg ?: "Something went wrong")
    }

    private suspend fun refreshAgents() {
        runCatching { _agents.value = parseAgents(client.call("agents")) }
    }

    // Threads

    fun openThread(id: String) {
        if (_thread.value.agentId == id) return
        held.clear()
        _thread.value = ThreadState(agentId = id, loading = true)
        if (connected) viewModelScope.launch { openCurrent(id) }
    }

    fun closeThread() {
        held.clear()
        _thread.value = ThreadState()
        viewModelScope.launch { runCatching { client.call("close") } }
    }

    private suspend fun openCurrent(id: String) {
        try {
            val r = client.call("open", buildJsonObject { put("agent", id) }).decode<OpenResult>()
            if (_thread.value.agentId != id) return
            held.clear()
            r.entries.forEach { held[it.id] = it }
            r.agent?.let { card -> _agents.update { list -> list.map { if (it.id == card.id) card else it } } }
            _thread.value = ThreadState(id, sorted(), r.meta, r.hasMore)
        } catch (e: Exception) {
            _thread.update { it.copy(loading = false) }
            say(e.message)
        }
    }

    private fun sorted() = held.values.sortedBy { it.i }

    private fun applyThreadEvent(ev: ThreadEvent) {
        if (ev.agent != _thread.value.agentId) return
        if (ev.reset) held.clear()
        ev.entries.forEach { held[it.id] = it }
        _thread.update { it.copy(entries = sorted(), meta = ev.meta ?: it.meta, loading = false) }
    }

    fun loadEarlier() {
        val t = _thread.value
        val id = t.agentId ?: return
        val before = t.entries.minOfOrNull { it.i } ?: return
        if (t.loadingMore) return
        _thread.update { it.copy(loadingMore = true) }
        viewModelScope.launch {
            try {
                val r = client.call("history", buildJsonObject { put("agent", id); put("before", before); put("limit", 80) })
                    .decode<HistoryResult>()
                if (_thread.value.agentId == id) {
                    r.entries.forEach { held[it.id] = it }
                    _thread.update { it.copy(entries = sorted(), hasMore = r.hasMore, loadingMore = false) }
                }
            } catch (e: Exception) {
                _thread.update { it.copy(loadingMore = false) }
                say(e.message)
            }
        }
    }

    // Actions

    private fun act(cmd: String, args: JsonObject, done: (JsonObject?) -> Unit = {}) {
        if (!connected) return say("Not connected to the Mac").also { done(null) }
        viewModelScope.launch {
            val r = try {
                client.call(cmd, args)
            } catch (e: Exception) {
                say(e.message)
                null
            }
            done(r)
        }
    }

    fun send(agent: String, text: String, images: List<ImagePayload> = emptyList(), done: (Boolean) -> Unit = {}) =
        act("send", buildJsonObject {
            put("agent", agent)
            put("text", text)
            if (images.isNotEmpty()) put("images", JsonArray(images.map { buildJsonObject { put("mime", it.mime); put("data", it.data) } }))
        }) { done(it != null) }

    fun stop(agent: String) = act("stop", buildJsonObject { put("agent", agent) })

    fun approve(agent: String, request: String?, option: String? = null) =
        act("approve", buildJsonObject {
            put("agent", agent)
            request?.let { put("request", it) }
            option?.let { put("option", it) }
        })

    fun deny(agent: String, request: String?) =
        act("deny", buildJsonObject {
            put("agent", agent)
            request?.let { put("request", it) }
        })

    fun archive(agent: String) = act("archive", buildJsonObject { put("agent", agent) })

    fun bookmark(agent: String, on: Boolean) = act("bookmark", buildJsonObject { put("agent", agent); put("on", on) })

    fun fork(agent: String) = act("fork", buildJsonObject { put("agent", agent) }) { if (it != null) say("Forked") }

    fun start(project: String, prompt: String, plan: Boolean, done: (String?) -> Unit) =
        act("start", buildJsonObject {
            put("project", project)
            put("prompt", prompt)
            if (plan) put("plan", true)
        }) { r -> done(r?.decode<AgentResult>()?.agent?.id) }

    fun loadProjects(done: (List<Project>) -> Unit) {
        if (!connected) return done(emptyList())
        viewModelScope.launch {
            val list = try {
                client.call("projects").decode<ProjectList>().projects
            } catch (e: Exception) {
                say(e.message)
                emptyList()
            }
            done(list)
        }
    }

    // Pairing and settings

    fun pair(base: String, code: String, name: String, done: (String?) -> Unit) {
        viewModelScope.launch {
            try {
                client.pair(base, code, name)
                done(null)
            } catch (e: Exception) {
                done(e.message ?: "Pairing failed")
            }
        }
    }

    fun forget() {
        client.forget()
        _agents.value = emptyList()
        closeThread()
    }

    // Images

    suspend fun encodeImage(uri: Uri): Pair<ImagePayload, Bitmap>? = withContext(Dispatchers.Default) {
        val cr = getApplication<Application>().contentResolver
        runCatching {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            cr.openInputStream(uri)!!.use { BitmapFactory.decodeStream(it, null, bounds) }
            var sample = 1
            while (maxOf(bounds.outWidth, bounds.outHeight) / sample > 3200) sample *= 2
            val raw = cr.openInputStream(uri)!!.use {
                BitmapFactory.decodeStream(it, null, BitmapFactory.Options().apply { inSampleSize = sample })
            }!!
            val scale = 1600f / maxOf(raw.width, raw.height)
            val bmp = if (scale < 1f) Bitmap.createScaledBitmap(raw, (raw.width * scale).toInt(), (raw.height * scale).toInt(), true) else raw
            val bytes = ByteArrayOutputStream().also { bmp.compress(Bitmap.CompressFormat.JPEG, 85, it) }.toByteArray()
            ImagePayload("image/jpeg", Base64.encodeToString(bytes, Base64.NO_WRAP)) to bmp
        }.getOrNull()
    }
}
