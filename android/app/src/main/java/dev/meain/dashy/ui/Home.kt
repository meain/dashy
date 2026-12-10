package dev.meain.dashy.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.offset
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.withStyle
import dev.meain.dashy.formatCost
import dev.meain.dashy.relFuture
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Archive
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.filled.Forum
import androidx.compose.material.icons.filled.Mail
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Schedule
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.Star
import androidx.compose.material3.Badge
import androidx.compose.material3.BadgedBox
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.ExtendedFloatingActionButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationBarItemDefaults
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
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
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.meain.dashy.AgentCard
import dev.meain.dashy.ConnectionState
import dev.meain.dashy.DashyViewModel
import dev.meain.dashy.ValueName
import dev.meain.dashy.AgentSort
import dev.meain.dashy.agentBucket
import dev.meain.dashy.filterAgents
import dev.meain.dashy.sectionAgents
import dev.meain.dashy.splitLater
import dev.meain.dashy.startOptions
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.OutlinedButton

private fun needsYou(a: AgentCard) = a.state == "needs-you" || a.state == "error"
private fun working(a: AgentCard) = a.state in setOf("working", "starting", "background")

private enum class Tab(val label: String, val icon: ImageVector) {
    Agents("Agents", Icons.Default.Forum),
    Schedules("Schedules", Icons.Default.Schedule),
    Notes("Notes", Icons.Default.Edit),
    Library("Library", Icons.Default.Folder),
}

/** Saved and Archived share the Library tab behind a two-way switch. */
private enum class LibraryPane(val label: String) { Saved("Saved"), Archived("Archived") }

@Composable
internal fun Segmented(labels: List<String>, selected: Int, onSelect: (Int) -> Unit) {
    // Plain text tabs with an underline on the selected one, not a pill.
    Row(Modifier.padding(horizontal = 12.dp).fillMaxWidth().horizontalScroll(rememberScrollState())) {
        labels.forEachIndexed { i, label ->
            val on = i == selected
            Column(Modifier.clickable { onSelect(i) }.padding(horizontal = 12.dp, vertical = 6.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                Text(label, fontSize = 14.sp, fontWeight = if (on) FontWeight.Bold else FontWeight.Normal, color = if (on) DC.accent else DC.muted)
                Box(Modifier.padding(top = 4.dp).height(2.dp).fillMaxWidth().background(if (on) DC.accent else Color.Transparent))
            }
        }
    }
}

@Composable
private fun LibraryTab(vm: DashyViewModel, enabled: Boolean, onOpen: (String) -> Unit) {
    var pane by rememberSaveable { mutableStateOf(LibraryPane.Saved) }
    Column(Modifier.fillMaxSize()) {
        Segmented(LibraryPane.entries.map { it.label }, pane.ordinal) { pane = LibraryPane.entries[it] }
        when (pane) {
            LibraryPane.Saved -> SavedTab(vm, enabled, onOpen)
            LibraryPane.Archived -> ArchivedTab(vm, enabled)
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MainScreen(vm: DashyViewModel, snackbar: SnackbarHostState, onOpen: (String) -> Unit, onNew: () -> Unit, onSettings: () -> Unit, onSchedule: (String?) -> Unit = {}, onNote: (String?) -> Unit = {}, onAddInstance: () -> Unit = {}, onBoard: () -> Unit = {}) {
    WatchBoard(vm)
    val boardUnread by vm.boardUnread.collectAsState()
    val agents by vm.agents.collectAsState()
    val conn by vm.connection.collectAsState()
    val host by vm.hostName.collectAsState()
    val instances by vm.instances.collectAsState()
    val debug = instances.active?.debug == true
    var switcher by rememberSaveable { mutableStateOf(false) }
    val enabled = conn is ConnectionState.Connected
    var tab by rememberSaveable { mutableStateOf(Tab.Agents) }
    var searching by rememberSaveable { mutableStateOf(false) }
    var query by rememberSaveable { mutableStateOf("") }
    val needCount = agents.count(::needsYou)

    Scaffold(
        containerColor = DC.bg,
        snackbarHost = { SnackbarHost(snackbar) },
        topBar = {
            Column {
                TopAppBar(
                    title = {
                        if (searching && tab == Tab.Agents) {
                            val focus = remember { FocusRequester() }
                            LaunchedEffect(Unit) { focus.requestFocus() }
                            PlainField(
                                query, { query = it }, Modifier.fillMaxWidth(), placeholder = "Title, project or message",
                                icon = Icons.Default.Search, clearable = true, focusRequester = focus,
                            )
                        } else {
                            Column {
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Text(tab.label, fontWeight = FontWeight.Bold)
                                    if (debug) { Spacer(Modifier.width(8.dp)); DebugBadge() }
                                }
                                // The connection is a dot beside the Mac's name; a banner only shows when it is down.
                                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.clip(RoundedCornerShape(99.dp)).clickable { switcher = true }.padding(end = 6.dp)) {
                                    val dot = when (conn) {
                                        is ConnectionState.Connected -> DC.work
                                        is ConnectionState.Connecting, is ConnectionState.Reconnecting -> DC.need
                                        else -> DC.faint
                                    }
                                    Box(Modifier.size(7.dp).clip(CircleShape).background(dot))
                                    Spacer(Modifier.width(5.dp))
                                    Text(host ?: "Mac", fontSize = 11.sp, color = DC.muted, fontWeight = FontWeight.Normal, maxLines = 1)
                                    Text(" ▾", fontSize = 11.sp, color = DC.muted)
                                }
                            }
                        }
                    },
                    actions = {
                        if (tab == Tab.Agents && !searching) IconButton(onBoard) {
                            if (boardUnread > 0) BadgedBox({ Badge(containerColor = DC.accent) { Text("$boardUnread") } }) { Icon(Icons.Default.Mail, "Board, $boardUnread unread") }
                            else Icon(Icons.Default.Mail, "Board")
                        }
                        if (tab == Tab.Agents) IconButton({ searching = !searching; if (!searching) query = "" }) {
                            Icon(if (searching) Icons.Default.Close else Icons.Default.Search, if (searching) "Close search" else "Search")
                        }
                        IconButton(onSettings) { Icon(Icons.Default.Settings, "Settings") }
                    },
                    colors = TopAppBarDefaults.topAppBarColors(containerColor = DC.bg),
                )
                // On the Agents tab with a list to show, the offline banner says it (with Retry) instead.
                if (!(tab == Tab.Agents && agents.isNotEmpty())) ConnectionStrip(conn, host)
            }
        },
        bottomBar = {
            NavigationBar(containerColor = DC.card) {
                Tab.entries.forEach { t ->
                    NavigationBarItem(
                        selected = tab == t, onClick = { tab = t },
                        icon = {
                            if (t == Tab.Agents && needCount > 0) BadgedBox({ Badge(containerColor = DC.need) { Text("$needCount") } }) { Icon(t.icon, t.label) }
                            else Icon(t.icon, t.label)
                        },
                        label = { Text(t.label, fontSize = 11.sp) },
                        colors = NavigationBarItemDefaults.colors(selectedIconColor = DC.accent, selectedTextColor = DC.accent, indicatorColor = DC.chip, unselectedIconColor = DC.muted, unselectedTextColor = DC.muted),
                    )
                }
            }
        },
        floatingActionButton = {
            if (tab == Tab.Agents || tab == Tab.Schedules || tab == Tab.Notes) ExtendedFloatingActionButton(
                onClick = { if (enabled) { when (tab) { Tab.Agents -> onNew(); Tab.Notes -> onNote(null); else -> onSchedule(null) } } },
                containerColor = if (enabled) DC.accent else DC.faint, contentColor = Color.White,
                icon = { Icon(Icons.Default.Add, null) },
                text = { Text(if (tab == Tab.Notes) "Note" else "New", fontWeight = FontWeight.Bold) },
            )
        },
    ) { pad ->
        if (switcher) InstanceSwitcherSheet(vm, { switcher = false }, onAddInstance, onSettings)
        Box(Modifier.padding(pad).fillMaxSize()) {
            when (tab) {
                Tab.Agents -> AgentsTab(vm, enabled, if (searching) query else "", onOpen)
                Tab.Schedules -> SchedulesTab(vm, enabled, onSchedule)
                Tab.Notes -> NotesTab(vm, enabled) { onNote(it) }
                Tab.Library -> LibraryTab(vm, enabled, onOpen)
            }
        }
    }
}

/** "Mac unreachable · last seen 12 min ago" with Retry, over the last list seen. */
@Composable
private fun OfflineBanner(vm: DashyViewModel) {
    val conn by vm.connection.collectAsState()
    var now by remember { mutableStateOf(System.currentTimeMillis()) }
    LaunchedEffect(Unit) { while (true) { kotlinx.coroutines.delay(30_000); now = System.currentTimeMillis() } }
    val seen = vm.lastSeen()
    val head = when (conn) {
        is ConnectionState.Unreachable -> "Mac unreachable"
        is ConnectionState.Reconnecting -> "Reconnecting…"
        else -> "Connecting…"
    }
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 4.dp).card(DC.need).background(DC.needBg).padding(start = 12.dp, end = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f).padding(vertical = 8.dp)) {
            Text(head, fontWeight = FontWeight.SemiBold, fontSize = 14.sp, color = DC.text)
            Text("Showing the last list" + (seen?.let { " · last seen " + dev.meain.dashy.agoText(it, now) } ?: ""), fontSize = 12.sp, color = DC.muted)
        }
        androidx.compose.material3.TextButton({ vm.retry() }) { Text("Retry") }
    }
}

/** A small "Label: value ▾" text that opens a menu of choices. */
@Composable
private fun TextMenu(label: String, value: String, options: List<Pair<String, String>>, onPick: (String) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        Text(
            buildAnnotatedString {
                withStyle(SpanStyle(color = DC.faint)) { append("$label: ") }
                withStyle(SpanStyle(color = DC.text, fontWeight = FontWeight.SemiBold)) { append(value) }
                withStyle(SpanStyle(color = DC.faint)) { append(" ▾") }
            },
            fontSize = 13.sp, maxLines = 1, modifier = Modifier.clip(RoundedCornerShape(6.dp)).clickable { open = true }.padding(vertical = 6.dp, horizontal = 2.dp),
        )
        DropdownMenu(open, { open = false }) {
            options.forEach { (k, name) -> DropdownMenuItem(text = { Text(name) }, onClick = { open = false; onPick(k) }) }
        }
    }
}

@Composable
private fun AgentsTab(vm: DashyViewModel, enabled: Boolean, query: String, onOpen: (String) -> Unit) {
    val all by vm.agents.collectAsState()
    // The filters stay visible and keep their value; a chip always shows what is hiding agents.
    var filter by rememberSaveable { mutableStateOf("all") }
    var project by rememberSaveable { mutableStateOf<String?>(null) }
    var tag by rememberSaveable { mutableStateOf<String?>(null) }
    var sort by remember { mutableStateOf(vm.prefs.agentSort) }
    val projects = all.map { it.project }.filter { it.isNotBlank() }.distinct().sorted()
    val tags = all.mapNotNull { it.tag?.takeIf { t -> t.isNotBlank() } }.distinct().sorted()
    // Counts on the state chips follow the other filters, so they add up to what the list shows.
    val scoped = filterAgents(all, query, "all", project, tag)
    val agents = filterAgents(all, query, filter, project, tag)
    val (awake, later) = splitLater(agents)
    var laterOpen by rememberSaveable { mutableStateOf(false) }
    val sections = sectionAgents(awake, sort)
    val count = { k: String -> filterAgents(scoped, "", k).size }

    Column(Modifier.fillMaxSize()) {
        if (!enabled && all.isNotEmpty()) OfflineBanner(vm)
        Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp, vertical = 2.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            listOf(
                "all" to "All ${scoped.size}", "need" to "Needs you ${count("need")}", "work" to "Working ${count("work")}",
                "done" to "Done ${count("done")}", "idle" to "Idle ${count("idle")}",
            ).forEach { (k, label) ->
                FilterChip(selected = filter == k, onClick = { filter = k }, label = { Text(label) })
            }
            tags.forEach { t -> FilterChip(selected = tag == t, onClick = { tag = if (tag == t) null else t }, label = { Text("#$t") }) }
        }
        Row(Modifier.padding(horizontal = 14.dp), horizontalArrangement = Arrangement.spacedBy(18.dp), verticalAlignment = Alignment.CenterVertically) {
            if (projects.size > 1 || project != null) TextMenu("Project", project?.let { shortProject(it) } ?: "all", listOf("" to "All projects") + projects.map { p -> p to projectLabel(p, projects) }) { project = it.ifBlank { null } }
            TextMenu("Sort", sort.label, AgentSort.entries.map { it.name to it.label }) { sort = AgentSort.of(it); vm.prefs.agentSort = sort }
        }
        Box(Modifier.weight(1f).fillMaxWidth()) {
        // While the Mac is away the list is the last one seen, dimmed (its buttons are disabled anyway).
        // The quick ask is the first row: it scrolls away with the list, and its answer takes list space.
        LazyColumn(Modifier.alpha(if (enabled) 1f else 0.55f), contentPadding = PaddingValues(12.dp, 4.dp, 12.dp, 88.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            item(key = "quick-ask") { QuickAskDock(vm, enabled, onOpen, Modifier.fillMaxWidth()) }
            if (agents.isEmpty()) {
                item {
                    Text(
                        when {
                            all.isNotEmpty() -> "No agents match."
                            enabled -> "No agents yet. Tap + to start one."
                            else -> "Waiting for the Mac…"
                        },
                        color = DC.muted, modifier = Modifier.padding(24.dp),
                    )
                }
            }
            sections.forEachIndexed { si, (title, list) ->
                if (title.isNotBlank()) item(key = "sec-$si-$title") { Section(title) }
                items(list, key = { "$si-" + it.id }) { a ->
                    when (agentBucket(a)) {
                        "need" -> NeedsYouCard(a, vm, enabled, onOpen)
                        "planned" -> PlannedCard(a, vm, enabled, onOpen)
                        else -> ExchangeCard(a, vm, enabled, onOpen)
                    }
                }
            }
            if (later.isNotEmpty()) item(key = "later") { LaterRow(later, laterOpen, { laterOpen = !laterOpen }, vm, enabled, onOpen) }
        }
        }
    }
}

@Composable
internal fun Section(title: String) {
    Text(title.uppercase(), fontSize = 11.sp, fontWeight = FontWeight.Bold, color = DC.faint, modifier = Modifier.padding(start = 2.dp, top = 8.dp))
}

@Composable
private fun AgentMenu(a: AgentCard, vm: DashyViewModel, enabled: Boolean) {
    var open by remember { mutableStateOf(false) }
    var tagging by remember { mutableStateOf(false) }
    if (tagging) TextDialog("Tag", a.tag.orEmpty(), "Save", { tagging = false }, singleLine = true) {
        tagging = false
        vm.tag(a.id, it)
    }
    var snoozing by remember { mutableStateOf(false) }
    if (snoozing) SnoozeSheet(a, vm) { snoozing = false }
    Box {
        IconButton(onClick = { open = true }, modifier = Modifier.size(32.dp)) {
            Icon(Icons.Default.MoreVert, "More", tint = DC.faint)
        }
        DropdownMenu(open, { open = false }) {
            DropdownMenuItem(text = { Text(if (a.pinned) "Unpin" else "Pin to top") }, enabled = enabled, onClick = { open = false; vm.pin(a.id, !a.pinned) })
            when (a.state) {
                "idle" -> DropdownMenuItem(text = { Text("Mark as unread") }, enabled = enabled, onClick = { open = false; vm.markUnread(a.id, true) })
                "done" -> DropdownMenuItem(text = { Text("Mark as read") }, enabled = enabled, onClick = { open = false; vm.markUnread(a.id, false) })
            }
            DropdownMenuItem(text = { Text("Snooze…") }, enabled = enabled, onClick = { open = false; snoozing = true })
            DropdownMenuItem(text = { Text("Tag…") }, enabled = enabled, onClick = { open = false; tagging = true })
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
                Text(listOfNotNull(a.providerName, shortProject(a.project).takeIf { it.isNotBlank() }, relTime(a.updated).takeIf { it.isNotBlank() }).joinToString(" · "), fontSize = 12.sp, color = DC.muted)
            }
            AgentMenu(a, vm, enabled)
        }
        AskQuote(a)
        val req = a.pendingRequests.firstOrNull()
        when {
            req != null -> RequestPanel(
                req, enabled,
                approve = { vm.approve(a.id, req.id, it) },
                deny = { vm.deny(a.id, req.id) },
                answer = { vm.send(a.id, it) },
                more = a.pendingRequests.size - 1,
            )
            isErr -> Text(a.error ?: a.activity.ifBlank { "Error" }, color = DC.err, fontSize = 13.sp, maxLines = 3, overflow = TextOverflow.Ellipsis)
            else -> Text(a.activity.ifBlank { "Waiting for you" }, color = DC.muted, fontSize = 13.sp)
        }
        a.widgetSummary?.let { WidgetLineView(it) }
        MetaLine(a)
    }
}

/** A "Plan for later" agent: its prompt is stored and Begin starts it, optionally in another mode. */
@Composable
private fun PlannedCard(a: AgentCard, vm: DashyViewModel, enabled: Boolean, onOpen: (String) -> Unit) {
    var menu by remember { mutableStateOf(false) }
    var modes by remember { mutableStateOf<List<ValueName>>(emptyList()) }
    Column(Modifier.fillMaxWidth().card().padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(Modifier.clickable { onOpen(a.id) }, verticalAlignment = Alignment.CenterVertically) {
            StateDot(a.state)
            Spacer(Modifier.width(8.dp))
            Column(Modifier.weight(1f)) {
                Text(a.title.ifBlank { "Untitled" }, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                val sub = a.lastMessage?.takeIf { it.isNotBlank() } ?: shortProject(a.project)
                if (sub.isNotBlank()) Text(sub.lines().first(), fontSize = 12.sp, color = DC.muted, maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
            Pill("planned", DC.faint)
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            Button({ vm.begin(a.id, null) }, enabled = enabled, modifier = Modifier.weight(1f).height(40.dp), shape = RoundedCornerShape(12.dp)) { Text("Begin") }
            Box {
                OutlinedButton(
                    onClick = {
                        menu = true
                        if (modes.isEmpty()) vm.remote({ it.startOptions() }) { modes = it?.modes.orEmpty() }
                    },
                    enabled = enabled, modifier = Modifier.height(40.dp), shape = RoundedCornerShape(12.dp),
                ) { Text("Begin in mode…") }
                DropdownMenu(menu, { menu = false }) {
                    if (modes.isEmpty()) DropdownMenuItem(text = { Text("Loading…") }, enabled = false, onClick = {})
                    modes.forEach { m -> DropdownMenuItem(text = { Text(m.name.ifBlank { m.value }) }, onClick = { menu = false; vm.begin(a.id, m.value) }) }
                }
            }
        }
    }
}

/** What you last asked, as a quote with a bar at its left; nothing when the card has no user message yet. */
@Composable
private fun AskQuote(a: AgentCard) {
    val ask = a.lastUser?.takeIf { it.isNotBlank() } ?: return
    Row(Modifier.height(IntrinsicSize.Min)) {
        Box(Modifier.width(2.dp).fillMaxHeight().background(DC.line))
        Text(ask, fontSize = 12.sp, color = DC.muted, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(start = 8.dp))
    }
}

/** Model, how much of the context is used, and the cost, in small grey text. */
@Composable
private fun MetaLine(a: AgentCard) {
    val bits = listOfNotNull(
        a.model?.takeIf { it.isNotBlank() }, "${(a.context * 100).toInt()}%".takeIf { a.context > 0 }, formatCost(a.cost).takeIf { it.isNotBlank() },
    )
    val wake = a.nextWakeup
    val queue = a.queued
    if (bits.isNotEmpty() || wake != null || queue != null) Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
        if (bits.isNotEmpty()) Text(bits.joinToString(" · "), fontSize = 11.sp, color = DC.faint)
        // An idle agent that will wake itself is not finished.
        if (wake != null) Pill(relFuture(wake.due)?.let { "wakes ~$it" } ?: "wakeup set", DC.bgy)
        // A message waiting for the other agents in the repo (the Mac's ⌥↩).
        if (queue != null) Pill(repoQueueLabel(queue), DC.need)
    }
}

/** A working, done or idle agent as the last exchange: your ask, the agent's reply (or what it is doing), a meta line. */
/** The project's folder name; archived agents carry the full path. */
internal fun shortProject(project: String): String = project.trimEnd('/').substringAfterLast('/')

/** The folder name, or the full value when two projects share a name. */
internal fun projectLabel(project: String, all: List<String>): String =
    shortProject(project).takeIf { n -> all.count { shortProject(it) == n } == 1 } ?: project

@Composable
internal fun ExchangeCard(a: AgentCard, vm: DashyViewModel, enabled: Boolean, onOpen: (String) -> Unit) {
    Column(Modifier.fillMaxWidth().card().clickable { onOpen(a.id) }.padding(start = 12.dp, top = 8.dp, bottom = 8.dp, end = 4.dp), verticalArrangement = Arrangement.spacedBy(5.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            // The dot sits beside the title line, not centred on the title and folder together.
            Box(Modifier.align(Alignment.Top).padding(top = 8.dp)) { StateDot(a.state) }
            Spacer(Modifier.width(8.dp))
            Column(Modifier.weight(1f)) {
                Text(a.title.ifBlank { "Untitled" }, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(listOfNotNull(a.providerName, shortProject(a.project).takeIf { it.isNotBlank() }, relTime(a.updated).takeIf { it.isNotBlank() }).joinToString(" · "), fontSize = 11.sp, lineHeight = 12.sp, color = DC.faint, modifier = Modifier.offset(y = (-2).dp), maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            AgentMenu(a, vm, enabled)
        }
        Column(Modifier.padding(end = 8.dp), verticalArrangement = Arrangement.spacedBy(5.dp)) {
            AskQuote(a)
            val reply = a.lastMessage?.takeIf { it.isNotBlank() }
            if (working(a) && a.activity.isNotBlank() || reply != null) Text(
                buildAnnotatedString {
                    if (working(a) && a.activity.isNotBlank()) { withStyle(SpanStyle(color = DC.work)) { append(a.activity) }; if (reply != null) append(". ") }
                    if (reply != null) append(reply)
                },
                fontSize = 13.sp, maxLines = 2, overflow = TextOverflow.Ellipsis,
            )
            a.widgetSummary?.let { WidgetLineView(it) }
            MetaLine(a)
            CompactionChipView(a, vm, enabled)
        }
    }
}
