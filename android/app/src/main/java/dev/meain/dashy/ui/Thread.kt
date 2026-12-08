package dev.meain.dashy.ui

import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import android.widget.Toast
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.FilterChip
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.RadioButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import dev.meain.dashy.Background
import dev.meain.dashy.turnEndLabel
import dev.meain.dashy.ConfigItem
import dev.meain.dashy.DashyApp
import dev.meain.dashy.Diff
import dev.meain.dashy.DiffLine
import dev.meain.dashy.FileChange
import dev.meain.dashy.LinkItem
import dev.meain.dashy.Subagent
import dev.meain.dashy.Wakeup
import dev.meain.dashy.relFuture
import dev.meain.dashy.relPast
import dev.meain.dashy.AgentCard
import dev.meain.dashy.commandName
import dev.meain.dashy.linkLabel
import dev.meain.dashy.quickChips
import dev.meain.dashy.slashMatches
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.scrollBy
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.CallSplit
import androidx.compose.material.icons.automirrored.filled.Send
import androidx.compose.material.icons.filled.AddPhotoAlternate
import androidx.compose.material.icons.filled.AttachFile
import androidx.compose.material.icons.filled.Build
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.Compress
import androidx.compose.material.icons.filled.Restore
import androidx.compose.material.icons.automirrored.filled.Notes
import androidx.compose.material.icons.automirrored.filled.VolumeUp
import androidx.compose.material.icons.filled.ExpandLess
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.Language
import androidx.compose.material.icons.filled.Psychology
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Stop
import androidx.compose.material.icons.filled.Terminal
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Badge
import androidx.compose.material3.BadgedBox
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.OutlinedButton
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withLink
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.meain.dashy.ACTIVE_STATES
import dev.meain.dashy.Block
import dev.meain.dashy.ConnectionState
import dev.meain.dashy.DashyViewModel
import dev.meain.dashy.Entry
import dev.meain.dashy.ImagePayload
import dev.meain.dashy.Meta
import dev.meain.dashy.Span
import dev.meain.dashy.Tool
import dev.meain.dashy.foldSummary
import dev.meain.dashy.foldedRuns
import dev.meain.dashy.parseInline
import dev.meain.dashy.parseMarkdown
import dev.meain.dashy.toolArg
import dev.meain.dashy.toolDetail
import dev.meain.dashy.toolName
import kotlinx.coroutines.flow.filter
import kotlinx.coroutines.launch

private sealed interface Item {
    val key: String
    data class E(val e: Entry) : Item { override val key get() = e.id }
    data class Divider(override val key: String, val label: String) : Item
    /** A finished run of tool calls (and thoughts between them), folded into one row. */
    data class Run(val entries: List<Entry>) : Item { override val key get() = "run-${entries.first().id}" }
}

private fun buildItems(entries: List<Entry>): List<Item> {
    val out = mutableListOf<Item>()
    val runs = foldedRuns(entries).associateBy { it.first }
    var j = 0
    while (j < entries.size) {
        val e = entries[j]
        val prev = entries.getOrNull(j - 1)
        if (e.kind == "turnEnd") {
            out += Item.Divider("div-${e.id}", turnEndLabel(e.text, e.turn, e.date))
        } else {
            if (prev != null && prev.turn != e.turn && prev.kind != "turnEnd" && e.turn > 0) out += Item.Divider("turn-${e.id}", "Turn ${e.turn}")
            val run = runs[j]
            if (run != null) {
                out += Item.Run(entries.slice(run))
                j = run.last
            } else out += Item.E(e)
        }
        j++
    }
    return out
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ThreadScreen(
    vm: DashyViewModel, agentId: String, readOnly: Boolean, snackbar: SnackbarHostState,
    onOpenSub: (String) -> Unit, onBack: () -> Unit,
    onReview: () -> Unit = {}, onComments: () -> Unit = {}, onBrowse: () -> Unit = {}, onOpenFile: (String) -> Unit = {},
    onOpenPath: (dev.meain.dashy.ResolvedPath) -> Unit = {},
) {
    val thread by vm.thread.collectAsState()
    val agents by vm.agents.collectAsState()
    val conn by vm.connection.collectAsState()
    val host by vm.hostName.collectAsState()
    val enabled = conn is ConnectionState.Connected
    val card = agents.firstOrNull { it.id == agentId }
    val meta = thread.meta
    val dashy = LocalContext.current.applicationContext as DashyApp

    val drafts by vm.drafts.collectAsState()
    var menu by remember { mutableStateOf(false) }
    var renaming by remember { mutableStateOf(false) }
    var tagging by remember { mutableStateOf(false) }
    var confirm by remember { mutableStateOf<Pair<Boolean, Entry>?>(null) } // true = rewind, false = summarize
    var inject by remember { mutableStateOf<String?>(null) }
    var versionsOpen by remember { mutableStateOf(false) }
    var exporting by remember { mutableStateOf(false) }
    var contextOpen by remember { mutableStateOf(false) }
    val widgetActions = WidgetActions(
        enabled && !readOnly,
        check = { w, b, i, on -> vm.checkWidget(agentId, w, b, i, on) },
        send = { t -> vm.send(agentId, t) { ok -> if (ok) vm.toast("Sent") } },
    )
    val entryActions = if (readOnly) null else remember(agentId) {
        EntryActions(
            { confirm = true to it }, { confirm = false to it },
            { vm.forkHere(agentId, it.id) }, { vm.forkToCard(agentId, it.id) },
            { e, edit -> vm.unqueue(agentId, e.id, edit) { text -> if (edit && !text.isNullOrBlank()) inject = text } },
        )
    }

    LaunchedEffect(agentId) { vm.openThread(agentId) }
    LaunchedEffect(agentId, enabled, readOnly) { if (!readOnly && enabled) vm.refreshDrafts(agentId) }
    DisposableEffect(agentId) {
        dashy.viewing = agentId
        onDispose {
            if (dashy.viewing == agentId) dashy.viewing = null
            vm.closeThread(agentId)
        }
    }

    val state = meta.state.ifBlank { card?.state.orEmpty() }
    val working = state in ACTIVE_STATES
    val requests = if (readOnly) emptyList() else meta.pendingRequests.ifEmpty { card?.pendingRequests.orEmpty() }
    // The thread is the only page; files, links, background, subagents and session info open in one sheet.
    var detail by rememberSaveable { mutableStateOf<ThreadTab?>(null) }
    val shownTab = ThreadTab.Thread
    var diffPath by remember { mutableStateOf<String?>(null) }
    val items = remember(thread.entries) { buildItems(thread.entries) }
    val retryId = remember(thread.entries, meta.canRetry) { dev.meain.dashy.retryEntryId(thread.entries, meta) }
    val listState = rememberLazyListState()
    val scope = rememberCoroutineScope()
    var nearBottom by remember { mutableStateOf(true) }
    var pill by remember { mutableStateOf(false) }
    var initial by remember { mutableStateOf(true) }

    suspend fun toBottom() {
        if (items.isEmpty()) return
        listState.scrollToItem(items.size)
        listState.scrollBy(100_000f)
    }

    val last = thread.entries.lastOrNull()
    val tick = Triple(last?.id, last?.text?.length, last?.tool?.output?.length)
    LaunchedEffect(tick, thread.entries.isEmpty()) {
        if (thread.entries.isEmpty()) return@LaunchedEffect
        if (initial) {
            initial = false
            toBottom()
        } else if (nearBottom) toBottom() else pill = true
    }
    LaunchedEffect(requests.firstOrNull()?.id) { if (nearBottom && !initial) toBottom() }
    LaunchedEffect(listState) {
        snapshotFlow { listState.isScrollInProgress }.filter { !it }.collect {
            val li = listState.layoutInfo
            val l = li.visibleItemsInfo.lastOrNull()
            nearBottom = l == null || (l.index == li.totalItemsCount - 1 && l.offset + l.size - li.viewportEndOffset < 160)
            if (nearBottom) pill = false
        }
    }

    // Code spans in the thread that might be files go to the Mac in one batch; the ones it says exist become links.
    val pathTick = Triple(thread.entries.size, last?.text?.length, enabled)
    LaunchedEffect(agentId, pathTick) {
        if (!enabled) return@LaunchedEffect
        val spans = thread.entries.takeLast(80).filter { it.tool == null }.flatMap { dev.meain.dashy.pathSpans(it.text) }.distinct()
        if (spans.isNotEmpty()) vm.resolvePaths(agentId, spans)
    }
    val pathLinks = remember(agentId, onOpenPath) { PathLinks({ vm.pathLinkFor(agentId, it) }, onOpenPath) }
    val openDiff = remember { { p: String -> diffPath = p } }
    val images: suspend (String) -> dev.meain.dashy.MdImageResult = remember(agentId) { { src -> vm.loadImage(agentId, src) } }
    androidx.compose.runtime.CompositionLocalProvider(LocalOpenSub provides onOpenSub, LocalOpenDiff provides openDiff, LocalMdImages provides images, LocalPathLinks provides pathLinks) {
    Scaffold(
        containerColor = DC.bg,
        snackbarHost = { SnackbarHost(snackbar) },
        topBar = {
            Column {
                TopAppBar(
                    navigationIcon = { IconButton(onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") } },
                    title = {
                        // The state dot says working or idle; what the agent is doing shows in the thread itself.
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text(
                                meta.title.ifBlank { card?.title.orEmpty() }.ifBlank { "Thread" }, fontWeight = FontWeight.Bold, fontSize = 17.sp,
                                lineHeight = 21.sp, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false),
                            )
                            Spacer(Modifier.width(8.dp))
                            StateDot(state, 8)
                        }
                    },
                    actions = {
                        if (!readOnly) VersionsIcon(meta, enabled) { versionsOpen = true }
                        if (!readOnly) Box {
                            IconButton({ menu = true }) {
                                if (drafts > 0) BadgedBox({ Badge(containerColor = DC.need) { Text("$drafts") } }) { Icon(Icons.Default.MoreVert, "More") }
                                else Icon(Icons.Default.MoreVert, "More")
                            }
                            DropdownMenu(menu, { menu = false }) {
                                DropdownMenuItem(text = { Text(if (drafts > 0) "Review ($drafts drafts)" else "Review") }, onClick = { menu = false; onReview() })
                                DropdownMenuItem(text = { Text("Comments") }, onClick = { menu = false; onComments() })
                                DropdownMenuItem(text = { Text("Browse files") }, onClick = { menu = false; onBrowse() })
                                DropdownMenuItem(text = { Text("Rename") }, enabled = enabled, onClick = { menu = false; renaming = true })
                                DropdownMenuItem(text = { Text("Tag") }, enabled = enabled, onClick = { menu = false; tagging = true })
                                DropdownMenuItem(text = { Text("Session info") }, onClick = { menu = false; detail = ThreadTab.Session })
                                DropdownMenuItem(text = { Text("Export…") }, enabled = enabled, onClick = { menu = false; exporting = true })
                                DropdownMenuItem(text = { Text("Fork") }, enabled = enabled, onClick = { menu = false; vm.fork(agentId) })
                                DropdownMenuItem(text = { Text("Archive") }, enabled = enabled, onClick = { menu = false; vm.archive(agentId); onBack() })
                            }
                        }
                    },
                    colors = TopAppBarDefaults.topAppBarColors(containerColor = DC.bg),
                )
                ConnectionStrip(conn, host)
                MetaStrip(meta)
                // Mode, model and effort first, then what the agent produced; both are in one scrolling row at the top.
                val showConfig = !readOnly && meta.config.isNotEmpty()
                DetailChips(meta, thread.files.size.takeIf { it > 0 } ?: meta.changedFiles.size, thread.widgets.size, showConfig, { detail = it }) {
                    if (showConfig) ConfigSummary(meta.config, enabled) { id, v -> vm.setOption(agentId, id, v) }
                }
            }
        },
        bottomBar = {
            // The composer is the whole bottom section: full width, a line above it, no card.
            if (!readOnly) Column(Modifier.fillMaxWidth().background(DC.card)) {
                Box(Modifier.fillMaxWidth().height(1.dp).background(DC.line))
                if (meta.paused) Row(Modifier.fillMaxWidth().padding(start = 12.dp, end = 4.dp, top = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text("Paused. Sending a message resumes it.", fontSize = 13.sp, color = DC.muted, modifier = Modifier.weight(1f))
                    TextButton({ vm.resume(agentId) }, enabled = enabled) { Text("Resume") }
                }
                requests.firstOrNull()?.let { req ->
                    RequestPanel(
                        req, enabled,
                        approve = { vm.approve(agentId, req.id, it) },
                        deny = { vm.deny(agentId, req.id) },
                        answer = { vm.send(agentId, it) },
                        modifier = Modifier.padding(10.dp, 10.dp, 10.dp, 0.dp),
                        more = requests.size - 1,
                    )
                }
                val btw by vm.btw.collectAsState()
                btw[agentId]?.let { BtwCard(agentId, it, vm, enabled) }
                card?.queued?.let { q -> if (!readOnly) RepoQueueBanner(q, enabled, { vm.queueRelease(agentId) }) { vm.queueCancel(agentId) { t -> if (!t.isNullOrBlank()) inject = t } } }
                val linkDrafts by vm.linkDrafts.collectAsState()
                Composer(vm, agentId, enabled, working, meta, requests.isEmpty(), inject, linkDrafts[agentId], { vm.takeLinkDraft(agentId) }) { inject = null }
            }
        },
    ) { pad ->
        Box(Modifier.padding(pad).fillMaxSize()) {
            if (shownTab == ThreadTab.Thread && thread.loading && thread.entries.isEmpty()) {
                Text("Loading…", color = DC.muted, modifier = Modifier.align(Alignment.Center))
            }
            if (shownTab == ThreadTab.Thread) LazyColumn(
                state = listState, contentPadding = PaddingValues(12.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxSize(),
            ) {
                if (thread.hasMore) {
                    item(key = "earlier") {
                        Box(Modifier.fillMaxWidth(), Alignment.Center) {
                            TextButton(onClick = { vm.loadEarlier() }, enabled = enabled && !thread.loadingMore) {
                                Text(if (thread.loadingMore) "Loading…" else "Load earlier")
                            }
                        }
                    }
                }
                items(items.size, key = { items[it].key }) { idx ->
                    when (val it = items[idx]) {
                        is Item.E -> EntryView(it.e, entryActions, widgetActions, when {
                            readOnly || !enabled -> null
                            it.e.id == retryId -> "Retry" to { vm.retryFailed(agentId) }
                            it.e.id == meta.continueEntry -> "Continue" to { vm.continueTurn(agentId) }
                            else -> null
                        })
                        is Item.Divider -> TurnDivider(it.label)
                        is Item.Run -> FoldedRun(it)
                    }
                }
                item(key = "end") { Spacer(Modifier.height(4.dp)) }
            }
            // While a reply is read aloud (long-press, Listen), a small control to stop it.
            val speaking by dashy.speaker.speaking.collectAsState()
            DisposableEffect(agentId) { onDispose { dashy.speaker.stop() } }
            if (speaking) Row(
                Modifier.align(Alignment.TopEnd).padding(8.dp).clip(RoundedCornerShape(50)).background(DC.card)
                    .border(1.dp, DC.line, RoundedCornerShape(50)).clickable { dashy.speaker.stop() }.padding(horizontal = 10.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(Icons.AutoMirrored.Filled.VolumeUp, null, tint = DC.accent, modifier = Modifier.size(16.dp))
                Spacer(Modifier.width(6.dp))
                Text("Stop", fontSize = 13.sp, color = DC.accent, fontWeight = FontWeight.SemiBold)
            }
            if (pill && shownTab == ThreadTab.Thread) {
                Row(
                    Modifier.align(Alignment.BottomCenter).padding(bottom = 10.dp).clip(RoundedCornerShape(50))
                        .background(DC.accent).clickable { scope.launch { toBottom(); pill = false } }
                        .padding(horizontal = 14.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text("New messages", color = Color.White, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                    Icon(Icons.Default.KeyboardArrowDown, null, tint = Color.White, modifier = Modifier.size(18.dp))
                }
            }
        }
    }
    }
    detail?.let { d ->
        DetailSheet(d, meta, thread.files.ifEmpty { meta.changedFiles.map { FileChange(it) } }, thread.widgets, widgetActions, card, agentId, readOnly, drafts, enabled, { detail = it }, { detail = null },
            onReview = { detail = null; onReview() }, onBrowse = { detail = null; onBrowse() }, onOpenFile = { detail = null; onOpenFile(it) },
            onOpenSub = { detail = null; onOpenSub(it) }, onStop = { vm.stopProcess(agentId, it) },
            onCancelWakeup = { vm.cancelWakeup(agentId, it) }, onContext = { contextOpen = true }) { diffPath = it }
    }
    if (contextOpen) ContextSheet(card, agentId, (meta.context * 100).toInt(), vm, enabled && !readOnly) { contextOpen = false }
    diffPath?.let { p -> DiffSheet(vm, agentId, p) { diffPath = null } }
    if (renaming) TextDialog("Rename agent", meta.title.ifBlank { card?.title.orEmpty() }, "Rename", { renaming = false }, singleLine = true) {
        renaming = false
        vm.rename(agentId, it)
    }
    if (tagging) TextDialog("Tag", card?.tag.orEmpty(), "Save", { tagging = false }, singleLine = true) {
        tagging = false
        vm.tag(agentId, it)
    }
    if (versionsOpen) VersionsSheet(vm, agentId, enabled) { versionsOpen = false }
    if (exporting) ExportSheet(vm, agentId, enabled) { exporting = false }
    confirm?.let { (isRewind, entry) ->
        AlertDialog(
            onDismissRequest = { confirm = null },
            title = { Text(if (isRewind) "Rewind to here?" else "Summarize from here?") },
            text = {
                Text(
                    if (isRewind) "Everything after this message is removed from the conversation."
                    else "Everything from this message on is replaced by a summary.",
                )
            },
            confirmButton = {
                TextButton({
                    confirm = null
                    if (isRewind) vm.rewind(agentId, entry.id) { text -> if (entry.kind == "user" && !text.isNullOrBlank()) inject = text }
                    else vm.summarize(agentId, entry.id)
                }) { Text(if (isRewind) "Rewind" else "Summarize", color = if (isRewind) DC.err else DC.accent) }
            },
            dismissButton = { TextButton({ confirm = null }) { Text("Cancel") } },
            containerColor = DC.card,
        )
    }
}

/** The versions button in the top bar: tinted by what the other versions are doing, a dot when there are any. */
@Composable
private fun VersionsIcon(meta: Meta, enabled: Boolean, onClick: () -> Unit) {
    val tint = if (meta.versionsActivity.isNotBlank()) versionActivityColor(meta.versionsActivity) else if (meta.versionCount > 1) DC.text else DC.muted
    IconButton(onClick, enabled = enabled) {
        BadgedBox({
            if (meta.versionCount > 1) Badge(containerColor = tint) { Text("${meta.versionCount}") }
        }) { Icon(Icons.AutoMirrored.Filled.CallSplit, "Versions", tint = tint) }
    }
}

val LocalOpenSub = androidx.compose.runtime.staticCompositionLocalOf<(String) -> Unit> { {} }
val LocalOpenDiff = androidx.compose.runtime.staticCompositionLocalOf<(String) -> Unit> { {} }

enum class ThreadTab(val label: String) { Thread("Thread"), Widgets("Widgets"), Files("Files"), Links("Links"), Background("Background"), Subagents("Subagents"), Wakeups("Wakeups"), Session("Session") }

/** Small chips for what the agent produced (files, links, background, subagents); only the non-empty ones show. */
@Composable
private fun DetailChips(meta: Meta, files: Int, widgets: Int, hasLeading: Boolean, onOpen: (ThreadTab) -> Unit, leading: @Composable () -> Unit) {
    val chips = listOf(
        Triple(ThreadTab.Widgets, widgets, dev.meain.dashy.widgetChipLabel(widgets)),
        Triple(ThreadTab.Files, files, if (files == 1) "1 file" else "$files files"),
        Triple(ThreadTab.Links, meta.links.size, "${meta.links.size} links".replace("1 links", "1 link")),
        Triple(ThreadTab.Background, meta.background.size, "${meta.background.size} background"),
        Triple(ThreadTab.Subagents, meta.subagents.size, "${meta.subagents.size} subagents".replace("1 subagents", "1 subagent")),
        Triple(ThreadTab.Wakeups, meta.wakeups.count { it.state == "pending" }, "${meta.wakeups.count { it.state == "pending" }} wakeups".replace("1 wakeups", "1 wakeup")),
    ).filter { it.second > 0 }
    if (chips.isEmpty() && !hasLeading) return
    // Plain text, not pills: the options first, then what the agent produced, each tappable.
    Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 2.dp), horizontalArrangement = Arrangement.spacedBy(16.dp), verticalAlignment = Alignment.CenterVertically) {
        leading()
        chips.forEach { (tab, _, text) ->
            Text(text, fontSize = 13.sp, color = DC.muted, modifier = Modifier.clickable { onOpen(tab) }.padding(vertical = 6.dp))
        }
    }
}

/** One sheet for the detail lists, switched with a segmented control; the sheet keeps the thread visible behind it. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun DetailSheet(
    current: ThreadTab, meta: Meta, files: List<FileChange>, widgets: List<dev.meain.dashy.AgentWidget>, widgetActions: WidgetActions,
    card: AgentCard?, agentId: String, readOnly: Boolean, drafts: Int, enabled: Boolean,
    onSwitch: (ThreadTab) -> Unit, onClose: () -> Unit, onReview: () -> Unit, onBrowse: () -> Unit, onOpenFile: (String) -> Unit,
    onOpenSub: (String) -> Unit, onStop: (String) -> Unit, onCancelWakeup: (String) -> Unit, onContext: () -> Unit, onDiff: (String) -> Unit,
) {
    val available = buildList {
        if (widgets.isNotEmpty()) add(ThreadTab.Widgets)
        if (files.isNotEmpty()) add(ThreadTab.Files)
        if (meta.links.isNotEmpty()) add(ThreadTab.Links)
        if (meta.background.isNotEmpty()) add(ThreadTab.Background)
        if (meta.subagents.isNotEmpty()) add(ThreadTab.Subagents)
        if (meta.wakeups.isNotEmpty()) add(ThreadTab.Wakeups)
        add(ThreadTab.Session)
    }
    val shown = if (current in available) current else available.first()
    // The default sheet is 640dp wide and centred; on a tablet let it span the screen and grow taller.
    val screenH = androidx.compose.ui.platform.LocalConfiguration.current.screenHeightDp
    ModalBottomSheet(
        onClose, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = DC.card,
        sheetMaxWidth = androidx.compose.ui.unit.Dp.Unspecified,
    ) {
        Column(Modifier.fillMaxWidth().padding(bottom = 16.dp)) {
            if (available.size > 1) Segmented(available.map { it.label }, available.indexOf(shown)) { onSwitch(available[it]) }
            Box(Modifier.fillMaxWidth().heightIn(min = 220.dp, max = maxOf(520, screenH * 7 / 10).dp)) {
                when (shown) {
                    ThreadTab.Widgets -> WidgetsTab(widgets, widgetActions)
                    ThreadTab.Files -> FilesTab(files, readOnly, drafts, onReview, onBrowse, onOpenFile, onDiff)
                    ThreadTab.Links -> LinksTab(meta.links)
                    ThreadTab.Background -> BackgroundTab(meta.background, enabled, onStop)
                    ThreadTab.Subagents -> SubagentsTab(meta.subagents, enabled, onOpenSub)
                    ThreadTab.Wakeups -> WakeupsTab(meta.wakeups, enabled, onCancelWakeup)
                    ThreadTab.Session -> SessionTab(meta, card, agentId, onContext)
                    ThreadTab.Thread -> Unit
                }
            }
        }
    }
}

/** The mode, model and effort in one chip above the composer; tapping opens every picker in a sheet. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ConfigSummary(config: List<ConfigItem>, enabled: Boolean, onSet: (id: String, value: String) -> Unit) {
    if (config.isEmpty()) return
    var open by remember { mutableStateOf(false) }
    Row(Modifier.clickable(enabled = enabled) { open = true }.padding(vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(config.joinToString(" · ") { it.currentName }, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = if (enabled) DC.text else DC.faint, maxLines = 1)
        Icon(Icons.Default.ExpandMore, null, tint = DC.faint, modifier = Modifier.size(16.dp))
    }
    if (open) ModalBottomSheet({ open = false }, containerColor = DC.card) {
        Column(Modifier.padding(horizontal = 16.dp).padding(bottom = 24.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            config.forEach { c ->
                Text(c.name.ifBlank { c.id }.uppercase(), fontSize = 11.sp, fontWeight = FontWeight.Bold, color = DC.faint)
                Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    c.options.forEach { o ->
                        FilterChip(selected = o.value == c.current, onClick = { if (o.value != c.current) onSet(c.id, o.value) }, enabled = enabled, label = { Text(o.name.ifBlank { o.value }) })
                    }
                }
            }
            Button({ open = false }, Modifier.fillMaxWidth().height(44.dp), shape = RoundedCornerShape(20.dp)) { Text("Done") }
        }
    }
}

@Composable
private fun TabList(gap: androidx.compose.ui.unit.Dp = 8.dp, content: LazyListScope.() -> Unit) =
    LazyColumn(contentPadding = PaddingValues(12.dp), verticalArrangement = Arrangement.spacedBy(gap), modifier = Modifier.fillMaxSize(), content = content)

@Composable
private fun FilesTab(
    files: List<FileChange>, readOnly: Boolean, drafts: Int, onReview: () -> Unit, onBrowse: () -> Unit, onOpenFile: (String) -> Unit, onOpen: (String) -> Unit,
) = TabList(gap = 0.dp) {
    if (!readOnly) item(key = "review-buttons") {
        Row(Modifier.fillMaxWidth().padding(bottom = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Button(onReview, modifier = Modifier.weight(1f).height(42.dp), shape = RoundedCornerShape(12.dp)) {
                Text(if (drafts > 0) "Review ($drafts)" else "Review")
            }
            OutlinedButton(onBrowse, modifier = Modifier.weight(1f).height(42.dp), shape = RoundedCornerShape(12.dp)) { Text("Browse") }
        }
    }
    items(files, key = { it.path }) { f ->
        Row(Modifier.fillMaxWidth().clickable { onOpenFile(f.path) }.padding(vertical = 5.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f).padding(end = 8.dp)) {
                Text(f.path.substringAfterLast('/'), fontFamily = Mono, fontWeight = FontWeight.SemiBold, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                // Show the end of the folder, where the useful part is, not the start.
                if ('/' in f.path) Text(
                    f.path.substringBeforeLast('/').let { if (it.length > 40) "…" + it.takeLast(39) else it },
                    fontFamily = Mono, fontSize = 11.sp, color = DC.muted, maxLines = 1,
                )
            }
            if (f.isNew) Text("new  ", fontSize = 11.sp, color = DC.accent)
            Text("+${f.added}", fontFamily = Mono, fontSize = 12.sp, color = DC.work)
            Text("  -${f.removed}", fontFamily = Mono, fontSize = 12.sp, color = DC.err)
            TextButton(onClick = { onOpen(f.path) }, contentPadding = PaddingValues(horizontal = 8.dp)) { Text("Diff", fontSize = 12.sp) }
        }
    }
}

@Composable
private fun LinksTab(links: List<LinkItem>) {
    val ctx = LocalContext.current
    TabList {
        if (links.isEmpty()) item { EmptyTab("No links yet.") }
        items(links, key = { it.url }) { l ->
            Column(
                Modifier.fillMaxWidth().card().clickable {
                    runCatching { ctx.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(l.url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
                }.padding(12.dp),
            ) {
                Text(linkLabel(l), fontWeight = FontWeight.SemiBold, color = DC.accent, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(l.url + if (l.count > 1) "  ·  ${l.count}x" else "", fontSize = 11.sp, color = DC.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}

@Composable
private fun BackgroundTab(rows: List<Background>, enabled: Boolean, onStop: (String) -> Unit) = TabList {
    if (rows.isEmpty()) item { EmptyTab("No background processes.") }
    items(rows, key = { it.id }) { b ->
        Row(Modifier.fillMaxWidth().card().padding(start = 12.dp, top = 8.dp, bottom = 8.dp, end = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            StateDot("background", 8)
            Spacer(Modifier.width(10.dp))
            Column(Modifier.weight(1f)) {
                Text(b.title, fontFamily = Mono, fontSize = 13.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
                Text(b.state, fontSize = 12.sp, color = DC.muted)
            }
            if (b.canStop) TextButton(onClick = { onStop(b.id) }, enabled = enabled) { Text("Stop", color = if (enabled) DC.err else DC.faint) }
        }
    }
}

/** What the agent set to wake itself: pending ones with a countdown, then what already fired or was cancelled. */
@Composable
private fun WakeupsTab(rows: List<Wakeup>, enabled: Boolean, onCancel: (String) -> Unit) = TabList {
    if (rows.isEmpty()) item { EmptyTab("Nothing is scheduled.") }
    items(rows, key = { it.id }) { w ->
        val pending = w.state == "pending"
        Row(Modifier.fillMaxWidth().card().padding(start = 12.dp, top = 8.dp, bottom = 8.dp, end = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            if (pending) StateDot("background", 8) else StateDot(if (w.state == "fired") "working" else "idle", 8)
            Spacer(Modifier.width(10.dp))
            Column(Modifier.weight(1f)) {
                Text(w.title, fontWeight = FontWeight.SemiBold, fontSize = 14.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
                val detail = when {
                    pending -> listOfNotNull(if (w.kind == "cron") "cron" else "wakeup", w.schedule, w.fired.takeIf { it > 0 }?.let { "ran ${it}×" }).joinToString(" · ")
                    w.state == "fired" -> listOfNotNull("fired " + (relPast(w.firedAt) ?: ""), w.reply?.let { "agent replied “$it”" }).joinToString(" · ")
                    else -> w.state
                }
                Text(detail, fontSize = 12.sp, color = DC.muted, maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
            if (pending && w.due != null) Text("~" + (relFuture(w.due)?.removePrefix("in ") ?: ""), fontFamily = Mono, fontSize = 13.sp, color = DC.bgy)
            if (pending && w.cancellable) TextButton(onClick = { onCancel(w.id) }, enabled = enabled && !w.cancelling) {
                Text(if (w.cancelling) "Asking…" else "Cancel", color = if (enabled) DC.err else DC.faint)
            }
        }
    }
}

@Composable
private fun EmptyTab(text: String) = Text(text, color = DC.muted, fontSize = 14.sp, modifier = Modifier.padding(12.dp))

@Composable
private fun SessionTab(meta: Meta, card: AgentCard?, agentId: String, onContext: () -> Unit) {
    val clipboard = androidx.compose.ui.platform.LocalClipboardManager.current
    val rows = buildList {
        add("State" to (meta.state.ifBlank { card?.state.orEmpty() } + if (meta.paused) " (paused)" else ""))
        card?.project?.takeIf { it.isNotBlank() }?.let { add("Project" to it) }
        card?.cwd?.takeIf { it.isNotBlank() }?.let { add("Folder" to it) }
        meta.model?.let { add("Model" to it) }
        meta.mode?.let { add("Mode" to it) }
        add("Context" to "${(meta.context * 100).toInt()}% used")
        add("Cost" to "$" + String.format("%.2f", meta.cost))
        if (meta.sessionId.isNotBlank()) add("Session id" to meta.sessionId)
        add("Agent id" to agentId)
    }
    TabList(gap = 0.dp) {
        items(rows, key = { it.first }) { (k, v) ->
            val isContext = k == "Context"
            Row(Modifier.fillMaxWidth().clickable { if (isContext) onContext() else clipboard.setText(androidx.compose.ui.text.AnnotatedString(v)) }.padding(vertical = 4.dp)) {
                Text(k, fontSize = 12.sp, color = DC.muted, modifier = Modifier.width(84.dp))
                Text(v, fontFamily = Mono, fontSize = 13.sp, modifier = Modifier.weight(1f))
                if (isContext) Text("what fills it ›", fontSize = 12.sp, color = DC.accent)
            }
        }
        if (meta.plan.isNotEmpty()) {
            item { Text("Plan", fontWeight = FontWeight.Bold, modifier = Modifier.padding(top = 6.dp)) }
            items(meta.plan) { p -> Text("${if (p.status == "completed") "✓" else "·"} ${p.content}", fontSize = 13.sp, color = if (p.status == "completed") DC.muted else DC.text) }
        }
    }
}

@Composable
private fun SubagentsTab(rows: List<Subagent>, enabled: Boolean, onOpen: (String) -> Unit) = TabList {
    if (rows.isEmpty()) item { EmptyTab("No subagents in this session (only those the Mac has tracked since it started it).") }
    items(rows, key = { it.id }) { s ->
        Row(Modifier.fillMaxWidth().card().clickable(enabled = enabled) { onOpen(s.id) }.padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
            StateDot(s.state, 8)
            Spacer(Modifier.width(10.dp))
            Text(s.label, modifier = Modifier.weight(1f), maxLines = 2, overflow = TextOverflow.Ellipsis)
            Text(s.state, fontSize = 12.sp, color = DC.muted)
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun DiffSheet(vm: DashyViewModel, agent: String, path: String, onClose: () -> Unit) {
    var diff by remember(path) { mutableStateOf<Diff?>(null) }
    var failed by remember(path) { mutableStateOf(false) }
    LaunchedEffect(path) {
        diff = vm.loadDiff(agent, path)
        failed = diff == null
    }
    ModalBottomSheet(onClose, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = DC.card) {
        Column(Modifier.padding(horizontal = 12.dp).padding(bottom = 16.dp)) {
            Text(path, fontFamily = Mono, fontWeight = FontWeight.Bold, fontSize = 13.sp)
            diff?.let { Text("+${it.added}  -${it.removed}", fontFamily = Mono, fontSize = 12.sp, color = DC.muted, modifier = Modifier.padding(bottom = 6.dp)) }
            val d = diff
            when {
                d != null -> DiffLines(d.lines, Modifier.weight(1f, fill = false))
                failed -> Text("Could not load the diff.", color = DC.err)
                else -> Text("Loading…", color = DC.muted)
            }
        }
    }
}

@Composable
private fun DiffLines(lines: List<DiffLine>, modifier: Modifier = Modifier) {
    Box(modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp)).background(DC.codeBg).verticalScroll(rememberScrollState()).horizontalScroll(rememberScrollState())) {
      Column(Modifier.width(IntrinsicSize.Max).widthIn(min = 300.dp)) {
        lines.forEach { l ->
            val (bg, fg) = when (l.t) {
                "+" -> Color(0x3328A745) to Color(0xFFB7F0C4)
                "-" -> Color(0x33D93126) to Color(0xFFFFC2BD)
                "@" -> Color(0x330A66E6) to Color(0xFF9CC4FF)
                else -> Color.Transparent to DC.codeFg
            }
            val prefix = if (l.t == "@") "" else if (l.t.isBlank()) "  " else "${l.t} "
            Text(prefix + l.text, color = fg, fontFamily = Mono, fontSize = 11.sp, softWrap = false, maxLines = 1, modifier = Modifier.fillMaxWidth().background(bg).padding(horizontal = 6.dp))
        }
      }
    }
}

@Composable
private fun MetaStrip(meta: Meta) {
    if (meta.plan.isEmpty()) return
    var open by rememberSaveable { mutableStateOf(false) }
    Column(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 2.dp).card().padding(horizontal = 10.dp, vertical = 6.dp)) {
        if (meta.plan.isNotEmpty()) {
            val done = meta.plan.count { it.status == "completed" }
            Row(Modifier.fillMaxWidth().clickable { open = !open }, verticalAlignment = Alignment.CenterVertically) {
                Text("Plan $done/${meta.plan.size}", fontWeight = FontWeight.SemiBold, fontSize = 13.sp, modifier = Modifier.weight(1f))
                Icon(if (open) Icons.Default.ExpandLess else Icons.Default.ExpandMore, null, tint = DC.muted)
            }
            if (open) meta.plan.forEach {
                val mark = when (it.status) { "completed" -> "☑"; "in_progress" -> "▶"; else -> "☐" }
                Text("$mark  ${it.content}", fontSize = 13.sp, color = if (it.status == "completed") DC.muted else DC.text, modifier = Modifier.padding(vertical = 2.dp))
            }
        }
    }
}

@Composable
private fun TurnDivider(label: String) {
    Row(Modifier.fillMaxWidth().padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.weight(1f).height(1.dp).background(DC.line))
        Text(label, fontSize = 11.sp, color = DC.faint, modifier = Modifier.padding(horizontal = 8.dp), maxLines = 1)
        Box(Modifier.weight(1f).height(1.dp).background(DC.line))
    }
}

/** What a message's long-press menu can do besides copy; null on read-only threads. */
private class EntryActions(
    val onRewind: (Entry) -> Unit,
    val onSummarize: (Entry) -> Unit,
    val onForkHere: (Entry) -> Unit,
    val onForkToCard: (Entry) -> Unit,
    /** A queued message back: true = Edit (into the composer), false = Remove. */
    val onUnqueue: (Entry, Boolean) -> Unit,
)

/** Long press opens a menu: copy the message, and on live threads rewind or summarize from it. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun EntryMenu(e: Entry, actions: EntryActions?, content: @Composable (Modifier) -> Unit) {
    val clip = LocalClipboardManager.current
    val ctx = LocalContext.current
    val buzz = rememberBuzz()
    var open by remember { mutableStateOf(false) }
    Box {
        content(Modifier.combinedClickable(onClick = {}, onLongClick = { buzz(); open = true }))
        DropdownMenu(open, { open = false }) {
            DropdownMenuItem(text = { Text("Copy") }, onClick = {
                open = false
                clip.setText(AnnotatedString(e.text))
                Toast.makeText(ctx, "Copied", Toast.LENGTH_SHORT).show()
            })
            if (e.kind == "agent" || e.kind == "summary") DropdownMenuItem(text = { Text("Listen") }, onClick = {
                open = false
                (ctx.applicationContext as DashyApp).speaker.speak(e.text)
            })
            if (actions != null && e.id.isNotBlank()) {
                DropdownMenuItem(text = { Text("Rewind to here") }, onClick = { open = false; actions.onRewind(e) })
                DropdownMenuItem(text = { Text("Summarize from here") }, onClick = { open = false; actions.onSummarize(e) })
                DropdownMenuItem(text = { Text("Fork here") }, onClick = { open = false; actions.onForkHere(e) })
                DropdownMenuItem(text = { Text("Fork to card") }, onClick = { open = false; actions.onForkToCard(e) })
            }
        }
    }
}

@Composable
private fun EntryView(e: Entry, actions: EntryActions?, widgetActions: WidgetActions, rowAction: Pair<String, () -> Unit>? = null) {
    if (e.shell != null) return ShellCard(e.shell)
    when (e.kind) {
        "user" -> Box(Modifier.fillMaxWidth(), Alignment.CenterEnd) {
            Column(horizontalAlignment = Alignment.End) {
                EntryMenu(e, actions) { press ->
                    Text(
                        e.text, color = Color.White, fontSize = 15.sp,
                        modifier = Modifier.widthIn(max = 320.dp).alpha(if (e.queued) 0.55f else 1f)
                            .clip(RoundedCornerShape(16.dp, 16.dp, 4.dp, 16.dp)).background(DC.accent).then(press).padding(horizontal = 12.dp, vertical = 8.dp),
                    )
                }
                if (e.queued) QueuedRow(e, actions)
            }
        }
        // Agent text is plain, full width; only the user's messages sit in a bubble.
        "agent" -> EntryMenu(e, actions) { press ->
            Box(Modifier.fillMaxWidth().then(press).padding(horizontal = 4.dp, vertical = 2.dp)) { MarkdownText(e.text) }
        }
        "thought" -> ThoughtRow(e)
        "compaction" -> CompactionRow(e)
        "summary" -> EntryMenu(e, actions) { press -> SummaryBlock(e, press) }
        "tool" -> e.tool?.let { t -> t.widget?.let { InlineWidget(it, widgetActions) } ?: ToolRow(t, dense = false) }
        "error" -> Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(DC.errBg).padding(10.dp)) {
            Text(e.text, color = DC.err, fontSize = 13.sp)
            // Retry resends the failed message (transient errors only); Continue picks an interrupted turn back up.
            rowAction?.let { (label, act) ->
                Spacer(Modifier.height(6.dp))
                MiniButton(label, primary = label == "Retry", onClick = act)
            }
        }
        // Where a wakeup fired, so the reply below doesn't look unprompted.
        "notice" -> if (e.wakeup) Row(Modifier.fillMaxWidth().padding(vertical = 2.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.weight(1f).height(1.dp).background(DC.bgy.copy(alpha = 0.5f)))
            Text("⏰ " + e.text, color = DC.muted, fontSize = 12.sp, maxLines = 1, modifier = Modifier.padding(horizontal = 8.dp))
            Box(Modifier.weight(1f).height(1.dp).background(DC.bgy.copy(alpha = 0.5f)))
        } else Text(
            e.text.ifBlank { e.kind }, color = DC.muted, fontSize = 12.sp, fontStyle = FontStyle.Italic,
            modifier = Modifier.fillMaxWidth().padding(horizontal = 8.dp), maxLines = 6, overflow = TextOverflow.Ellipsis,
        )
        else -> Text(
            e.text.ifBlank { e.kind }, color = DC.muted, fontSize = 12.sp, fontStyle = FontStyle.Italic,
            modifier = Modifier.fillMaxWidth().padding(horizontal = 8.dp), maxLines = 6, overflow = TextOverflow.Ellipsis,
        )
    }
}

/** The "queued" chip under a message the agent hasn't taken in, with Edit and a Remove that asks twice (it cancels the running turn). */
@Composable
private fun QueuedRow(e: Entry, actions: EntryActions?) {
    var armed by remember(e.id) { mutableStateOf(false) }
    Row(Modifier.padding(top = 4.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Text("queued", fontSize = 11.sp, color = DC.muted, modifier = Modifier.clip(RoundedCornerShape(50)).border(1.dp, DC.line, RoundedCornerShape(50)).padding(horizontal = 8.dp, vertical = 2.dp))
        if (actions != null) {
            if (armed) {
                Text("Cancels the running turn", fontSize = 11.sp, color = DC.muted)
                MiniButton("Cancel") { armed = false }
                MiniButton("Remove", color = DC.err) { armed = false; actions.onUnqueue(e, false) }
            } else {
                MiniButton("Edit") { actions.onUnqueue(e, true) }
                MiniButton("Remove", color = DC.err) { armed = true }
            }
        }
    }
}

/** Where the conversation was compacted (or is being): a quiet purple line, like the Mac's row without its card. */
@Composable
private fun CompactionRow(e: Entry) {
    val busy = e.text.startsWith("Compacting")
    val restored = e.text.startsWith("Restored")
    val tone = if (restored) DC.accent else DC.done
    Row(Modifier.fillMaxWidth().padding(vertical = 2.dp), verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.weight(1f).height(1.dp).background(tone.copy(alpha = 0.35f)))
        Row(Modifier.padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            if (busy) CircularProgressIndicator(Modifier.size(11.dp), color = tone, strokeWidth = 1.5.dp)
            else Icon(if (restored) Icons.Default.Restore else Icons.Default.Compress, null, tint = tone, modifier = Modifier.size(14.dp))
            Spacer(Modifier.width(6.dp))
            Text(e.text.ifBlank { "Compacted" }, color = tone, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis)
        }
        Box(Modifier.weight(1f).height(1.dp).background(tone.copy(alpha = 0.35f)))
    }
}

/** A summary that replaced earlier messages: a tinted card, the first lines with "Show all". */
@Composable
private fun SummaryBlock(e: Entry, press: Modifier) {
    var expanded by rememberSaveable(e.id) { mutableStateOf(false) }
    val (preview, long) = remember(e.text) { dev.meain.dashy.summaryPreview(e.text) }
    Column(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(DC.accent.copy(alpha = 0.07f))
            .border(1.dp, DC.line, RoundedCornerShape(10.dp)).then(press).padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.AutoMirrored.Filled.Notes, null, tint = DC.muted, modifier = Modifier.size(15.dp))
            Spacer(Modifier.width(6.dp))
            Text("Summary of earlier work", fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
        }
        MarkdownText(if (expanded || !long) e.text else preview)
        if (long) Text(
            if (expanded) "Show less" else "Show all", fontSize = 12.sp, color = DC.muted,
            modifier = Modifier.clip(RoundedCornerShape(6.dp)).clickable { expanded = !expanded }.padding(vertical = 2.dp),
        )
    }
}

@Composable
private fun ThoughtRow(e: Entry) {
    var open by rememberSaveable(e.id) { mutableStateOf(false) }
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp)).clickable { open = !open }.padding(horizontal = 4.dp, vertical = 2.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Default.Psychology, null, tint = DC.faint, modifier = Modifier.size(16.dp))
            Spacer(Modifier.width(6.dp))
            Text("Thinking", color = DC.muted, fontSize = 13.sp)
            Icon(if (open) Icons.Default.ExpandLess else Icons.Default.ExpandMore, null, tint = DC.faint, modifier = Modifier.size(16.dp))
        }
        if (open) Text(e.text, color = DC.muted, fontSize = 13.sp, fontStyle = FontStyle.Italic, modifier = Modifier.padding(start = 22.dp, top = 2.dp))
    }
}

private fun toolIcon(kind: String): ImageVector = when (kind) {
    "read" -> Icons.Default.Description
    "edit" -> Icons.Default.Edit
    "execute" -> Icons.Default.Terminal
    "search" -> Icons.Default.Search
    "fetch" -> Icons.Default.Language
    "think" -> Icons.Default.Psychology
    "delete" -> Icons.Default.Delete
    else -> Icons.Default.Build
}

/** A finished run folded into one row; open it for the calls as dense lines. */
@Composable
private fun FoldedRun(run: Item.Run) {
    var open by rememberSaveable(run.key) { mutableStateOf(false) }
    val sum = remember(run) { foldSummary(run.entries.mapNotNull { it.tool }) }
    Column(Modifier.fillMaxWidth()) {
        Row(
            Modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp)).border(1.dp, DC.line, RoundedCornerShape(8.dp)).clickable { open = !open }.padding(horizontal = 8.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(if (open) Icons.Default.ExpandMore else Icons.Default.ChevronRight, null, tint = DC.faint, modifier = Modifier.size(16.dp))
            Spacer(Modifier.width(4.dp))
            Text(sum.text, fontSize = 12.sp, color = DC.muted, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
            if (sum.failed > 0) Text(" · ${sum.failed} failed", fontSize = 12.sp, color = DC.err, maxLines = 1)
        }
        if (open) Column(Modifier.padding(start = 6.dp, top = 2.dp)) {
            run.entries.forEach { e ->
                when (e.kind) {
                    "thought" -> ThoughtRow(e)
                    else -> e.tool?.let { ToolRow(it, dense = true) }
                }
            }
        }
    }
}

/** Running spinner or a red cross; nothing for a finished call, since done is the normal case. */
@Composable
private fun ToolMark(status: String) {
    when (status) {
        "in_progress" -> CircularProgressIndicator(Modifier.size(12.dp), color = DC.accent, strokeWidth = 1.5.dp)
        "failed" -> Text("✕", color = DC.err, fontSize = 12.sp, fontWeight = FontWeight.Bold)
        "completed" -> {}
        else -> Box(Modifier.size(6.dp).clip(CircleShape).background(DC.faint))
    }
}

/**
 * One tool call as text, no card. [dense] is the one-line form inside an opened fold; otherwise the named form with
 * a muted second line, used while the agent is still working. A tap opens a command's output, an edit's diff, or a subagent.
 */
@Composable
private fun ToolRow(t: Tool, dense: Boolean) {
    val openSub = LocalOpenSub.current
    val openDiff = LocalOpenDiff.current
    var open by rememberSaveable(t.id) { mutableStateOf(false) }
    val name = toolName(t)
    val arg = toolArg(t)
    val editPath = if (t.kind == "edit") t.paths.firstOrNull() else null
    val added = t.diffs.sumOf { it.added }
    val removed = t.diffs.sumOf { it.removed }
    val counts: @Composable () -> Unit = {
        if (added + removed > 0) {
            Text("  +$added", fontFamily = Mono, fontSize = 11.sp, color = DC.work)
            Text(" −$removed", fontFamily = Mono, fontSize = 11.sp, color = DC.err)
        }
    }
    Column(Modifier.fillMaxWidth()) {
        Row(
            Modifier.fillMaxWidth().clip(RoundedCornerShape(6.dp))
                .clickable { t.subagent?.let { openSub(it) } ?: editPath?.let { openDiff(it) } ?: run { open = !open } }
                .padding(vertical = if (dense) 4.dp else 3.dp, horizontal = 4.dp),
            verticalAlignment = Alignment.Top,
        ) {
            if (dense) {
                Icon(toolIcon(t.kind), null, tint = DC.muted, modifier = Modifier.padding(top = 2.dp).size(14.dp))
                Spacer(Modifier.width(6.dp))
            }
            Column(Modifier.weight(1f, fill = false)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    if (name.isNotEmpty()) Text("$name ", fontWeight = FontWeight.SemiBold, fontSize = 13.sp, maxLines = 1)
                    Text(arg, fontSize = 13.sp, color = if (name.isEmpty()) DC.text else DC.muted, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                    counts()
                }
                if (!dense) toolDetail(t)?.let { Text(it, fontFamily = Mono, fontSize = 11.sp, color = DC.faint, maxLines = 1, overflow = TextOverflow.Ellipsis) }
            }
            Spacer(Modifier.width(8.dp))
            Box(Modifier.padding(top = 2.dp)) { ToolMark(t.status) }
        }
        if (open) Column(Modifier.padding(start = if (dense) 24.dp else 4.dp, end = 4.dp, bottom = 6.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            t.command?.takeIf { it.isNotBlank() }?.let { CodeBox(it) }
            if (t.command.isNullOrBlank()) t.description?.takeIf { it.isNotBlank() }?.let { Text(it, fontSize = 12.sp, color = DC.muted) }
            if (t.paths.isNotEmpty()) Text(t.paths.joinToString("\n"), fontFamily = Mono, fontSize = 11.sp, color = DC.muted)
            t.output?.takeIf { it.isNotBlank() }?.let { OutputBox(it) }
            t.exitCode?.let { if (it != 0) Text("exit code $it", color = DC.err, fontSize = 12.sp) }
            if (t.output.isNullOrBlank() && t.kind == "execute" && t.status == "completed") Text("No output", color = DC.faint, fontSize = 12.sp)
            t.diffs.forEach { d ->
                Text("${d.path}  +${d.added} -${d.removed}", fontFamily = Mono, fontSize = 11.sp, fontWeight = FontWeight.SemiBold)
                Column(
                    Modifier.fillMaxWidth().heightIn(max = 220.dp).clip(RoundedCornerShape(6.dp)).background(DC.card)
                        .verticalScroll(rememberScrollState()).horizontalScroll(rememberScrollState()),
                ) {
                    d.lines.forEach { l ->
                        val bg = when (l.t) { "+" -> DC.addBg; "-" -> DC.delBg; else -> Color.Transparent }
                        Text("${l.t} ${l.text}", fontFamily = Mono, fontSize = 11.sp, maxLines = 1, softWrap = false, modifier = Modifier.background(bg).padding(horizontal = 6.dp))
                    }
                }
            }
        }
    }
}

/** The tail of a command's output (the Mac sends the last 4000 characters) with a copy button. */
@Composable
private fun OutputBox(text: String) {
    val clip = LocalClipboardManager.current
    val ctx = LocalContext.current
    Column {
        CodeBox(text, maxHeight = 220)
        Text(
            "Copy", fontSize = 12.sp, color = DC.accent,
            modifier = Modifier.clip(RoundedCornerShape(6.dp)).clickable {
                clip.setText(AnnotatedString(text))
                Toast.makeText(ctx, "Copied", Toast.LENGTH_SHORT).show()
            }.padding(vertical = 4.dp, horizontal = 2.dp),
        )
    }
}

@Composable
fun MarkdownText(src: String) {
    val blocks = remember(src) { parseMarkdown(src) }
    MdBlocks(blocks)
}

@Composable
private fun MdBlocks(blocks: List<Block>) {
    val links = LocalPathLinks.current
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        blocks.forEach { b ->
            when (b) {
                is Block.Heading -> Text(
                    toAnnotated(b.spans, links), fontWeight = FontWeight.Bold,
                    fontSize = when (b.level) { 1 -> 20.sp; 2 -> 18.sp; else -> 16.sp },
                )
                is Block.Para -> Text(toAnnotated(b.spans, links), fontSize = 15.sp, lineHeight = 21.sp)
                is Block.Bullet -> Row(Modifier.padding(start = (b.indent * 14).dp)) {
                    Text(b.marker, fontSize = 15.sp, modifier = Modifier.width(22.dp), color = DC.muted)
                    Text(toAnnotated(b.spans, links), fontSize = 15.sp, lineHeight = 21.sp)
                }
                is Block.Task -> Row(Modifier.padding(start = (b.indent * 14).dp)) {
                    Text(if (b.checked) "☑" else "☐", fontSize = 15.sp, modifier = Modifier.width(22.dp), color = if (b.checked) DC.work else DC.muted)
                    Text(
                        toAnnotated(b.spans, links), fontSize = 15.sp, lineHeight = 21.sp, color = if (b.checked) DC.muted else DC.text,
                    )
                }
                is Block.Quote -> Row(Modifier.height(IntrinsicSize.Min)) {
                    Box(Modifier.width(3.dp).fillMaxHeight().clip(RoundedCornerShape(2.dp)).background(DC.line))
                    Box(Modifier.padding(start = 10.dp)) {
                        androidx.compose.runtime.CompositionLocalProvider(androidx.compose.material3.LocalContentColor provides DC.muted) { MdBlocks(b.blocks) }
                    }
                }
                Block.Rule -> Box(Modifier.fillMaxWidth().padding(vertical = 4.dp).height(1.dp).background(DC.line))
                is Block.Image -> MdImage(b.alt, b.src)
                is Block.CodeBlock -> if (b.lang.equals("mermaid", ignoreCase = true)) MermaidBlock(b.text) else CodeBox(b.text, maxHeight = 320, lang = b.lang)
                is Block.Table -> MdTable(b)
            }
        }
    }
}

@Composable
private fun MdTable(t: Block.Table) {
    val links = LocalPathLinks.current
    Column(Modifier.horizontalScroll(rememberScrollState()).clip(RoundedCornerShape(6.dp)).border(1.dp, DC.line, RoundedCornerShape(6.dp))) {
        (listOf(t.header) + t.rows).forEachIndexed { r, row ->
            Row(Modifier.background(if (r == 0) DC.toolBg else Color.Transparent).height(IntrinsicSize.Min)) {
                row.forEachIndexed { c, cell ->
                    Text(
                        toAnnotated(cell, links), fontSize = 13.sp, lineHeight = 18.sp, fontWeight = if (r == 0) FontWeight.Bold else FontWeight.Normal,
                        modifier = Modifier.widthIn(min = 64.dp, max = 220.dp).padding(horizontal = 8.dp, vertical = 5.dp),
                    )
                }
            }
            if (r < t.rows.size) Box(Modifier.fillMaxWidth().height(1.dp).background(DC.line))
        }
    }
}

private fun toAnnotated(spans: List<Span>, links: PathLinks? = null): AnnotatedString = buildAnnotatedString {
    for (s in spans) when (s) {
        is Span.Text -> append(s.text)
        // Emphasis can wrap links, so its content is parsed again.
        is Span.Bold -> withStyle(SpanStyle(fontWeight = FontWeight.Bold)) { append(toAnnotated(parseInline(s.text), links)) }
        is Span.Italic -> withStyle(SpanStyle(fontStyle = FontStyle.Italic)) { append(toAnnotated(parseInline(s.text), links)) }
        is Span.Strike -> withStyle(SpanStyle(textDecoration = TextDecoration.LineThrough)) { append(toAnnotated(parseInline(s.text), links)) }
        is Span.Code -> {
            // A code span the Mac found to be a file opens it, as clicking it does on the Mac.
            val hit = links?.lookup(s.text.trim())
            if (hit == null) withStyle(SpanStyle(fontFamily = Mono, fontSize = 13.sp, background = DC.toolBg)) { append(s.text) }
            else withLink(LinkAnnotation.Clickable("file", TextLinkStyles(SpanStyle(color = DC.accent, textDecoration = TextDecoration.Underline))) { links.open(hit) }) {
                withStyle(SpanStyle(fontFamily = Mono, fontSize = 13.sp, background = DC.toolBg)) { append(s.text) }
            }
        }
        is Span.Link -> withLink(LinkAnnotation.Url(s.url, TextLinkStyles(SpanStyle(color = DC.accent, textDecoration = TextDecoration.Underline)))) { append(s.text) }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun Composer(
    vm: DashyViewModel, agentId: String, enabled: Boolean, working: Boolean, meta: Meta, showChips: Boolean,
    inject: String?, linkText: String?, onLinkTaken: () -> Unit, onInjected: () -> Unit,
) {
    var text by rememberSaveable(agentId) { mutableStateOf("") }
    var fromLink by rememberSaveable(agentId) { mutableStateOf(false) }
    LaunchedEffect(inject) { if (inject != null) { text = dev.meain.dashy.draftWithBack(text, inject); onInjected() } }
    // A dashy://send link only fills the box (on a new line after a draft); sending stays the user's tap.
    LaunchedEffect(linkText) {
        if (linkText != null) {
            text = if (text.isBlank()) linkText else text.trimEnd() + "\n" + linkText
            fromLink = true
            onLinkTaken()
        }
    }
    // The field's cursor: the "/" button puts it after the slash; other outside changes (links, injects) put it at the end.
    var field by remember { mutableStateOf(androidx.compose.ui.text.input.TextFieldValue(text, androidx.compose.ui.text.TextRange(text.length))) }
    val buzz = rememberBuzz()
    val quick by vm.quickReplies.collectAsState()
    val chips = if (showChips) quickChips(meta.suggestedReplies, quick, working) else emptyList()
    val slash = slashMatches(text, dev.meain.dashy.withBtw(meta.commands))
    // A prompt that starts with "!" is a shell command for the Mac: amber, run on Send. Off unless the Mac allows this phone.
    val shellMode = dev.meain.dashy.isShellText(text)
    val shellOn by vm.shellEnabled.collectAsState()
    LaunchedEffect(shellMode) { if (shellMode) vm.refreshShell() }
    val shellAllowed = shellOn == true
    var runMenu by remember { mutableStateOf(false) }
    // A photo carries its thumbnail; a picked file has none and shows its name.
    val atts = remember { mutableStateListOf<Pair<ImagePayload, Bitmap?>>() }
    val scope = rememberCoroutineScope()
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia(4)) { uris ->
        scope.launch {
            for (u in uris) if (atts.size < 4) vm.encodeImage(u)?.let { atts.add(it) }
        }
    }
    val filePicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        scope.launch {
            for (u in uris) if (atts.size < 4) vm.encodeFile(u)?.let { atts.add(it to null) }
        }
    }
    Column(Modifier.padding(horizontal = 8.dp).padding(top = 6.dp)) {
        if (fromLink && text.isNotEmpty()) Row(Modifier.fillMaxWidth().padding(bottom = 4.dp).clip(RoundedCornerShape(10.dp)).background(DC.needBg).padding(start = 10.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("From a link. Review the text, then send.", fontSize = 12.sp, color = DC.need, modifier = Modifier.weight(1f))
            TextButton({ text = ""; fromLink = false }) { Text("Clear", fontSize = 12.sp) }
        }
        if (slash.isNotEmpty()) Column(Modifier.fillMaxWidth().padding(bottom = 6.dp).clip(RoundedCornerShape(12.dp)).background(DC.chip)) {
            slash.forEach { c ->
                Row(Modifier.fillMaxWidth().clickable { text = "/${commandName(c)} " }.padding(horizontal = 12.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text("/${commandName(c)}", fontFamily = Mono, fontWeight = FontWeight.SemiBold, fontSize = 13.sp)
                    Text(c.description, fontSize = 12.sp, color = DC.muted, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(start = 10.dp))
                }
            }
        }
        // Quick replies (plain text), the attachments, the text and the tools row, stacked flat.
        Column(
            Modifier.fillMaxWidth().padding(start = 4.dp, end = 0.dp, bottom = 2.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            if (chips.isNotEmpty() && slash.isEmpty()) Row(Modifier.horizontalScroll(rememberScrollState()).padding(end = 8.dp), horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                chips.forEach { c ->
                    Text(
                        c.label, fontSize = 14.sp, maxLines = 1, color = if (enabled) DC.accent else DC.faint,
                        modifier = Modifier.clickable(enabled = enabled) { buzz(); vm.send(agentId, c.prompt) }.padding(vertical = 4.dp),
                    )
                }
            }
            if (atts.isNotEmpty()) Row(Modifier.horizontalScroll(rememberScrollState()).padding(top = 2.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                atts.forEachIndexed { i, (payload, bmp) ->
                    Box {
                        if (bmp != null) Image(bmp.asImageBitmap(), null, Modifier.size(56.dp).clip(RoundedCornerShape(8.dp)), contentScale = ContentScale.Crop)
                        else Box(Modifier.height(56.dp).widthIn(max = 140.dp).clip(RoundedCornerShape(8.dp)).background(DC.chip).padding(start = 8.dp, end = 22.dp), contentAlignment = Alignment.CenterStart) {
                            Text(payload.name ?: "file", fontSize = 12.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
                        }
                        Icon(
                            Icons.Default.Close, "Remove",
                            Modifier.align(Alignment.TopEnd).size(18.dp).clip(CircleShape).background(Color(0xAA000000)).clickable { atts.removeAt(i) }.padding(2.dp),
                            tint = Color.White,
                        )
                    }
                }
            }
            if (shellMode) Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    "SHELL", fontSize = 11.sp, fontWeight = FontWeight.Bold, color = if (shellAllowed) Color.White else DC.muted,
                    modifier = Modifier.clip(RoundedCornerShape(6.dp)).background(if (shellAllowed) DC.need else DC.chip).padding(horizontal = 6.dp, vertical = 2.dp),
                )
                Text(
                    if (shellAllowed) "Send runs it and tells the agent" else dev.meain.dashy.SHELL_OFF_HINT,
                    fontSize = 12.sp, color = if (shellAllowed) DC.muted else DC.err, modifier = Modifier.padding(start = 8.dp),
                )
            }
            androidx.compose.foundation.text.BasicTextField(
                if (field.text == text) field else androidx.compose.ui.text.input.TextFieldValue(text, androidx.compose.ui.text.TextRange(text.length)),
                { field = it; text = it.text }, Modifier.fillMaxWidth().padding(end = 8.dp).heightIn(min = 24.dp, max = 190.dp)
                    .then(if (shellMode && shellAllowed) Modifier.clip(RoundedCornerShape(8.dp)).background(DC.needBg).padding(6.dp) else Modifier),
                textStyle = androidx.compose.ui.text.TextStyle(fontSize = 16.sp, color = DC.text, lineHeight = 22.sp),
                cursorBrush = androidx.compose.ui.graphics.SolidColor(DC.accent), maxLines = 8,
                keyboardOptions = androidx.compose.foundation.text.KeyboardOptions(capitalization = androidx.compose.ui.text.input.KeyboardCapitalization.Sentences),
                decorationBox = { inner -> Box { if (text.isEmpty()) Text("Message", fontSize = 16.sp, color = DC.faint); inner() } },
            )
            Row(verticalAlignment = Alignment.CenterVertically) {
                IconButton(
                    onClick = { picker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) },
                    enabled = atts.size < 4,
                ) { Icon(Icons.Default.AddPhotoAlternate, "Attach image", tint = DC.muted) }
                IconButton(onClick = { filePicker.launch(arrayOf("*/*")) }, enabled = atts.size < 4) {
                    Icon(Icons.Default.AttachFile, "Attach file", tint = DC.muted)
                }
                // A "/" key: slash commands are hard to type on a phone keyboard.
                IconButton({
                    if (!text.startsWith("/")) {
                        text = "/" + text
                        field = androidx.compose.ui.text.input.TextFieldValue(text, androidx.compose.ui.text.TextRange(1))
                    }
                }, enabled = true) {
                    Text("/", fontFamily = Mono, fontSize = 18.sp, color = DC.muted)
                }
                Spacer(Modifier.weight(1f))
                if (working) IconButton(onClick = { vm.stop(agentId) }, enabled = enabled) {
                    Icon(Icons.Default.Stop, "Stop", tint = if (enabled) DC.err else DC.faint)
                }
                if (shellMode && shellAllowed) Box {
                    IconButton({ runMenu = true }) { Icon(Icons.Default.MoreVert, "More ways to run", tint = DC.muted) }
                    DropdownMenu(runMenu, { runMenu = false }) {
                        DropdownMenuItem(text = { Text("Run, keep output for next message") }, enabled = dev.meain.dashy.shellCommand(text) != null, onClick = {
                            runMenu = false
                            buzz()
                            vm.shell(agentId, text.trim(), keep = true) { ok -> if (ok) text = "" }
                        })
                    }
                }
                val canSend = enabled && (text.isNotBlank() || (atts.isNotEmpty() && dev.meain.dashy.btwQuestion(text) == null)) &&
                    (!shellMode || (shellAllowed && dev.meain.dashy.shellCommand(text) != null))
                // A plain message can also wait for the other agents in the repo (the Mac's ⌥↩): long-press Send.
                val canQueue = canSend && !shellMode && dev.meain.dashy.btwQuestion(text) == null
                fun sendNow(afterFree: Boolean) {
                    buzz()
                    val btwQ = dev.meain.dashy.btwQuestion(text)
                    if (shellMode) vm.shell(agentId, text.trim(), keep = false) { ok -> if (ok) { text = ""; fromLink = false } }
                    else if (btwQ == null) vm.send(agentId, text.trim(), atts.map { it.first }, afterFree) { ok -> if (ok) { text = ""; fromLink = false; atts.clear() } }
                    else if (btwQ.isEmpty()) { vm.btwOpen(agentId); text = "" }
                    else vm.btwAsk(agentId, btwQ) { ok -> if (ok) { text = ""; fromLink = false } }
                }
                var sendMenu by remember { mutableStateOf(false) }
                Box {
                    Box(
                        Modifier.size(48.dp).clip(androidx.compose.foundation.shape.CircleShape)
                            .combinedClickable(enabled = canSend, onClick = { sendNow(false) }, onLongClick = { if (canQueue) { buzz(); sendMenu = true } }),
                        contentAlignment = Alignment.Center,
                    ) { Icon(Icons.AutoMirrored.Filled.Send, "Send", tint = if (canSend) DC.accent else DC.faint) }
                    DropdownMenu(sendMenu, { sendMenu = false }) {
                        DropdownMenuItem(text = { Column { Text("Send"); Text("now, or after this turn", fontSize = 11.sp, color = DC.muted) } }, onClick = { sendMenu = false; sendNow(false) })
                        DropdownMenuItem(text = { Column { Text("Queue when repo is free"); Text("waits for the other agents here", fontSize = 11.sp, color = DC.muted) } }, onClick = { sendMenu = false; sendNow(true) })
                    }
                }
            }
        }
    }
}

/** What a repo-queued message (the Mac's ⌥↩) waits on, with Send now and Cancel (Cancel puts the text back in the composer). */
@Composable
internal fun RepoQueueBanner(q: dev.meain.dashy.QueueInfo, enabled: Boolean, sendNow: () -> Unit, cancel: () -> Unit) {
    Column(Modifier.fillMaxWidth().padding(10.dp, 8.dp, 10.dp, 0.dp).clip(RoundedCornerShape(12.dp)).background(DC.card).border(1.dp, DC.need, RoundedCornerShape(12.dp)).padding(10.dp)) {
        Text(repoQueueLabel(q), fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = DC.need)
        Text(
            if (q.held) "Held after the Mac restarted: the turns it waited on were cut short. Send it or cancel."
            else if (q.waitingOn.isEmpty()) "Sending…" else "Waiting for ${q.waitingOn.joinToString(", ")} in this repo",
            fontSize = 12.sp, color = DC.muted,
        )
        q.text?.takeIf { it.isNotBlank() }?.let { Text(it, fontSize = 13.sp, color = DC.text, maxLines = 3, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 4.dp).alpha(0.6f)) }
        Row(Modifier.padding(top = 6.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Button(sendNow, enabled = enabled, shape = RoundedCornerShape(10.dp)) { Text("Send now") }
            OutlinedButton(cancel, enabled = enabled, shape = RoundedCornerShape(10.dp)) { Text("Cancel", color = DC.err) }
        }
    }
}

/** "queued · 1st", or "queued · held" after a Mac restart. */
internal fun repoQueueLabel(q: dev.meain.dashy.QueueInfo): String =
    if (q.held) "queued · held" else "queued · " + ordinal(q.place)

internal fun ordinal(n: Int): String {
    val suffix = if (n % 100 in 11..13) "th" else when (n % 10) { 1 -> "st"; 2 -> "nd"; 3 -> "rd"; else -> "th" }
    return "$n$suffix"
}

/** A `!command` run: the command, exit code and time, and the output scrolling in a box (the Mac's card). */
@Composable
private fun ShellCard(s: dev.meain.dashy.ShellInfo) {
    val failed = s.exitCode != 0 || s.timedOut
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(DC.card).border(1.dp, if (failed) DC.err else DC.need, RoundedCornerShape(12.dp)).padding(10.dp)) {
        Text(dev.meain.dashy.shellSummary(s) + if (s.kept) " · kept" else "", fontFamily = Mono, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = if (failed) DC.err else DC.muted)
        if (s.output.isNotBlank()) Text(
            s.output.trimEnd(), fontFamily = Mono, fontSize = 12.sp, color = DC.codeFg, lineHeight = 16.sp,
            modifier = Modifier.padding(top = 6.dp).fillMaxWidth().clip(RoundedCornerShape(8.dp)).background(DC.codeBg).padding(8.dp)
                .heightIn(max = 260.dp).verticalScroll(rememberScrollState()),
        )
        if (s.truncated) Text("The agent got the start and end of ${s.totalLines} lines.", fontSize = 11.sp, color = DC.faint, modifier = Modifier.padding(top = 4.dp))
    }
}
