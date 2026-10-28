package dev.meain.dashy.ui

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.FloatingActionButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.collectAsState
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.meain.dashy.AgentCard
import dev.meain.dashy.ConnectionState
import dev.meain.dashy.DashyViewModel

private fun needsYou(a: AgentCard) = a.state == "needs-you" || a.state == "error"
private fun working(a: AgentCard) = a.state in setOf("working", "starting", "background")
private fun doneState(a: AgentCard) = a.state == "done"
private fun idle(a: AgentCard) = !needsYou(a) && !working(a) && !doneState(a)

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun HomeScreen(vm: DashyViewModel, snackbar: SnackbarHostState, onOpen: (String) -> Unit, onNew: () -> Unit, onSettings: () -> Unit) {
    val agents by vm.agents.collectAsState()
    val conn by vm.connection.collectAsState()
    val host by vm.hostName.collectAsState()
    val enabled = conn is ConnectionState.Connected
    var filter by remember { mutableStateOf("all") }

    val need = agents.filter(::needsYou)
    val work = agents.filter(::working)
    val done = agents.filter(::doneState)
    val idl = agents.filter(::idle)

    Scaffold(
        containerColor = DC.bg,
        snackbarHost = { SnackbarHost(snackbar) },
        topBar = {
            Column {
                TopAppBar(
                    title = {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text("Dashy", fontWeight = FontWeight.Bold)
                            if (need.isNotEmpty()) {
                                Spacer(Modifier.width(8.dp))
                                Box(Modifier.clip(CircleShape).background(DC.need).padding(horizontal = 8.dp, vertical = 1.dp)) {
                                    Text("${need.size}", color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.Bold)
                                }
                            }
                        }
                    },
                    actions = { IconButton(onSettings) { Icon(Icons.Default.Settings, "Settings") } },
                    colors = TopAppBarDefaults.topAppBarColors(containerColor = DC.bg),
                )
                ConnectionStrip(conn, host)
            }
        },
        floatingActionButton = {
            FloatingActionButton(onClick = { if (enabled) onNew() }, containerColor = if (enabled) DC.accent else DC.faint, contentColor = Color.White) {
                Icon(Icons.Default.Add, "New agent")
            }
        },
    ) { pad ->
        Column(Modifier.padding(pad).fillMaxSize()) {
            Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp, vertical = 4.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                listOf(
                    "all" to "All ${agents.size}", "need" to "Needs you ${need.size}", "work" to "Working ${work.size}",
                    "done" to "Done ${done.size}", "idle" to "Idle ${idl.size}",
                ).forEach { (k, label) ->
                    FilterChip(selected = filter == k, onClick = { filter = k }, label = { Text(label) })
                }
            }
            val show = { k: String -> filter == "all" || filter == k }
            LazyColumn(contentPadding = PaddingValues(12.dp, 4.dp, 12.dp, 88.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                if (agents.isEmpty()) {
                    item {
                        Text(
                            if (enabled) "No agents yet. Tap + to start one." else "Waiting for the Mac…",
                            color = DC.muted, modifier = Modifier.padding(24.dp),
                        )
                    }
                }
                if (show("need") && need.isNotEmpty()) {
                    item { Section("Needs you") }
                    items(need, key = { "n" + it.id }) { NeedsYouCard(it, vm, enabled, onOpen) }
                }
                if (show("work") && work.isNotEmpty()) {
                    item { Section("Working") }
                    items(work, key = { "w" + it.id }) { CompactRow(it, vm, enabled, onOpen) }
                }
                if (show("done") && done.isNotEmpty()) {
                    item { Section("Done") }
                    items(done, key = { "d" + it.id }) { CompactRow(it, vm, enabled, onOpen) }
                }
                if (show("idle") && idl.isNotEmpty()) {
                    item { Section("Idle") }
                    items(idl, key = { "i" + it.id }) { CompactRow(it, vm, enabled, onOpen) }
                }
            }
        }
    }
}

@Composable
private fun Section(title: String) {
    Text(title.uppercase(), fontSize = 11.sp, fontWeight = FontWeight.Bold, color = DC.faint, modifier = Modifier.padding(start = 2.dp, top = 8.dp))
}

@Composable
private fun AgentMenu(a: AgentCard, vm: DashyViewModel, enabled: Boolean) {
    var open by remember { mutableStateOf(false) }
    Box {
        IconButton(onClick = { open = true }, modifier = Modifier.size(32.dp)) {
            Icon(Icons.Default.MoreVert, "More", tint = DC.faint)
        }
        DropdownMenu(open, { open = false }) {
            DropdownMenuItem(text = { Text(if (a.bookmarked) "Remove bookmark" else "Bookmark") }, enabled = enabled, onClick = { open = false; vm.bookmark(a.id, !a.bookmarked) })
            DropdownMenuItem(text = { Text("Fork") }, enabled = enabled, onClick = { open = false; vm.fork(a.id) })
            DropdownMenuItem(text = { Text("Archive") }, enabled = enabled, onClick = { open = false; vm.archive(a.id) })
        }
    }
}

@Composable
private fun NeedsYouCard(a: AgentCard, vm: DashyViewModel, enabled: Boolean, onOpen: (String) -> Unit) {
    val isErr = a.state == "error"
    Column(
        Modifier.fillMaxWidth().card(if (isErr) DC.err else DC.need, 2).padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(Modifier.clickable { onOpen(a.id) }, verticalAlignment = Alignment.CenterVertically) {
            StateDot(a.state)
            Spacer(Modifier.width(8.dp))
            Column(Modifier.weight(1f)) {
                Text(a.title.ifBlank { "Untitled" }, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(listOfNotNull(a.project.takeIf { it.isNotBlank() }, relTime(a.updated).takeIf { it.isNotBlank() }).joinToString(" · "), fontSize = 12.sp, color = DC.muted)
            }
            AgentMenu(a, vm, enabled)
        }
        val req = a.pendingRequests.firstOrNull()
        when {
            req != null -> RequestPanel(
                req, enabled,
                onApprove = { vm.approve(a.id, req.id, it) },
                onDeny = { vm.deny(a.id, req.id) },
                onAnswer = { vm.send(a.id, it) },
                more = a.pendingRequests.size - 1,
            )
            isErr -> Text(a.error ?: a.activity.ifBlank { "Error" }, color = DC.err, fontSize = 13.sp, maxLines = 3, overflow = TextOverflow.Ellipsis)
            else -> Text(a.activity.ifBlank { "Waiting for you" }, color = DC.muted, fontSize = 13.sp)
        }
    }
}

@Composable
private fun CompactRow(a: AgentCard, vm: DashyViewModel, enabled: Boolean, onOpen: (String) -> Unit) {
    Row(
        Modifier.fillMaxWidth().card().clickable { onOpen(a.id) }.padding(start = 12.dp, top = 8.dp, bottom = 8.dp, end = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        StateDot(a.state)
        Spacer(Modifier.width(10.dp))
        Column(Modifier.weight(1f)) {
            Text(a.title.ifBlank { "Untitled" }, fontWeight = FontWeight.SemiBold, fontSize = 14.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            val sub = if (working(a)) a.activity.ifBlank { a.lastMessage.orEmpty() } else a.lastMessage?.takeIf { it.isNotBlank() } ?: a.activity
            if (sub.isNotBlank()) Text(sub.lines().first(), fontSize = 12.sp, color = DC.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        Text(relTime(a.updated), fontSize = 11.sp, color = DC.faint)
        AgentMenu(a, vm, enabled)
    }
}
