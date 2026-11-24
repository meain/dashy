package dev.meain.dashy.ui

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.meain.dashy.BoardEntry
import dev.meain.dashy.BoardLine
import dev.meain.dashy.ConnectionState
import dev.meain.dashy.DashyViewModel
import dev.meain.dashy.boardMark
import dev.meain.dashy.boardRead
import dev.meain.dashy.boardReply
import dev.meain.dashy.boardReplyHint
import dev.meain.dashy.relPast
import kotlinx.coroutines.delay

/** Keeps the board polled while the calling screen is on screen. */
@Composable
fun WatchBoard(vm: DashyViewModel) {
    DisposableEffect(Unit) {
        val stop = vm.watchBoard()
        onDispose { stop() }
    }
}

@Composable
private fun KindPill(kind: String) {
    when (kind) {
        "decision" -> Pill("decision", DC.accent)
        "alert" -> Pill("alert", DC.err)
        else -> {}
    }
}

/** The board as a page: newest activity first, unread marked, done dimmed. */
@Composable
fun BoardScreen(vm: DashyViewModel, snackbar: SnackbarHostState, onOpen: (String) -> Unit, onBack: () -> Unit) {
    WatchBoard(vm)
    val list by vm.board.collectAsState()
    val conn by vm.connection.collectAsState()
    val enabled = conn is ConnectionState.Connected
    var showDone by rememberSaveable { mutableStateOf(true) }
    val shown = list.filter { showDone || !it.done }
    Page("Board", snackbar, onBack, vm) { pad ->
        LazyColumn(Modifier.padding(pad).fillMaxSize(), contentPadding = PaddingValues(12.dp, 4.dp, 12.dp, 24.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            item(key = "filters") {
                Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                    Text(
                        if (showDone) "Hide done" else "Show done", fontSize = 13.sp, color = DC.accent,
                        modifier = Modifier.clickable { showDone = !showDone }.padding(vertical = 6.dp),
                    )
                }
            }
            if (shown.isEmpty()) item(key = "empty") {
                Text(if (enabled) "Nothing on the board." else "Waiting for the Mac…", color = DC.muted, modifier = Modifier.padding(24.dp))
            }
            items(shown, key = { it.id }) { e ->
                BoardRow(e, enabled, { onOpen(e.id) }) {
                    vm.remote({ it.boardMark(e.id, done = true, unread = false) }) { vm.boardChanged() }
                }
            }
        }
    }
}

@Composable
private fun BoardRow(e: BoardLine, enabled: Boolean, onOpen: () -> Unit, onDone: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().card(if (e.unread) DC.accent else DC.line).clickable(onClick = onOpen)
            .alpha(if (e.done) 0.5f else 1f).padding(start = 10.dp, top = 10.dp, bottom = 10.dp, end = 4.dp),
        verticalAlignment = Alignment.Top,
    ) {
        Box(Modifier.padding(top = 6.dp).size(8.dp).clip(CircleShape).background(if (e.unread) DC.accent else Color.Transparent))
        Spacer(Modifier.width(8.dp))
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    e.title.ifBlank { "Untitled" }, fontWeight = if (e.unread) FontWeight.Bold else FontWeight.SemiBold,
                    maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false),
                )
                Spacer(Modifier.width(6.dp))
                Text(relPast(e.posted).orEmpty(), fontSize = 11.sp, color = DC.faint, maxLines = 1)
            }
            if (e.summary.isNotBlank()) Text(e.summary, fontSize = 13.sp, color = DC.muted, maxLines = 2, overflow = TextOverflow.Ellipsis)
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                val src = e.source.substringBefore(" · ")
                if (src.isNotBlank()) Text(src, fontSize = 11.sp, color = DC.faint, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                KindPill(e.kind)
                if (e.replies > 0) Text(if (e.replies == 1) "1 reply" else "${e.replies} replies", fontSize = 11.sp, color = DC.muted)
                if (e.done) Text("done", fontSize = 11.sp, color = DC.muted)
            }
        }
        if (!e.done) TextButton(onDone, enabled = enabled) { Text("Done", fontSize = 13.sp) }
    }
}

/** One entry: the body, its links, decision buttons, the thread, a reply box, and done or unread. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun BoardEntryScreen(vm: DashyViewModel, id: String, snackbar: SnackbarHostState, onBack: () -> Unit) {
    WatchBoard(vm)
    val ctx = LocalContext.current
    val conn by vm.connection.collectAsState()
    val enabled = conn is ConnectionState.Connected
    var entry by remember(id) { mutableStateOf<BoardEntry?>(null) }
    var error by remember(id) { mutableStateOf<String?>(null) }
    var reply by rememberSaveable(id) { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var tick by remember { mutableStateOf(0) }

    fun load() {
        vm.remote({ it.boardRead(id) }) { e ->
            if (e == null) { if (entry == null) error = "That entry is gone." ; return@remote }
            entry = e
            error = null
            // Opening it is reading it, so the dot clears.
            if (e.status == "unread") vm.remote({ it.boardMark(id, unread = false) }) { vm.boardChanged() }
        }
    }
    // Reload while open, so the agent's answer shows up without leaving the page.
    LaunchedEffect(id, enabled, tick) {
        if (!enabled) return@LaunchedEffect
        load()
        while (true) { delay(8_000); load() }
    }
    fun say(text: String) {
        if (text.isBlank() || busy) return
        busy = true
        vm.remote({ it.boardReply(id, text) }) { ok ->
            busy = false
            if (ok != null) { reply = ""; tick++; vm.boardChanged() }
        }
    }

    Page(entry?.title?.ifBlank { null } ?: "Board", snackbar, onBack, vm) { pad ->
        val e = entry
        Column(Modifier.padding(pad).fillMaxSize().imePadding()) {
            Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                if (e == null) {
                    Text(error ?: if (enabled) "Loading…" else "Waiting for the Mac…", color = DC.muted)
                    return@Column
                }
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(listOfNotNull(e.source.substringBefore(" · ").ifBlank { null }, relPast(e.posted)).joinToString(" · "), fontSize = 12.sp, color = DC.muted)
                    KindPill(e.kind)
                    if (e.done) Pill("done", DC.faint)
                }
                MarkdownText(e.body.ifBlank { e.summary })
                if (e.links.isNotEmpty()) FlowRow(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    e.links.forEach { l ->
                        Text(
                            l.removePrefix("https://").removePrefix("http://"), fontSize = 13.sp, color = DC.accent, maxLines = 1, overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.clickable { runCatching { ctx.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(l)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) } }.padding(vertical = 4.dp),
                        )
                    }
                }
                if (e.buttons.isNotEmpty()) FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    e.buttons.forEachIndexed { i, b ->
                        if (i == 0) Button({ say(b.text) }, enabled = enabled && !busy, shape = RoundedCornerShape(12.dp)) { Text(b.label) }
                        else OutlinedButton({ say(b.text) }, enabled = enabled && !busy, shape = RoundedCornerShape(12.dp)) { Text(b.label) }
                    }
                }
                if (e.thread.isNotEmpty()) Section("Thread · ${e.thread.size}")
                e.thread.forEach { t ->
                    val mine = t.author == "user"
                    Column(
                        Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(if (mine) DC.chip else DC.card).padding(10.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        Text((if (mine) "You" else "Agent") + (relPast(t.date)?.let { " · $it" } ?: ""), fontSize = 11.sp, color = DC.faint, fontWeight = FontWeight.Bold)
                        MarkdownText(t.text)
                    }
                }
                if (e.thread.lastOrNull()?.author == "user" && e.poster != "gone") Text("The agent is answering…", fontSize = 13.sp, color = DC.muted)
            }
            if (e != null) Column(Modifier.fillMaxWidth().background(DC.card).padding(horizontal = 12.dp, vertical = 6.dp)) {
                PlainField(reply, { reply = it }, Modifier.fillMaxWidth(), placeholder = boardReplyHint(e.poster) + "…", singleLine = false, maxLines = 5, enabled = enabled)
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    TextButton({
                        vm.remote({ it.boardMark(id, done = !e.done, unread = false) }) { ok ->
                            vm.boardChanged()
                            if (ok != null) { if (!e.done) onBack() else tick++ }
                        }
                    }, enabled = enabled) { Text(if (e.done) "Reopen" else "Mark done") }
                    TextButton({
                        vm.remote({ it.boardMark(id, unread = true) }) { ok -> vm.boardChanged(); if (ok != null) onBack() }
                    }, enabled = enabled && !e.done) { Text("Mark unread") }
                    Spacer(Modifier.weight(1f))
                    Button({ say(reply.trim()) }, enabled = enabled && !busy && reply.isNotBlank(), shape = RoundedCornerShape(12.dp), modifier = Modifier.height(40.dp)) { Text("Send") }
                }
            }
        }
    }
}
