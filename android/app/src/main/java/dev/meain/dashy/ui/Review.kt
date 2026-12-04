package dev.meain.dashy.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material.icons.filled.CheckBox
import androidx.compose.material.icons.filled.CheckBoxOutlineBlank
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import dev.meain.dashy.findLines
import dev.meain.dashy.stepMatch
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.filled.Forum
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Badge
import androidx.compose.material3.BadgedBox
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.viewmodel.compose.viewModel
import dev.meain.dashy.ConnectionState
import dev.meain.dashy.DashyViewModel
import dev.meain.dashy.MAX_LINE_CHARS
import dev.meain.dashy.ReviewComment
import dev.meain.dashy.RvCommit
import dev.meain.dashy.RvFile
import dev.meain.dashy.RvLine
import dev.meain.dashy.Selection
import dev.meain.dashy.clipLine
import dev.meain.dashy.commentsByLine
import dev.meain.dashy.commentsForFile
import dev.meain.dashy.commitCounts
import dev.meain.dashy.draftCount
import dev.meain.dashy.draftIds
import dev.meain.dashy.lineAnchor
import dev.meain.dashy.progressText
import dev.meain.dashy.tapLine

/** A page with a back arrow, optional actions and a bottom bar, used by Review, Comments and the browser. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun RvPage(
    title: String, subtitle: String?, snackbar: SnackbarHostState, onBack: () -> Unit, vm: DashyViewModel, rv: ReviewViewModel,
    actions: @Composable RowScope.() -> Unit = {}, bottomBar: @Composable () -> Unit = {},
    content: @Composable (PaddingValues) -> Unit,
) {
    val conn by vm.connection.collectAsState()
    val host by vm.hostName.collectAsState()
    LaunchedEffect(Unit) { rv.messages.collect { snackbar.showSnackbar(it) } }
    Scaffold(
        containerColor = DC.bg,
        snackbarHost = { SnackbarHost(snackbar) },
        topBar = {
            Column {
                TopAppBar(
                    navigationIcon = { IconButton(onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") } },
                    title = {
                        Column {
                            Text(title, fontWeight = FontWeight.Bold, fontSize = 17.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            if (!subtitle.isNullOrBlank()) Text(subtitle, fontSize = 12.sp, color = DC.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                    },
                    actions = actions,
                    colors = TopAppBarDefaults.topAppBarColors(containerColor = DC.bg),
                )
                ConnectionStrip(conn, host)
            }
        },
        bottomBar = bottomBar,
        content = content,
    )
}

@Composable
internal fun Pill(text: String, color: Color) {
    Text(
        text, color = color, fontSize = 11.sp, fontWeight = FontWeight.SemiBold,
        modifier = Modifier.clip(RoundedCornerShape(50)).background(color.copy(alpha = 0.14f)).padding(horizontal = 8.dp, vertical = 2.dp),
    )
}

internal fun commitStateColor(state: String) = when (state) {
    "reviewed" -> DC.work
    "partial" -> DC.need
    "changed" -> DC.err
    else -> DC.accent
}

internal fun commentStateColor(state: String) = when (state) {
    "draft" -> DC.need
    "sent" -> DC.accent
    else -> DC.work
}

/** Comments icon with the draft count as a badge. */
@Composable
internal fun CommentsAction(drafts: Int, onClick: () -> Unit) {
    IconButton(onClick) {
        if (drafts > 0) BadgedBox({ Badge(containerColor = DC.need) { Text("$drafts") } }) { Icon(Icons.Default.Forum, "Comments") }
        else Icon(Icons.Default.Forum, "Comments")
    }
}

@Composable
fun ReviewScreen(
    vm: DashyViewModel, agentId: String, snackbar: SnackbarHostState,
    onBack: () -> Unit, onComments: () -> Unit, onBrowse: () -> Unit,
) {
    val rv: ReviewViewModel = viewModel()
    val conn by vm.connection.collectAsState()
    val enabled = conn is ConnectionState.Connected
    LaunchedEffect(agentId, enabled) {
        rv.attach(agentId)
        if (enabled) { rv.loadRepos(); rv.refreshComments() }
    }
    LaunchedEffect(rv.comments) { if (rv.commentsLoaded) vm.setDrafts(draftCount(rv.comments)) }
    val deep = rv.diffPath != null || rv.commit != null
    BackHandler(deep) { if (rv.diffPath != null) rv.closeDiff() else rv.closeCommit() }
    val back = { if (rv.diffPath != null) rv.closeDiff() else if (rv.commit != null) rv.closeCommit() else onBack() }
    val drafts = draftCount(rv.comments)

    val file = rv.diffPath
    val commit = rv.commit
    var sel by remember(file, commit?.id) { mutableStateOf<Selection?>(null) }
    var composing by remember(file, commit?.id) { mutableStateOf(false) }
    var confirmSend by remember { mutableStateOf(false) }
    if (confirmSend) AlertDialog(
        onDismissRequest = { confirmSend = false },
        title = { Text("Send $drafts draft${if (drafts == 1) "" else "s"}?") },
        text = { Text("They go to the agent as one message.") },
        confirmButton = { TextButton({ confirmSend = false; rv.sendDrafts(draftIds(rv.comments)) {} }) { Text("Send") } },
        dismissButton = { TextButton({ confirmSend = false }) { Text("Cancel") } },
        containerColor = DC.card,
    )

    RvPage(
        title = when {
            file != null -> file.substringAfterLast('/')
            commit != null -> commit.subject.ifBlank { commit.shortId }
            else -> "Review"
        },
        subtitle = when {
            file != null -> file.substringBeforeLast('/', "")
            commit != null -> listOf(commit.shortId, commit.author).filter { it.isNotBlank() }.joinToString(" · ")
            else -> null
        },
        snackbar = snackbar, onBack = back, vm = vm, rv = rv,
        actions = {
            // Drafts are sent from the header so the review loop ends where it starts.
            if (drafts > 0 && enabled && file == null) Button(
                { confirmSend = true }, modifier = Modifier.height(34.dp), shape = RoundedCornerShape(17.dp),
                contentPadding = PaddingValues(horizontal = 14.dp),
            ) { Text("Send $drafts", fontSize = 13.sp) }
            IconButton(onBrowse) { Icon(Icons.Default.Folder, "Browse files") }
            CommentsAction(drafts, onComments)
        },
        bottomBar = {
            val d = rv.diff
            if (file != null && d != null) DiffBottomBar(rv, d.reviewed, sel, d.lines, onComment = { composing = true }, onClear = { sel = null })
        },
    ) { pad ->
        Box(Modifier.padding(pad).fillMaxSize()) {
            when {
                file != null -> DiffView(rv, sel) { sel = tapLine(sel, it) }
                commit != null -> CommitView(rv, enabled)
                else -> CommitList(rv, enabled)
            }
        }
    }

    val d = rv.diff
    val s = sel
    if (composing && s != null && d != null && commit != null) {
        val a = lineAnchor(d.lines, s.range)
        if (a != null) {
            CommentComposer(
                label = "${d.path}:${a.start}" + if (a.end > a.start) "-${a.end}" else "",
                quoted = a.quoted,
                onDismiss = { composing = false },
            ) { body, reset ->
                rv.addComment(d.path, commit.id, rv.repo?.root, a.start, a.end, a.oldSide, a.quoted, body) { ok ->
                    if (ok) { composing = false; sel = null } else reset()
                }
            }
        } else composing = false
    }
}

@Composable
private fun CommitList(rv: ReviewViewModel, enabled: Boolean) {
    val repos = rv.repos
    Column(Modifier.fillMaxSize()) {
        if (repos.size > 1) {
            Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp, vertical = 4.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                repos.forEach { r ->
                    FilterChip(selected = r.root == rv.repo?.root, onClick = { rv.selectRepo(r.root) }, label = { Text("${r.name} · ${r.kind}") })
                }
            }
        }
        val repo = rv.repo
        LazyColumn(contentPadding = PaddingValues(12.dp, 4.dp, 12.dp, 24.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            when {
                repo == null -> item {
                    Text(if (rv.reposLoading) "Loading…" else if (enabled) "No repositories." else "Waiting for the Mac…", color = DC.muted, modifier = Modifier.padding(24.dp))
                }
                else -> {
                    repo.error?.let { e -> item { Text(e, color = DC.err, fontSize = 13.sp) } }
                    if (repo.commits.isEmpty() && repo.error == null) item { Text("Nothing to review here.", color = DC.muted, modifier = Modifier.padding(24.dp)) }
                    items(repo.commits, key = { it.id + it.commitId }) { c -> CommitRow(c) { rv.openCommit(c) } }
                }
            }
        }
    }
}

@Composable
private fun CommitRow(c: RvCommit, onClick: () -> Unit) {
    Column(Modifier.fillMaxWidth().card().clickable(onClick = onClick).padding(12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Pill(c.state, commitStateColor(c.state))
            if (c.isWorkingCopy) Pill("working copy", DC.done)
            Spacer(Modifier.weight(1f))
            commitCounts(c)?.let { Text(it, fontFamily = Mono, fontSize = 12.sp, color = DC.muted) }
        }
        Text(c.subject.ifBlank { "(no description)" }, fontWeight = FontWeight.SemiBold, fontSize = 14.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
        Text(
            listOf(c.shortId, c.author, relTime(c.date)).filter { it.isNotBlank() }.joinToString(" · "),
            fontFamily = Mono, fontSize = 11.sp, color = DC.muted, maxLines = 1, overflow = TextOverflow.Ellipsis,
        )
    }
}

@Composable
private fun CommitView(rv: ReviewViewModel, enabled: Boolean) {
    val files = rv.commitFiles
    val c = rv.commit
    LazyColumn(contentPadding = PaddingValues(12.dp, 4.dp, 12.dp, 24.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (files == null) {
            item { Text(if (rv.commitLoading) "Loading…" else "Could not load the commit.", color = DC.muted, modifier = Modifier.padding(24.dp)) }
            return@LazyColumn
        }
        item {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                if (files.body.isNotBlank()) Text(files.body.trim(), fontSize = 13.sp, color = DC.muted, maxLines = 8, overflow = TextOverflow.Ellipsis)
                Text(progressText(files.files), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = if (files.files.isNotEmpty() && files.files.all { it.reviewed }) DC.work else DC.text)
                val all = files.files.isNotEmpty() && files.files.all { it.reviewed }
                if (all) OutlinedButton({ rv.markCommit(false) }, enabled = enabled, modifier = Modifier.fillMaxWidth().height(44.dp), shape = RoundedCornerShape(12.dp)) { Text("Unmark commit") }
                else Button({ rv.markCommit(true) }, enabled = enabled && c != null, modifier = Modifier.fillMaxWidth().height(44.dp), shape = RoundedCornerShape(12.dp)) { Text("Mark commit reviewed") }
            }
        }
        if (files.files.isEmpty()) item { Text("No file changes.", color = DC.muted) }
        items(files.files, key = { it.path }) { f -> FileRow(f) { rv.openFile(f.path) } }
    }
}

@Composable
private fun FileRow(f: RvFile, onClick: () -> Unit) {
    Row(Modifier.fillMaxWidth().card().clickable(onClick = onClick).padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
        val sc = when (f.status.firstOrNull()?.uppercaseChar()) { 'A' -> DC.work; 'D' -> DC.err; else -> DC.accent }
        Text(
            f.status.take(1).uppercase().ifBlank { "M" }, color = sc, fontFamily = Mono, fontWeight = FontWeight.Bold, fontSize = 12.sp,
            modifier = Modifier.width(22.dp),
        )
        Column(Modifier.weight(1f)) {
            Text(f.path.substringAfterLast('/'), fontFamily = Mono, fontWeight = FontWeight.SemiBold, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if ('/' in f.path) Text(f.path.substringBeforeLast('/'), fontFamily = Mono, fontSize = 11.sp, color = DC.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        if (f.isBinary) Text("bin  ", fontSize = 11.sp, color = DC.muted)
        else {
            Text("+${f.added}", fontFamily = Mono, fontSize = 12.sp, color = DC.work)
            Text(" -${f.removed}", fontFamily = Mono, fontSize = 12.sp, color = DC.err)
        }
        if (f.reviewed) Icon(Icons.Default.Check, "Reviewed", tint = DC.work, modifier = Modifier.padding(start = 8.dp).size(18.dp))
        else Spacer(Modifier.width(26.dp))
    }
}

@Composable
private fun DiffView(rv: ReviewViewModel, sel: Selection?, onTap: (Int) -> Unit) {
    val d = rv.diff
    if (d == null) {
        Text(if (rv.diffLoading) "Loading…" else "Could not load the diff.", color = DC.muted, modifier = Modifier.padding(24.dp))
        return
    }
    val mine = commentsForFile(rv.comments, rv.repo?.root, d.path, rv.commit)
    val byLine = remember(d, mine) { commentsByLine(d.lines, mine) }
    var finding by remember { mutableStateOf(false) }
    var query by remember { mutableStateOf("") }
    var at by remember { mutableStateOf(0) }
    var menu by remember { mutableStateOf(false) }
    val matches = remember(d.lines, query) { findLines(d.lines, query) }
    val list = rememberLazyListState()
    LaunchedEffect(matches, at) { matches.getOrNull(at)?.let { list.animateScrollToItem(maxOf(0, it - 4)) } }
    Column(Modifier.fillMaxSize()) {
        Row(Modifier.padding(start = 12.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("+${d.added}", fontFamily = Mono, fontSize = 12.sp, color = DC.work)
            Text("  -${d.removed}", fontFamily = Mono, fontSize = 12.sp, color = DC.err)
            if (d.ignoresWhitespace) Text("  whitespace hidden", fontSize = 11.sp, color = DC.muted)
            Spacer(Modifier.weight(1f))
            if (d.reviewed) Pill("reviewed", DC.work)
            IconButton({ finding = !finding; if (!finding) query = "" }) { Icon(Icons.Default.Search, "Find in diff", tint = if (finding) DC.accent else DC.muted) }
            Box {
                IconButton({ menu = true }) { Icon(Icons.Default.MoreVert, "Diff options", tint = DC.muted) }
                DropdownMenu(menu, { menu = false }) {
                    DropdownMenuItem(
                        text = { Text("Ignore whitespace") },
                        leadingIcon = { Icon(if (rv.ignoreWhitespace) Icons.Default.CheckBox else Icons.Default.CheckBoxOutlineBlank, null, tint = DC.accent) },
                        onClick = { menu = false; rv.changeIgnoreWhitespace(!rv.ignoreWhitespace) },
                    )
                }
            }
        }
        if (finding) Row(
            Modifier.padding(horizontal = 12.dp, vertical = 2.dp).fillMaxWidth().card().padding(start = 10.dp, end = 2.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            PlainField(query, { query = it; at = 0 }, Modifier.weight(1f), placeholder = "Find in diff", clearable = true)
            Text(
                when { query.isBlank() -> ""; matches.isEmpty() -> "No matches"; else -> "${at + 1} of ${matches.size}" },
                fontSize = 12.sp, color = DC.muted, modifier = Modifier.padding(horizontal = 6.dp),
            )
            IconButton({ at = stepMatch(at, matches.size, back = true) }, enabled = matches.isNotEmpty()) { Icon(Icons.Default.KeyboardArrowUp, "Previous match") }
            IconButton({ at = stepMatch(at, matches.size, back = false) }, enabled = matches.isNotEmpty()) { Icon(Icons.Default.KeyboardArrowDown, "Next match") }
        }
        if (d.isBinary) {
            Text("Binary file, no diff to show.", color = DC.muted, modifier = Modifier.padding(12.dp))
            return@Column
        }
        if (d.whitespaceOnly) {
            Text("No changes besides whitespace.", color = DC.muted, modifier = Modifier.padding(12.dp))
            return@Column
        }
        CodeView(
            d.lines, twoGutters = true, comments = byLine, sel = sel, onTap = onTap, modifier = Modifier.weight(1f).fillMaxWidth(),
            listState = list, found = matches.toSet(), current = matches.getOrNull(at),
            footer = {
                if (d.truncated) item { Text("Diff truncated at 3000 lines.", color = DC.need, fontSize = 12.sp, modifier = Modifier.padding(12.dp)) }
            },
        )
    }
}

@Composable
private fun DiffBottomBar(rv: ReviewViewModel, reviewed: Boolean, sel: Selection?, lines: List<RvLine>, onComment: () -> Unit, onClear: () -> Unit) {
    val a = sel?.let { lineAnchor(lines, it.range) }
    Column(Modifier.fillMaxWidth().background(DC.card).padding(10.dp)) {
        if (a != null) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(onComment, modifier = Modifier.weight(1f).height(44.dp), shape = RoundedCornerShape(12.dp)) {
                    Text(if (a.end > a.start) "Comment on lines ${a.start}–${a.end}" else "Comment on line ${a.start}")
                }
                TextButton(onClear) { Text("Clear") }
            }
        } else if (reviewed) {
            OutlinedButton({ rv.diffPath?.let(rv::unmarkFile) }, modifier = Modifier.fillMaxWidth().height(44.dp), shape = RoundedCornerShape(12.dp)) { Text("Reviewed, tap to unmark") }
        } else {
            Button(rv::markAndAdvance, enabled = !rv.marking && !rv.diffLoading, modifier = Modifier.fillMaxWidth().height(44.dp), shape = RoundedCornerShape(12.dp)) { Text("Mark reviewed and next") }
        }
    }
}

/**
 * Monospace lines with gutters, +/- colouring, tap-to-select and comments under their lines. Long lines scroll sideways;
 * every row gets the same computed width so the backgrounds line up.
 */
@Composable
internal fun CodeView(
    lines: List<RvLine>, twoGutters: Boolean, comments: Map<Int, List<ReviewComment>>, sel: Selection?, onTap: (Int) -> Unit,
    modifier: Modifier = Modifier, footer: LazyListScope.() -> Unit = {},
    listState: LazyListState? = null, found: Set<Int> = emptySet(), current: Int? = null,
) {
    val maxChars = remember(lines) { minOf(lines.maxOfOrNull { it.text.length } ?: 0, MAX_LINE_CHARS) }
    val charW = with(LocalDensity.current) { 11.sp.toDp() * 0.62f }
    val gutterChars = if (twoGutters) 11 else 6
    val screen = LocalConfiguration.current.screenWidthDp.dp
    val width = maxOf(charW * (maxChars + gutterChars + 2) + 12.dp, screen)
    val range = sel?.range
    Box(modifier.background(DC.codeBg).horizontalScroll(rememberScrollState())) {
        LazyColumn(Modifier.width(width).fillMaxSize(), state = listState ?: rememberLazyListState()) {
            items(lines.size) { i ->
                val l = lines[i]
                val (bg, fg) = when (l.t) {
                    "+" -> Color(0x3328A745) to Color(0xFFB7F0C4)
                    "-" -> Color(0x33D93126) to Color(0xFFFFC2BD)
                    "@" -> Color(0x330A66E6) to Color(0xFF9CC4FF)
                    else -> Color.Transparent to DC.codeFg
                }
                val picked = range != null && i in range && l.t != "@"
                val num = { n: Int? -> (n?.toString() ?: "").padStart(4) }
                val prefix = when (l.t) { "+", "-" -> "${l.t} "; "@" -> ""; else -> "  " }
                val gutter = when {
                    l.t == "@" -> ""
                    twoGutters -> num(l.old) + num(l.new) + " "
                    else -> num(l.new) + " "
                }
                Text(
                    gutter + prefix + clipLine(l.text), color = fg, fontFamily = Mono, fontSize = 11.sp, softWrap = false, maxLines = 1,
                    modifier = Modifier.fillMaxWidth()
                        .background(
                            when {
                                picked -> DC.accent.copy(alpha = 0.35f)
                                i == current -> Color(0x88F59A3C)
                                i in found -> Color(0x40F59A3C)
                                else -> bg
                            },
                        )
                        .let { if (l.t != "@") it.clickable { onTap(i) } else it }
                        .padding(horizontal = 6.dp),
                )
                comments[i]?.forEach { c ->
                    Box(Modifier.width(screen).padding(8.dp)) { CommentCard(c, actions = false) }
                }
            }
            footer()
        }
    }
}

/** Text box for a new line comment; saved as a draft. */
@Composable
internal fun CommentComposer(label: String, quoted: List<String>, onDismiss: () -> Unit, onSave: (String, () -> Unit) -> Unit) {
    var body by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    AlertDialog(
        onDismissRequest = { if (!busy) onDismiss() },
        title = { Text("Comment on $label", fontSize = 15.sp, fontFamily = Mono) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                if (quoted.isNotEmpty()) {
                    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp)).background(DC.codeBg).padding(8.dp)) {
                        quoted.take(4).forEach { Text(it, color = DC.codeFg, fontFamily = Mono, fontSize = 11.sp, maxLines = 1, overflow = TextOverflow.Ellipsis) }
                        if (quoted.size > 4) Text("… ${quoted.size - 4} more", color = DC.faint, fontSize = 11.sp)
                    }
                }
                PlainField(body, { body = it }, Modifier.fillMaxWidth(), placeholder = "Comment", singleLine = false, minLines = 3, maxLines = 8)
            }
        },
        confirmButton = {
            TextButton({ busy = true; onSave(body.trim()) { busy = false } }, enabled = body.isNotBlank() && !busy) { Text("Save draft") }
        },
        dismissButton = { TextButton(onDismiss, enabled = !busy) { Text("Cancel") } },
        containerColor = DC.card,
    )
}
