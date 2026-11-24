package dev.meain.dashy

import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/**
 * The board list and unread count, shared by the UI and the notifier. The Mac sends no board events, so it is
 * polled: every 8 s while Home or the board is on screen, and once a minute in the background while the
 * foreground service keeps the socket and alerts are on (only to notify about new decisions).
 */
class BoardStore(private val app: DashyApp) {
    private val _list = MutableStateFlow<List<BoardLine>>(emptyList())
    val list: StateFlow<List<BoardLine>> = _list
    private val _unread = MutableStateFlow(0)
    val unread: StateFlow<Int> = _unread
    private var watchers = 0
    private val tracker = BoardTracker()
    private val kick = Channel<Unit>(Channel.CONFLATED)

    private val visible get() = watchers > 0 && app.foreground

    fun start() {
        app.scope.launch {
            app.client.state.map { it is ConnectionState.Connected }.distinctUntilChanged().collect { if (it) kick() }
        }
        app.scope.launch {
            while (true) {
                val connected = app.client.state.value is ConnectionState.Connected
                val background = app.serviceOn && app.prefs.settings.value.alerts
                if (connected && (visible || background)) refresh()
                withTimeoutOrNull(if (visible) 8_000L else 60_000L) { kick.receive() }
            }
        }
    }

    /** Call from a screen that shows the board or its badge; the returned function stops watching. */
    fun watch(): () -> Unit {
        watchers++
        kick()
        var done = false
        return { if (!done) { done = true; watchers-- } }
    }

    fun kick() {
        kick.trySend(Unit)
    }

    /** A different Mac: nothing from the old board may show or count as seen. */
    fun reset() {
        _list.value = emptyList()
        _unread.value = 0
        tracker.reset()
        kick()
    }

    private suspend fun refresh() {
        val r = runCatching { app.client.board() }.getOrNull() ?: return
        _list.value = r.board
        _unread.value = r.unread
        val fresh = tracker.newDecisions(r.board)
        if (fresh.isEmpty() || app.foreground) return
        for (line in fresh) {
            // Only a decision the user can answer with a button is worth a buzz.
            val e = runCatching { app.client.boardRead(line.id) }.getOrNull() ?: continue
            if (e.buttons.isNotEmpty()) app.notifier.boardDecision(e)
        }
    }
}
