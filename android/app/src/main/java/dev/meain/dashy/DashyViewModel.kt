package dev.meain.dashy

import android.app.Application
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.ConnectivityManager
import android.net.Network
import android.net.Uri
import android.util.Base64
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import java.io.ByteArrayOutputStream
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

data class MdImageResult(val bitmap: Bitmap? = null, val error: String? = null)

data class ThreadState(
    val agentId: String? = null,
    val entries: List<Entry> = emptyList(),
    val meta: Meta = Meta(),
    val hasMore: Boolean = false,
    val loading: Boolean = false,
    val loadingMore: Boolean = false,
    val files: List<FileChange> = emptyList(),
    val widgets: List<AgentWidget> = emptyList(),
)

class DashyViewModel(private val app: Application) : AndroidViewModel(app) {
    private val dashy = app as DashyApp
    val prefs = dashy.prefs
    val settings = prefs.settings
    val client = dashy.client
    val connection: StateFlow<ConnectionState> = client.state
    val instances: StateFlow<InstanceList> = prefs.instances
    /** The active instance's name: the user's own, else what the Mac calls itself. */
    val hostName: StateFlow<String?> = combine(client.hostName, prefs.instances) { mac, l ->
        l.active?.takeIf { it.name.isNotBlank() }?.name ?: mac ?: l.active?.label
    }.stateIn(viewModelScope, SharingStarted.Eagerly, null)
    val route: StateFlow<String?> = client.route

    private val _agents = MutableStateFlow<List<AgentCard>>(emptyList())
    val agents: StateFlow<List<AgentCard>> = _agents

    private val _archived = MutableStateFlow<List<AgentCard>>(emptyList())
    val archived: StateFlow<List<AgentCard>> = _archived
    private var archivedLoaded = false

    private val _schedules = MutableStateFlow<List<Schedule>>(emptyList())
    val schedules: StateFlow<List<Schedule>> = _schedules

    private val _quick = MutableStateFlow<List<QuickReply>>(emptyList())
    val quickReplies: StateFlow<List<QuickReply>> = _quick

    /** The message board, polled by [BoardStore] while a screen watches it. */
    val board: StateFlow<List<BoardLine>> = dashy.board.list
    val boardUnread: StateFlow<Int> = dashy.board.unread
    fun watchBoard(): () -> Unit = dashy.board.watch()
    fun boardChanged() = dashy.board.kick()

    /** Text a dashy://send link put in an agent's message box, until its thread picks it up. */
    private val _linkDrafts = MutableStateFlow<Map<String, String>>(emptyMap())
    val linkDrafts: StateFlow<Map<String, String>> = _linkDrafts
    fun addLinkDraft(agent: String, text: String) = _linkDrafts.update { m -> m + (agent to (m[agent]?.let { "$it\n" }.orEmpty() + text)) }
    fun takeLinkDraft(agent: String) = _linkDrafts.update { it - agent }

    private val _thread = MutableStateFlow(ThreadState())
    val thread: StateFlow<ThreadState> = _thread
    private val held = LinkedHashMap<String, Entry>()
    private var filesFor: List<String>? = null

    private val _messages = MutableSharedFlow<String>(extraBufferCapacity = 8)
    val messages: SharedFlow<String> = _messages

    private val connected get() = connection.value is ConnectionState.Connected

    private var netCallback: ConnectivityManager.NetworkCallback? = null

    init {
        dashy.uiAlive++
        viewModelScope.launch {
            client.events.collect { ev ->
                runCatching {
                    when (ev.name) {
                        "agents" -> setLive(parseAgents(ev.data))
                        "thread" -> applyThreadEvent(ev.data.decode())
                        "widgets" -> ev.data.decode<WidgetsEvent>().let { w ->
                            if (w.agent == _thread.value.agentId) _thread.update { it.copy(widgets = w.widgets) }
                        }
                        "quickask" -> onQuickAsk(ev.data.decode())
                    }
                }
            }
        }
        viewModelScope.launch {
            connection.map { it is ConnectionState.Connected }.distinctUntilChanged().collect { up ->
                if (up) {
                    refreshAgents()
                    runCatching { _quick.value = client.quickReplies() }
                    if (archivedLoaded) refreshArchived()
                    _thread.value.agentId?.let { openCurrent(it) }
                    rereadQuickAsk()
                }
            }
        }
        client.start()
        var first = true
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                if (first) first = false else client.onNetworkChanged()
            }
        }
        netCallback = cb
        app.getSystemService(ConnectivityManager::class.java).registerDefaultNetworkCallback(cb)
    }

    override fun onCleared() {
        netCallback?.let { runCatching { app.getSystemService(ConnectivityManager::class.java).unregisterNetworkCallback(it) } }
        netCallback = null
        dashy.uiAlive--
        if (dashy.uiAlive == 0 && !settings.value.stayConnected) client.stop()
    }

    fun onForeground() = client.onForeground()

    private fun say(msg: String?) {
        _messages.tryEmit(msg ?: "Something went wrong")
    }

    private suspend fun refreshAgents() {
        runCatching { setLive(parseAgents(client.call("agents"))) }
    }

    // Offline snapshot

    private val snapshots = SnapshotStore(java.io.File(app.filesDir, "snapshots"))
    private val _snapshotAt = MutableStateFlow<Long?>(null)
    /** Set while Home shows the list from disk (nothing from the Mac yet): when it was saved. */
    val snapshotAt: StateFlow<Long?> = _snapshotAt
    private var saveJob: kotlinx.coroutines.Job? = null

    private fun setLive(list: List<AgentCard>) {
        _agents.value = list
        _snapshotAt.value = null
        val id = prefs.instances.value.activeId ?: return
        // Agent lists arrive often while agents work; write the latest one a moment later.
        saveJob?.cancel()
        saveJob = viewModelScope.launch(Dispatchers.IO) {
            kotlinx.coroutines.delay(2_000)
            snapshots.save(id, AgentSnapshot(System.currentTimeMillis(), list))
        }
    }

    private fun loadSnapshot() {
        val id = prefs.instances.value.activeId ?: return
        viewModelScope.launch {
            val s = withContext(Dispatchers.IO) { snapshots.load(id) } ?: return@launch
            if (_agents.value.isEmpty() && !connected && prefs.instances.value.activeId == id) {
                _agents.value = s.agents
                _snapshotAt.value = s.savedAt
            }
        }
    }

    /** When the Mac was last heard from: this connection's last frame, else when the snapshot was saved. */
    fun lastSeen(): Long? = client.lastSeen ?: _snapshotAt.value

    fun retry() = client.onForeground()

    // After the fields above exist: a cold start shows the last list until the Mac answers.
    init { loadSnapshot() }

    fun refreshArchived() {
        archivedLoaded = true
        if (!connected) return
        viewModelScope.launch { runCatching { _archived.value = client.archivedAgents() }.onFailure { say(it.message) } }
    }

    fun refreshSchedules() {
        if (!connected) return
        viewModelScope.launch { runCatching { _schedules.value = client.schedules() }.onFailure { say(it.message) } }
    }

    fun scheduleAction(name: String, action: String) {
        if (!connected) return say("Not connected to the Mac")
        viewModelScope.launch {
            try {
                client.scheduleAction(name, action)
                if (action == "run") say("Started $name")
            } catch (e: Exception) {
                say(e.message)
            }
            runCatching { _schedules.value = client.schedules() }
        }
    }

    // Threads

    fun openThread(id: String) {
        if (_thread.value.agentId == id) return
        held.clear()
        filesFor = null
        _thread.value = ThreadState(agentId = id, loading = true)
        if (connected) viewModelScope.launch { openCurrent(id) }
    }

    /** Only closes when [id] is still the open thread, so a subagent thread opened on top is not closed by its parent. */
    fun closeThread(id: String? = null) {
        if (id != null && _thread.value.agentId != id) return
        held.clear()
        filesFor = null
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
            filesFor = null
            _thread.value = ThreadState(id, sorted(), r.meta, r.hasMore, widgets = r.widgets)
            syncFiles(id, r.meta)
        } catch (e: Exception) {
            _thread.update { it.copy(loading = false) }
            say(e.message)
        }
    }

    private fun sorted() = held.values.sortedBy { it.i }

    private fun syncFiles(id: String, meta: Meta) {
        if (meta.changedFiles == filesFor) return
        filesFor = meta.changedFiles
        if (meta.changedFiles.isEmpty()) return _thread.update { it.copy(files = emptyList()) }
        viewModelScope.launch {
            runCatching { client.files(id) }.onSuccess { f -> if (_thread.value.agentId == id) _thread.update { it.copy(files = f) } }
        }
    }

    private fun applyThreadEvent(ev: ThreadEvent) {
        val id = _thread.value.agentId
        if (ev.agent != id) return
        if (ev.reset) held.clear()
        ev.entries.forEach { held[it.id] = it }
        _thread.update { it.copy(entries = sorted(), meta = ev.meta ?: it.meta, loading = false) }
        ev.meta?.let { syncFiles(ev.agent, it) }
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

    suspend fun loadDiff(agent: String, path: String): Diff? = try {
        client.diff(agent, path)
    } catch (e: Exception) {
        say(e.message)
        null
    }

    fun stopProcess(agent: String, id: String) = act("stop-process", buildJsonObject { put("agent", agent); put("id", id) })

    /** Ticks or unticks a checklist item (or a markdown "- [ ]" line); the Mac answers with the new list. */
    fun checkWidget(agent: String, widget: String, block: Int, index: Int, on: Boolean) {
        // Tick at once so a tap shows; the Mac's answer replaces it, and a failure puts the old list back.
        val before = _thread.value.widgets
        if (_thread.value.agentId == agent) _thread.update { it.copy(widgets = tickedWidgets(it.widgets, widget, block, index, on)) }
        remote({ c -> c.checkWidget(agent, widget, block, index, on) }) { list ->
            if (_thread.value.agentId != agent) return@remote
            _thread.update { it.copy(widgets = list ?: before) }
        }
    }

    fun cancelWakeup(agent: String, id: String) = act("wakeup-cancel", buildJsonObject { put("agent", agent); put("id", id) })

    fun setOption(agent: String, option: String, value: String) {
        if (!connected) return say("Not connected to the Mac")
        viewModelScope.launch {
            try {
                val card = client.setOption(agent, option, value)
                _thread.update { t ->
                    t.copy(meta = t.meta.copy(config = t.meta.config.map { if (it.id == option) it.copy(current = value) else it }))
                }
                card?.let { c -> _agents.update { list -> list.map { if (it.id == c.id) c else it } } }
            } catch (e: Exception) {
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

    /** [afterFree] holds the message until no other agent in the agent's repo is busy (the Mac's ⌥↩). */
    fun send(agent: String, text: String, images: List<ImagePayload> = emptyList(), afterFree: Boolean = false, done: (Boolean) -> Unit = {}) =
        act("send", buildJsonObject {
            put("agent", agent)
            put("text", text)
            if (afterFree) put("afterFree", true)
            if (images.isNotEmpty()) put("images", JsonArray(images.map { buildJsonObject { put("mime", it.mime); put("data", it.data); it.name?.let { n -> put("name", n) } } }))
        }) { done(it != null) }

    fun queueRelease(agent: String) = remote({ c -> c.queueRelease(agent) }) { if (it != null) say("Sent") }

    /** Cancels a repo-queued message; [done] gets its text to put back in the composer. */
    fun queueCancel(agent: String, done: (String?) -> Unit) = remote({ c -> c.queueCancel(agent) }, done)

    /**
     * Chat code spans the Mac found to be files, by "agent|text". A hit stays; a miss is asked again after 20 s, since the
     * agent may write the file after naming it. Reading it in composition redraws the text when a link arrives.
     */
    private val pathHits = androidx.compose.runtime.mutableStateMapOf<String, ResolvedPath>()
    private val pathAsked = HashMap<String, Long>()

    fun pathLinkFor(agent: String, text: String): ResolvedPath? = pathHits["$agent|$text"]

    fun resolvePaths(agent: String, texts: Collection<String>) {
        if (!connected) return
        val now = System.currentTimeMillis()
        val fresh = texts.filter { t -> "$agent|$t".let { k -> k !in pathHits && now - (pathAsked[k] ?: 0L) > 20_000 } }.take(100)
        if (fresh.isEmpty()) return
        fresh.forEach { pathAsked["$agent|$it"] = now }
        viewModelScope.launch {
            val found = try { client.fsResolve(agent, fresh) } catch (e: Exception) { return@launch }
            found.forEach { (t, r) -> pathHits["$agent|$t"] = r }
        }
    }

    fun resume(agent: String) = act("resume", buildJsonObject { put("agent", agent) })

    fun stop(agent: String) = act("stop", buildJsonObject { put("agent", agent) })

    /** The error row's Retry: the Mac resends the failed message once (only for transient errors). */
    fun retryFailed(agent: String) = act("retry", buildJsonObject { put("agent", agent) })

    /** The interrupted row's Continue: a short prompt to pick the turn back up. */
    fun continueTurn(agent: String) = act("continue", buildJsonObject { put("agent", agent) })

    /** [request] is always sent: the Mac rejects it with "That request is gone" if it was already answered (shown as a toast). */
    fun approve(agent: String, request: String, option: String? = null) =
        act("approve", buildJsonObject {
            put("agent", agent)
            put("request", request)
            option?.let { put("option", it) }
        })

    fun deny(agent: String, request: String) =
        act("deny", buildJsonObject {
            put("agent", agent)
            put("request", request)
        })

    fun archive(agent: String) = act("archive", buildJsonObject { put("agent", agent) }) { if (archivedLoaded) refreshArchived() }

    fun bookmark(agent: String, on: Boolean) {
        _archived.update { l -> l.map { if (it.id == agent) it.copy(bookmarked = on) else it } }
        act("bookmark", buildJsonObject { put("agent", agent); put("on", on) }) { if (archivedLoaded) refreshArchived() }
    }

    /** Pin to top (or unpin); the list moves the card at once, the Mac's agents event confirms it. */
    fun pin(agent: String, on: Boolean) {
        _agents.update { l -> l.map { if (it.id == agent) it.copy(pinned = on) else it } }
        act("pin", buildJsonObject { put("agent", agent); put("on", on) })
    }

    /** Mark as unread (an idle card back to Done) or as read. */
    fun markUnread(agent: String, on: Boolean) = act("unread", buildJsonObject { put("agent", agent); put("on", on) }) { r ->
        r?.decode<AgentResult>()?.agent?.let { c -> _agents.update { l -> l.map { if (it.id == c.id) c else it } } }
    }

    /** Snooze into Later (`until`: message, done, 1h, 3h, tomorrow, monday); the Mac's reply carries the card. */
    fun snooze(agent: String, until: String) = act("snooze", buildJsonObject { put("agent", agent); put("until", until) }) { r ->
        r?.decode<AgentResult>()?.agent?.let { c -> _agents.update { l -> l.map { if (it.id == c.id) c else it } } }
    }

    fun unsnooze(agent: String) = act("unsnooze", buildJsonObject { put("agent", agent) }) { r ->
        r?.decode<AgentResult>()?.agent?.let { c -> _agents.update { l -> l.map { if (it.id == c.id) c else it } } }
    }

    /** The context sheet's data (null on failure, which says why). */
    fun contextBreakdown(agent: String, done: (ContextBreakdown?) -> Unit) = remote({ c -> c.contextBreakdown(agent) }, done)

    private fun replaceCard(r: AgentResult?) {
        r?.agent?.let { c -> _agents.update { l -> l.map { if (it.id == c.id) c else it } } }
    }

    // /btw side questions: one card per agent, open until closed.
    data class BtwUi(val chat: BtwChat? = null, val past: List<BtwChat> = emptyList(), val showPast: Boolean = false)

    private val _btw = MutableStateFlow<Map<String, BtwUi>>(emptyMap())
    val btw: StateFlow<Map<String, BtwUi>> = _btw
    private val btwJobs = mutableMapOf<String, Job>()

    private fun btwUpdate(agent: String, f: (BtwUi) -> BtwUi) = _btw.update { m -> if (agent in m) m + (agent to f(m.getValue(agent))) else m }

    /** `/btw question`: continues the open chat while it has room, else starts a new one. The answer is polled in while it streams. */
    fun btwAsk(agent: String, text: String, done: (Boolean) -> Unit = {}) {
        val cur = _btw.value[agent]?.chat?.takeIf { btwContinues(it) }
        if (agent !in _btw.value) _btw.update { it + (agent to BtwUi()) }
        remote({ c -> c.btw(agent, text, cur?.id) }) { r ->
            val chat = r?.chat
            done(chat != null)
            if (chat != null) {
                btwUpdate(agent) { it.copy(chat = chat, showPast = false) }
                if (chat.answering) btwPoll(agent, chat.id)
            }
        }
    }

    private fun btwPoll(agent: String, id: String) {
        btwJobs[agent]?.cancel()
        btwJobs[agent] = viewModelScope.launch {
            var misses = 0
            while (true) {
                delay(1200)
                val c = try { client.btwGet(agent, id).chat } catch (e: Exception) { null }
                if (c == null) { if (++misses >= 5) { say("Lost the side answer"); break } else continue }
                misses = 0
                btwUpdate(agent) { if (it.chat?.id == id) it.copy(chat = c) else it }
                if (!c.answering) break
            }
        }
    }

    /** Opens the card (a bare `/btw`) with the agent's past chats. */
    fun btwOpen(agent: String) {
        if (agent !in _btw.value) _btw.update { it + (agent to BtwUi()) }
        btwPast(agent, show = _btw.value[agent]?.chat == null)
    }

    fun btwPast(agent: String, show: Boolean = true) = remote({ c -> c.btwList(agent) }) { r ->
        if (r != null) btwUpdate(agent) { it.copy(past = r.chats, showPast = show) }
    }

    fun btwShowPast(agent: String, show: Boolean) = btwUpdate(agent) { it.copy(showPast = show) }

    /** Reads an earlier chat; the next `/btw question` continues it. */
    fun btwPick(agent: String, chat: BtwChat) {
        btwUpdate(agent) { it.copy(chat = chat, showPast = false) }
        if (chat.answering) btwPoll(agent, chat.id)
    }

    fun btwNew(agent: String) {
        btwJobs.remove(agent)?.cancel()
        btwUpdate(agent) { it.copy(chat = null, showPast = false) }
    }

    fun btwClose(agent: String) {
        btwJobs.remove(agent)?.cancel()
        _btw.update { it - agent }
    }

    /** Whether the Mac lets this phone run `!` commands; null until asked. Only the Mac's Settings can change it. */
    private val _shellEnabled = MutableStateFlow<Boolean?>(null)
    val shellEnabled: StateFlow<Boolean?> = _shellEnabled

    fun refreshShell() {
        if (!connected) return
        viewModelScope.launch { _shellEnabled.value = try { client.shellStatus().enabled } catch (e: Exception) { _shellEnabled.value } }
    }

    /** Runs a `!command` on the Mac; [keep] holds the output for the next message instead of sending it as a turn. */
    fun shell(agent: String, text: String, keep: Boolean, done: (Boolean) -> Unit = {}) {
        if (!connected) return say("Not connected to the Mac").also { done(false) }
        viewModelScope.launch {
            try {
                client.shell(agent, text, keep)
                done(true)
            } catch (e: Exception) {
                if (e.message?.contains("off for this phone") == true) _shellEnabled.value = false
                say(e.message)
                done(false)
            }
        }
    }

    fun compact(agent: String) = remote({ c -> c.compact(agent) }) { if (it != null) { replaceCard(it); say("Compacting") } }

    fun compactUndo(agent: String, id: String, redo: Boolean) = remote({ c -> c.compactUndo(agent, id, redo) }) { replaceCard(it) }

    fun fork(agent: String) = act("fork", buildJsonObject { put("agent", agent) }) { if (it != null) say("Forked") }

    /** Starts an agent; shared images are sent as a first follow-up since `start` only takes text. */
    fun start(project: String, prompt: String, plan: Boolean, images: List<ImagePayload> = emptyList(), done: (String?) -> Unit) =
        act("start", buildJsonObject {
            put("project", project)
            put("prompt", prompt)
            if (plan) put("plan", true)
        }) { r ->
            val id = r?.decode<AgentResult>()?.agent?.id
            if (id != null && images.isNotEmpty()) send(id, "Attached image.", images)
            done(id)
        }

    /** Starts an agent with the full set of options (modes, plan-for-later, resume, ...). */
    fun startWith(params: StartParams, images: List<ImagePayload> = emptyList(), done: (String?) -> Unit) {
        if (!connected) return say("Not connected to the Mac").also { done(null) }
        viewModelScope.launch {
            val id = try {
                client.startAgent(params)?.id
            } catch (e: Exception) {
                say(e.message)
                null
            }
            if (id != null && images.isNotEmpty() && !params.planOnly) send(id, "Attached image.", images)
            done(id)
        }
    }

    // Quick ask

    private val _quickAsk = MutableStateFlow<QuickAsk?>(null)
    /** The one quick ask on the Agents tab; a follow-up replaces it. */
    val quickAsk: StateFlow<QuickAsk?> = _quickAsk
    /** The newest event seen, so one that beats the `quickask` reply isn't lost. */
    private var quickEvent: QuickAsk? = null
    private var quickHeard = 0L
    private var quickPoll: kotlinx.coroutines.Job? = null

    private fun onQuickAsk(q: QuickAsk) {
        quickEvent = q
        quickHeard = System.currentTimeMillis()
        _quickAsk.update { mergeQuickAsk(it, q) }
    }

    /** Takes a reply as the ask on screen, preferring a newer event for the same id, and watches it while busy. */
    private fun adoptQuickAsk(q: QuickAsk) {
        val newer = quickEvent?.takeIf { it.id == q.id && q.state == "working" }
        _quickAsk.update { cur -> if (cur?.id == q.id) mergeQuickAsk(cur, newer ?: q) else newer ?: q }
        quickHeard = System.currentTimeMillis()
        watchQuickAsk()
    }

    /** Events normally carry every change; if they stop while the Mac is busy, `quickask.read` fills in. */
    private fun watchQuickAsk() {
        if (quickPoll?.isActive == true) return
        quickPoll = viewModelScope.launch {
            while (_quickAsk.value?.busy == true) {
                kotlinx.coroutines.delay(4_000)
                val q = _quickAsk.value ?: break
                if (connected && System.currentTimeMillis() - quickHeard > 4_000) {
                    runCatching { client.quickAskRead(q.id) }.onSuccess { r -> quickHeard = System.currentTimeMillis(); _quickAsk.update { mergeQuickAsk(it, r) } }
                        // A dropped call just tries again; only a job the Mac no longer has ends it.
                        .onFailure { e ->
                            if (e.message?.contains("No such quick ask") == true && _quickAsk.value?.id == q.id) _quickAsk.value = q.copy(state = "failed", error = e.message)
                        }
                }
            }
        }
    }

    private suspend fun rereadQuickAsk() {
        val q = _quickAsk.value ?: return
        if (q.state == "started") return
        runCatching { client.quickAskRead(q.id) }
            .onSuccess { r -> _quickAsk.update { mergeQuickAsk(it, r) }; watchQuickAsk() }
            // Jobs are dropped after 30 minutes, or when the Mac restarted.
            .onFailure { e ->
                if (e.message?.contains("No such quick ask") != true) return@onFailure watchQuickAsk()
                if (_quickAsk.value?.id == q.id && q.busy) _quickAsk.value = q.copy(state = "failed", error = "The Mac no longer has this ask")
            }
    }

    /** Asks the Mac's helper; [previous] is an answered ask this follows up on. */
    fun quickAsk(text: String, previous: String? = null, done: (Boolean) -> Unit = {}) =
        remote({ c -> c.quickAsk(text, previous) }) { q -> if (q != null) adoptQuickAsk(q); done(q != null) }

    /** Turns the ask into an agent (the helper's pick for a task, a fresh pick otherwise). */
    fun quickAskAgent() {
        val q = _quickAsk.value ?: return
        _quickAsk.value = q.copy(state = "starting", error = null)
        remote({ c -> c.quickAskAgent(q.id) }) { r ->
            if (r != null) adoptQuickAsk(r) else if (_quickAsk.value?.id == q.id) _quickAsk.value = q
        }
    }

    /** Stops the ask on the Mac (unless it already became an agent) and clears the card. */
    fun dismissQuickAsk() {
        val q = _quickAsk.value ?: return
        _quickAsk.value = null
        quickEvent = null
        quickPoll?.cancel()
        if (q.state != "started" && connected) viewModelScope.launch { runCatching { client.quickAskCancel(q.id) } }
    }

    /** After the started agent was opened: the card has done its job. */
    fun clearQuickAsk() {
        _quickAsk.value = null
        quickEvent = null
    }

    fun toast(msg: String) = say(msg)

    /** Runs one remote call, reports a failure in the snackbar and then calls [done] with whether it worked. */
    fun <T> remote(block: suspend (RemoteClient) -> T, done: (T?) -> Unit = {}) {
        if (!connected) return say("Not connected to the Mac").also { done(null) }
        viewModelScope.launch {
            val r = try {
                block(client)
            } catch (e: Exception) {
                say(e.message)
                null
            }
            done(r)
        }
    }

    fun rename(agent: String, title: String) = remote({ c -> c.rename(agent, title) })

    fun tag(agent: String, tag: String) = remote({ c -> c.tag(agent, tag) })

    fun begin(agent: String, mode: String?) = remote({ c -> c.begin(agent, mode) })

    fun unarchive(id: String) = remote({ c -> c.unarchive(id) }) { if (it != null) refreshArchived() }

    fun deleteArchived(id: String) {
        _archived.update { l -> l.filter { it.id != id } }
        remote({ c -> c.deleteArchived(id) }) { refreshArchived() }
    }

    /** Cuts the conversation back to [entry]; [done] gets the user's text that was cut. */
    fun rewind(agent: String, entry: String, done: (String?) -> Unit) = remote({ c -> c.rewind(agent, entry) }, done)

    /** Edit ([edit]) or Remove a queued message; [done] gets the text to put back in the composer (Edit). */
    fun unqueue(agent: String, entry: String, edit: Boolean, done: (String?) -> Unit) =
        remote({ c -> c.unqueue(agent, entry, edit) }, done)

    fun forkHere(agent: String, entry: String) = remote({ c -> c.forkVersion(agent, entry) }) { if (it != null) say("Forked into a new version") }

    fun forkToCard(agent: String, entry: String?, done: () -> Unit = {}) = remote({ c -> c.forkCard(agent, entry) }) {
        if (it != null) say("Forked to a new card")
        done()
    }

    fun versions(agent: String, done: (List<VersionItem>?) -> Unit) = remote({ c -> c.versions(agent) }, done)

    fun switchVersion(agent: String, version: String, done: (List<VersionItem>?) -> Unit) = remote({ c -> c.switchVersion(agent, version) }, done)

    fun branch(agent: String, done: (List<VersionItem>?) -> Unit) = remote({ c -> c.branch(agent) }, done)

    /** The chat rendered by the Mac as one markdown or HTML file. */
    fun exportChat(agent: String, choice: ExportChoice, done: (ExportResult?) -> Unit) = remote({ c -> c.exportChat(agent, choice) }, done)

    fun summarize(agent: String, entry: String) = remote({ c -> c.summarize(agent, entry) }) { if (it != null) say("Summarizing") }

    fun saveSchedule(originalName: String?, draft: ScheduleDraft, done: (Boolean) -> Unit) {
        val originalProject = _schedules.value.firstOrNull { it.name == originalName }?.project
        saveScheduleWith(originalName, draft, originalProject, done)
    }

    private fun saveScheduleWith(originalName: String?, draft: ScheduleDraft, originalProject: String?, done: (Boolean) -> Unit) =
        remote({ c -> if (originalName == null) c.scheduleAdd(draft) else c.scheduleEdit(originalName, draft, originalProject) }) {
            done(it != null)
            if (it != null) refreshSchedules()
        }

    fun deleteSchedule(name: String) = remote({ c -> c.scheduleRemove(name) }) { refreshSchedules() }

    private val _drafts = MutableStateFlow(0)
    val drafts: StateFlow<Int> = _drafts

    fun refreshDrafts(agent: String) {
        if (!connected) return
        viewModelScope.launch { runCatching { _drafts.value = draftCount(client.reviewComments(agent)) } }
    }

    fun setDrafts(n: Int) {
        _drafts.value = n
    }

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

    /** Pairs and adds the instance (named [instanceName] when given), making it the active one. */
    fun pair(
        base: String?, code: String, name: String, node: String? = null, instanceName: String = "", debug: Boolean = false,
        done: (String?) -> Unit,
    ) {
        viewModelScope.launch {
            try {
                client.pair(base, code, name, node, debug)
                if (instanceName.isNotBlank()) prefs.instances.value.activeId?.let { prefs.rename(it, instanceName) }
                clearInstanceState()
                done(null)
            } catch (e: Exception) {
                done(e.message ?: "Pairing failed")
            }
        }
    }

    /** What the Mac sent belongs to one instance, so none of it may outlive a switch. */
    private fun clearInstanceState() {
        _agents.value = emptyList()
        _snapshotAt.value = null
        saveJob?.cancel()
        loadSnapshot()
        _archived.value = emptyList()
        _schedules.value = emptyList()
        _quick.value = emptyList()
        clearQuickAsk()
        archivedLoaded = false
        dashy.board.reset()
        closeThread()
    }

    /** Makes [id] the active instance and reconnects to it. */
    fun switchTo(id: String) {
        if (id == prefs.instances.value.activeId) return
        prefs.switchTo(id)
        clearInstanceState()
        client.reload()
        if (settings.value.stayConnected) ConnectionService.sync(app, true)
    }

    fun renameInstance(id: String, name: String) = prefs.rename(id, name)

    /** Forgets the active instance; another saved one takes over, or the phone goes back to pairing. */
    fun forget() {
        prefs.instances.value.activeId?.let { snapshots.delete(it) }
        client.forget()
        clearInstanceState()
        if (prefs.token == null) {
            prefs.update { it.copy(stayConnected = false) }
            ConnectionService.sync(app, false)
        }
    }

    /** Forgets any saved instance, active or not. */
    fun forget(id: String) {
        if (id == prefs.instances.value.activeId) forget() else { snapshots.delete(id); prefs.forget(id) }
    }

    // Images

    private val imageCache = object : android.util.LruCache<String, Bitmap>(24 shl 20) {
        override fun sizeOf(key: String, value: Bitmap) = value.byteCount
    }
    private val web by lazy { okhttp3.OkHttpClient.Builder().callTimeout(30, java.util.concurrent.TimeUnit.SECONDS).build() }

    /**
     * A markdown image: an https URL, or a file on the Mac read with `fs.read raw` from [agent]'s repository
     * (absolute paths must be inside it). Null with [MdImageResult.error] set when it can't be shown.
     */
    suspend fun loadImage(agent: String?, src: String): MdImageResult = withContext(Dispatchers.IO) {
        val key = "${agent.orEmpty()}|$src"
        imageCache.get(key)?.let { return@withContext MdImageResult(it) }
        val source = imageSource(src) ?: return@withContext MdImageResult(error = "Unsupported image source")
        val bytes: ByteArray = try {
            when (source) {
                is ImageSource.Web -> web.newCall(okhttp3.Request.Builder().url(source.url).build()).execute().use { r ->
                    if (!r.isSuccessful) return@withContext MdImageResult(error = "HTTP ${r.code}")
                    val body = r.body ?: return@withContext MdImageResult(error = "Empty response")
                    if (body.contentLength() > 10 shl 20) return@withContext MdImageResult(error = "Image over 10 MB")
                    body.bytes()
                }
                is ImageSource.MacFile -> {
                    if (!connected) return@withContext MdImageResult(error = "Not connected")
                    // The agent's repositories first; any other image on the Mac (a screenshot, /tmp) through fs.image.
                    val inRepo = agent?.let { readMacFile(it, source.path) }
                    val absolute = source.path.startsWith("/") || source.path.startsWith("~/")
                    val f = inRepo ?: when {
                        absolute -> try { client.fsImage(source.path) } catch (e: Exception) { return@withContext MdImageResult(error = e.message ?: "Could not load") }
                        agent == null -> return@withContext MdImageResult(error = "Relative images need an agent")
                        else -> return@withContext MdImageResult(error = "Not found in the agent's repository")
                    }
                    if (f.tooLarge) return@withContext MdImageResult(error = "Image too large")
                    f.data?.let { Base64.decode(it, Base64.DEFAULT) } ?: return@withContext MdImageResult(error = "Not readable")
                }
            }
        } catch (e: Exception) {
            return@withContext MdImageResult(error = e.message ?: "Could not load")
        }
        val bmp = decodeBounded(bytes) ?: return@withContext MdImageResult(error = "Not an image")
        imageCache.put(key, bmp)
        MdImageResult(bmp)
    }

    /** Reads [path] through the agent's own folder first, then through whichever of its repositories holds it. */
    private suspend fun readMacFile(agent: String, path: String, raw: Boolean = true): FsFile? {
        val cwd = _agents.value.firstOrNull { it.id == agent }?.cwd
        repoRelative(path, cwd)?.let { rel -> runCatching { return client.fsRead(agent, null, rel, raw = raw) } }
        if (!path.startsWith("/")) return null
        val repos = runCatching { client.reviewRepos(agent) }.getOrNull().orEmpty()
        for (r in repos.sortedByDescending { it.root.length }) {
            val rel = repoRelative(path, r.root) ?: continue
            return runCatching { client.fsRead(agent, r.root, rel, raw = raw) }.getOrNull()
        }
        return null
    }
    private fun decodeBounded(bytes: ByteArray): Bitmap? {
        val o = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, o)
        if (o.outWidth <= 0) return null
        var sample = 1
        while (maxOf(o.outWidth, o.outHeight) / sample > 2400) sample *= 2
        return BitmapFactory.decodeByteArray(bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample })
    }

    /** Reads any picked file as an attachment (the Mac accepts up to 10 MB); null, with a toast, if it is too big or unreadable. */
    suspend fun encodeFile(uri: Uri): ImagePayload? = withContext(Dispatchers.IO) {
        val cr = app.contentResolver
        val name = cr.query(uri, arrayOf(android.provider.OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        } ?: uri.lastPathSegment ?: "file"
        val max = 10 shl 20
        val bytes = runCatching {
            cr.openInputStream(uri)!!.use { s ->
                val out = ByteArrayOutputStream()
                val buf = ByteArray(64 * 1024)
                while (true) {
                    val n = s.read(buf)
                    if (n < 0) break
                    out.write(buf, 0, n)
                    if (out.size() > max) return@use null
                }
                out.toByteArray()
            }
        }.getOrNull()
        if (bytes == null) { say("$name is over 10 MB or unreadable"); return@withContext null }
        ImagePayload(cr.getType(uri) ?: "application/octet-stream", Base64.encodeToString(bytes, Base64.NO_WRAP), name)
    }

    suspend fun encodeImage(uri: Uri): Pair<ImagePayload, Bitmap>? = withContext(Dispatchers.Default) {
        val cr = app.contentResolver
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
