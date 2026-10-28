package dev.meain.dashy.ui

import android.graphics.Bitmap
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
import androidx.compose.material.icons.automirrored.filled.Send
import androidx.compose.material.icons.filled.AddPhotoAlternate
import androidx.compose.material.icons.filled.Build
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.ExpandLess
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.Language
import androidx.compose.material.icons.filled.Psychology
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Stop
import androidx.compose.material.icons.filled.Terminal
import androidx.compose.material3.ExperimentalMaterial3Api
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
import dev.meain.dashy.parseMarkdown
import kotlinx.coroutines.flow.filter
import kotlinx.coroutines.launch

private sealed interface Item {
    data class E(val e: Entry) : Item
    data class Divider(val key: String, val label: String) : Item
}

private fun buildItems(entries: List<Entry>): List<Item> {
    val out = mutableListOf<Item>()
    entries.forEachIndexed { j, e ->
        val prev = entries.getOrNull(j - 1)
        if (e.kind == "turnEnd") {
            out += Item.Divider("div-${e.id}", e.text.ifBlank { "Turn ${e.turn}" })
        } else {
            if (prev != null && prev.turn != e.turn && prev.kind != "turnEnd" && e.turn > 0) out += Item.Divider("turn-${e.id}", "Turn ${e.turn}")
            out += Item.E(e)
        }
    }
    return out
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ThreadScreen(vm: DashyViewModel, agentId: String, snackbar: SnackbarHostState, onBack: () -> Unit) {
    val thread by vm.thread.collectAsState()
    val agents by vm.agents.collectAsState()
    val conn by vm.connection.collectAsState()
    val host by vm.hostName.collectAsState()
    val enabled = conn is ConnectionState.Connected
    val card = agents.firstOrNull { it.id == agentId }
    val meta = thread.meta

    LaunchedEffect(agentId) { vm.openThread(agentId) }
    DisposableEffect(agentId) { onDispose { vm.closeThread() } }

    val state = meta.state.ifBlank { card?.state.orEmpty() }
    val working = state in ACTIVE_STATES
    val requests = meta.pendingRequests.ifEmpty { card?.pendingRequests.orEmpty() }
    val items = remember(thread.entries) { buildItems(thread.entries) }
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

    Scaffold(
        containerColor = DC.bg,
        snackbarHost = { SnackbarHost(snackbar) },
        topBar = {
            Column {
                TopAppBar(
                    navigationIcon = { IconButton(onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") } },
                    title = {
                        Column {
                            Text(meta.title.ifBlank { card?.title.orEmpty() }.ifBlank { "Thread" }, fontWeight = FontWeight.Bold, fontSize = 17.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            val sub = meta.activity.ifBlank { card?.activity.orEmpty() }
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                StateDot(state, 7)
                                Spacer(Modifier.width(6.dp))
                                Text(sub.ifBlank { state }, fontSize = 12.sp, color = DC.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            }
                        }
                    },
                    colors = TopAppBarDefaults.topAppBarColors(containerColor = DC.bg),
                )
                ConnectionStrip(conn, host)
                MetaStrip(meta)
            }
        },
        bottomBar = {
            Column(Modifier.background(DC.card).border(1.dp, DC.line)) {
                requests.firstOrNull()?.let { req ->
                    RequestPanel(
                        req, enabled,
                        onApprove = { vm.approve(agentId, req.id, it) },
                        onDeny = { vm.deny(agentId, req.id) },
                        onAnswer = { vm.send(agentId, it) },
                        modifier = Modifier.padding(10.dp, 10.dp, 10.dp, 0.dp),
                        more = requests.size - 1,
                    )
                }
                Composer(vm, agentId, enabled, working)
            }
        },
    ) { pad ->
        Box(Modifier.padding(pad).fillMaxSize()) {
            if (thread.loading && thread.entries.isEmpty()) {
                Text("Loading…", color = DC.muted, modifier = Modifier.align(Alignment.Center))
            }
            LazyColumn(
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
                items(items.size, key = { (items[it] as? Item.E)?.e?.id ?: (items[it] as Item.Divider).key }) { idx ->
                    when (val it = items[idx]) {
                        is Item.E -> EntryView(it.e)
                        is Item.Divider -> TurnDivider(it.label)
                    }
                }
                item(key = "end") { Spacer(Modifier.height(4.dp)) }
            }
            if (pill) {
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

@Composable
private fun MetaStrip(meta: Meta) {
    if (meta.plan.isEmpty() && meta.background.isEmpty() && meta.subagents.isEmpty()) return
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
        if (meta.background.isNotEmpty() || meta.subagents.isNotEmpty()) {
            Row(Modifier.horizontalScroll(rememberScrollState()).padding(top = if (meta.plan.isNotEmpty()) 4.dp else 0.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                meta.background.forEach { StripChip("bg", it.title, it.state) }
                meta.subagents.forEach { StripChip("agent", it.label, it.state) }
            }
        }
    }
}

@Composable
private fun StripChip(kind: String, label: String, state: String) {
    Row(Modifier.clip(RoundedCornerShape(50)).background(DC.chip).padding(horizontal = 9.dp, vertical = 3.dp), verticalAlignment = Alignment.CenterVertically) {
        StateDot(if (kind == "bg") "background" else state, 7)
        Spacer(Modifier.width(5.dp))
        Text("$kind: $label", fontSize = 12.sp, maxLines = 1)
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

@Composable
private fun EntryView(e: Entry) {
    when (e.kind) {
        "user" -> Box(Modifier.fillMaxWidth(), Alignment.CenterEnd) {
            SelectionContainer {
                Text(
                    e.text, color = Color.White, fontSize = 15.sp,
                    modifier = Modifier.widthIn(max = 320.dp).clip(RoundedCornerShape(16.dp, 16.dp, 4.dp, 16.dp)).background(DC.accent).padding(horizontal = 12.dp, vertical = 8.dp),
                )
            }
        }
        "agent" -> Box(Modifier.fillMaxWidth(), Alignment.CenterStart) {
            SelectionContainer {
                Box(Modifier.widthIn(max = 340.dp).clip(RoundedCornerShape(16.dp, 16.dp, 16.dp, 4.dp)).background(DC.card).border(1.dp, DC.line, RoundedCornerShape(16.dp, 16.dp, 16.dp, 4.dp)).padding(horizontal = 12.dp, vertical = 8.dp)) {
                    MarkdownText(e.text)
                }
            }
        }
        "thought" -> ThoughtRow(e)
        "tool" -> e.tool?.let { ToolRow(it) }
        "error" -> Text(
            e.text, color = DC.err, fontSize = 13.sp,
            modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(Color(0xFFFDECEA)).padding(10.dp),
        )
        else -> Text(
            e.text.ifBlank { e.kind }, color = DC.muted, fontSize = 12.sp, fontStyle = FontStyle.Italic,
            modifier = Modifier.fillMaxWidth().padding(horizontal = 8.dp), maxLines = 6, overflow = TextOverflow.Ellipsis,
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

@Composable
private fun ToolRow(t: Tool) {
    var open by rememberSaveable(t.id) { mutableStateOf(false) }
    val (chipText, chipColor) = when (t.status) {
        "failed" -> "failed" to DC.err
        "completed" -> "done" to DC.work
        "in_progress" -> "running" to DC.accent
        else -> t.status.ifBlank { "pending" } to DC.faint
    }
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(Color(0xFFEFEFF2))) {
        Row(Modifier.fillMaxWidth().clickable { open = !open }.padding(horizontal = 10.dp, vertical = 7.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(toolIcon(t.kind), null, tint = DC.muted, modifier = Modifier.size(16.dp))
            Spacer(Modifier.width(8.dp))
            Text(t.title.ifBlank { t.kind }, fontFamily = Mono, fontSize = 12.sp, color = DC.text, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
            Spacer(Modifier.width(8.dp))
            Text(chipText, fontSize = 11.sp, color = chipColor, fontWeight = FontWeight.SemiBold, modifier = Modifier.clip(RoundedCornerShape(50)).background(chipColor.copy(alpha = 0.12f)).padding(horizontal = 8.dp, vertical = 1.dp))
        }
        if (open) Column(Modifier.padding(start = 10.dp, end = 10.dp, bottom = 10.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            t.command?.takeIf { it.isNotBlank() }?.let { CodeBox(it) }
            t.description?.takeIf { it.isNotBlank() }?.let { Text(it, fontSize = 12.sp, color = DC.muted) }
            if (t.paths.isNotEmpty()) Text(t.paths.joinToString("\n"), fontFamily = Mono, fontSize = 11.sp, color = DC.muted)
            t.output?.takeIf { it.isNotBlank() }?.let { CodeBox(it, maxHeight = 220) }
            t.exitCode?.let { if (it != 0) Text("exit code $it", color = DC.err, fontSize = 12.sp) }
            t.diffs.forEach { d ->
                Text("${d.path}  +${d.added} -${d.removed}", fontFamily = Mono, fontSize = 11.sp, fontWeight = FontWeight.SemiBold)
                Column(
                    Modifier.fillMaxWidth().heightIn(max = 220.dp).clip(RoundedCornerShape(6.dp)).background(Color.White)
                        .verticalScroll(rememberScrollState()).horizontalScroll(rememberScrollState()),
                ) {
                    d.lines.forEach { l ->
                        val bg = when (l.t) { "+" -> Color(0xFFE6F6EA); "-" -> Color(0xFFFCE8E6); else -> Color.Transparent }
                        Text("${l.t} ${l.text}", fontFamily = Mono, fontSize = 11.sp, maxLines = 1, softWrap = false, modifier = Modifier.background(bg).padding(horizontal = 6.dp))
                    }
                }
            }
        }
    }
}

@Composable
fun MarkdownText(src: String) {
    val blocks = remember(src) { parseMarkdown(src) }
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        blocks.forEach { b ->
            when (b) {
                is Block.Heading -> Text(
                    toAnnotated(b.spans), fontWeight = FontWeight.Bold,
                    fontSize = when (b.level) { 1 -> 20.sp; 2 -> 18.sp; else -> 16.sp },
                )
                is Block.Para -> Text(toAnnotated(b.spans), fontSize = 15.sp, lineHeight = 21.sp)
                is Block.Bullet -> Row(Modifier.padding(start = (b.indent * 14).dp)) {
                    Text(b.marker, fontSize = 15.sp, modifier = Modifier.width(22.dp), color = DC.muted)
                    Text(toAnnotated(b.spans), fontSize = 15.sp, lineHeight = 21.sp)
                }
                is Block.CodeBlock -> CodeBox(b.text, maxHeight = 320)
            }
        }
    }
}

private fun toAnnotated(spans: List<Span>): AnnotatedString = buildAnnotatedString {
    for (s in spans) when (s) {
        is Span.Text -> append(s.text)
        is Span.Bold -> withStyle(SpanStyle(fontWeight = FontWeight.Bold)) { append(s.text) }
        is Span.Italic -> withStyle(SpanStyle(fontStyle = FontStyle.Italic)) { append(s.text) }
        is Span.Code -> withStyle(SpanStyle(fontFamily = Mono, fontSize = 13.sp, background = Color(0xFFEFEFF2))) { append(s.text) }
        is Span.Link -> withLink(LinkAnnotation.Url(s.url, TextLinkStyles(SpanStyle(color = DC.accent, textDecoration = TextDecoration.Underline)))) { append(s.text) }
    }
}

@Composable
private fun Composer(vm: DashyViewModel, agentId: String, enabled: Boolean, working: Boolean) {
    var text by rememberSaveable(agentId) { mutableStateOf("") }
    val atts = remember { mutableStateListOf<Pair<ImagePayload, Bitmap>>() }
    val scope = rememberCoroutineScope()
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia(4)) { uris ->
        scope.launch {
            for (u in uris) if (atts.size < 4) vm.encodeImage(u)?.let { atts.add(it) }
        }
    }
    Column(Modifier.padding(horizontal = 8.dp, vertical = 6.dp)) {
        if (atts.isNotEmpty()) Row(Modifier.horizontalScroll(rememberScrollState()).padding(bottom = 6.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            atts.forEachIndexed { i, (_, bmp) ->
                Box {
                    Image(bmp.asImageBitmap(), null, Modifier.size(56.dp).clip(RoundedCornerShape(8.dp)), contentScale = ContentScale.Crop)
                    Icon(
                        Icons.Default.Close, "Remove",
                        Modifier.align(Alignment.TopEnd).size(18.dp).clip(CircleShape).background(Color(0xAA000000)).clickable { atts.removeAt(i) }.padding(2.dp),
                        tint = Color.White,
                    )
                }
            }
        }
        Row(verticalAlignment = Alignment.Bottom) {
            IconButton(
                onClick = { picker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) },
                enabled = atts.size < 4,
            ) { Icon(Icons.Default.AddPhotoAlternate, "Attach image", tint = DC.muted) }
            OutlinedTextField(
                text, { text = it }, Modifier.weight(1f), placeholder = { Text("Message") },
                maxLines = 5, shape = RoundedCornerShape(20.dp),
            )
            if (working) IconButton(onClick = { vm.stop(agentId) }, enabled = enabled) {
                Icon(Icons.Default.Stop, "Stop", tint = if (enabled) DC.err else DC.faint)
            }
            val canSend = enabled && (text.isNotBlank() || atts.isNotEmpty())
            IconButton(
                onClick = {
                    vm.send(agentId, text.trim(), atts.map { it.first }) { ok -> if (ok) { text = ""; atts.clear() } }
                },
                enabled = canSend,
            ) { Icon(Icons.AutoMirrored.Filled.Send, "Send", tint = if (canSend) DC.accent else DC.faint) }
        }
    }
}
