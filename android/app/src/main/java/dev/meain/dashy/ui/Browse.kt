package dev.meain.dashy.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Code
import androidx.compose.material.icons.filled.Language
import androidx.compose.material.icons.automirrored.filled.OpenInNew
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.ExpandLess
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.viewmodel.compose.viewModel
import dev.meain.dashy.ConnectionState
import dev.meain.dashy.DashyViewModel
import dev.meain.dashy.FsFile
import dev.meain.dashy.Selection
import dev.meain.dashy.buildTreeRows
import dev.meain.dashy.commentsByLine
import dev.meain.dashy.commentsForFile
import dev.meain.dashy.draftCount
import dev.meain.dashy.groupHits
import dev.meain.dashy.hitRanges
import dev.meain.dashy.searchSummary
import dev.meain.dashy.trimHit
import dev.meain.dashy.humanSize
import dev.meain.dashy.lineAnchor
import dev.meain.dashy.tapLine
import dev.meain.dashy.textLines

/** The first save of a session asks for confirmation. */
private object SaveConfirmed { var done = false }

@Composable
fun BrowseScreen(
    vm: DashyViewModel, agentId: String, snackbar: SnackbarHostState, openAbsolute: String? = null,
    openLine: Int? = null, openRepo: String? = null, openOutside: Boolean = false, onBack: () -> Unit,
) {
    val rv: ReviewViewModel = viewModel()
    val conn by vm.connection.collectAsState()
    val enabled = conn is ConnectionState.Connected
    // Arrived from a file in the thread's Files tab: open just that file, and skip the folder listing (slow in big projects).
    var opened by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(agentId, enabled) {
        rv.attach(agentId)
        if (enabled) {
            if (openAbsolute != null) {
                if (!opened) {
                    opened = true
                    rv.closeBrowserFile()
                    // A chat link: the Mac has resolved the file, so open it directly, at its line.
                    rv.openLine = openLine
                    when {
                        openOutside -> rv.openOutsideFile(openAbsolute)
                        openRepo != null -> rv.openInRepo(openRepo, openAbsolute.removePrefix(openRepo.trimEnd('/') + "/"))
                        else -> rv.openAbsoluteFile(openAbsolute)
                    }
                }
            } else if (!rv.treeLoaded) rv.loadTree()
            if (rv.repos.isEmpty()) rv.loadRepos()
        }
    }
    LaunchedEffect(rv.comments) { if (rv.commentsLoaded) vm.setDrafts(draftCount(rv.comments)) }

    var askDiscard by rememberSaveable { mutableStateOf(false) }
    var showSource by rememberSaveable { mutableStateOf(false) }
    val editing = rv.editing
    val draft = rv.draft
    val path = rv.openPath
    val file = rv.openFile
    val dirty = editing && file != null && draft != file.text.orEmpty()

    fun leaveFile() { rv.editing = false; rv.closeBrowserFile() }
    val back: () -> Unit = {
        when {
            editing -> if (dirty) askDiscard = true else rv.editing = false
            // Opened from the thread: back goes to the thread, not to a tree that was never loaded.
            path != null -> { leaveFile(); if (openAbsolute != null) onBack() }
            else -> onBack()
        }
    }
    BackHandler(path != null) { back() }

    RvPage(
        title = path?.substringAfterLast('/') ?: "Files",
        subtitle = path?.substringBeforeLast('/', "")?.let { if (rv.outside) "$it · read-only" else it } ?: rv.treeRoot?.substringAfterLast('/'),
        snackbar = snackbar, onBack = back, vm = vm, rv = rv,
        actions = {
            if (path != null && !editing && !rv.outside) {
                val ctx = androidx.compose.ui.platform.LocalContext.current
                IconButton({ rv.fetchRaw(path) { openInOtherApp(ctx, path, it) } }) { Icon(Icons.AutoMirrored.Filled.OpenInNew, "Open in another app") }
                if (canRenderPath(path) && file?.text != null) IconButton({ showSource = !showSource }) {
                    Icon(if (showSource) Icons.Default.Language else Icons.Default.Code, if (showSource) "Show rendered" else "Show source")
                }
            }
            if (path != null && file != null && !editing && !rv.outside && !file.binary && !file.tooLarge && file.text != null) {
                IconButton({ rv.draft = file.text.orEmpty(); rv.editing = true }) { Icon(Icons.Default.Edit, "Edit") }
            }
        },
    ) { pad ->
        val images: suspend (String) -> dev.meain.dashy.MdImageResult = remember(agentId) { { src -> vm.loadImage(agentId, src) } }
        androidx.compose.runtime.CompositionLocalProvider(LocalMdImages provides images) {
        Box(Modifier.padding(pad).fillMaxSize()) {
            when {
                path == null -> TreeView(rv, enabled)
                editing -> EditView(rv, file, draft, { rv.draft = it }, dirty, enabled, onDiscard = { if (dirty) askDiscard = true else rv.editing = false }) { rv.editing = false }
                else -> FileView(rv, path, file, showSource)
            }
        }
        }
    }

    if (askDiscard) AlertDialog(
        onDismissRequest = { askDiscard = false },
        title = { Text("Discard your edits?") },
        confirmButton = { TextButton({ askDiscard = false; rv.editing = false }) { Text("Discard", color = DC.err) } },
        dismissButton = { TextButton({ askDiscard = false }) { Text("Keep editing") } },
        containerColor = DC.card,
    )
}

@Composable
private fun TreeView(rv: ReviewViewModel, enabled: Boolean) {
    val filter = rv.query
    var expanded by remember { mutableStateOf(setOf<String>()) }
    val content = rv.contentMode
    val rows = remember(rv.tree, expanded, filter) { buildTreeRows(rv.tree, expanded, if (content) "" else filter) }
    // Typing, Case, Regex and the repo all search again, after a short pause.
    LaunchedEffect(rv.query, rv.contentMode, rv.searchCase, rv.searchRegex, rv.treeRoot) {
        if (rv.contentMode && rv.query.isNotBlank()) kotlinx.coroutines.delay(350)
        rv.runSearch()
    }
    Column(Modifier.fillMaxSize()) {
        PlainField(
            filter, { rv.query = it }, Modifier.fillMaxWidth().padding(horizontal = 16.dp),
            placeholder = if (content) "Search inside files" else "Filter files",
            icon = Icons.Default.Search, clearable = true,
        )
        Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            FilterChip(selected = content, onClick = { rv.contentMode = !content }, label = { Text("Content") })
            if (content) {
                FilterChip(selected = rv.searchCase, onClick = { rv.searchCase = !rv.searchCase }, label = { Text("Case") })
                FilterChip(selected = rv.searchRegex, onClick = { rv.searchRegex = !rv.searchRegex }, label = { Text("Regex") })
            }
        }
        if (rv.repos.size > 1) {
            Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                rv.repos.forEach { r ->
                    FilterChip(selected = r.root == rv.treeRoot, onClick = { expanded = emptySet(); rv.loadTree(r.root) }, label = { Text(r.name) })
                }
            }
        }
        if (content) { SearchResults(rv); return@Column }
        if (rv.treeTruncated) Text("Only the first files are listed.", fontSize = 12.sp, color = DC.need, modifier = Modifier.padding(horizontal = 12.dp))
        LazyColumn(Modifier.fillMaxSize()) {
            if (rows.isEmpty()) item {
                Text(
                    when {
                        !rv.treeLoaded -> if (enabled) "Loading…" else "Waiting for the Mac…"
                        filter.isNotBlank() -> "No files match."
                        else -> "No files."
                    },
                    color = DC.muted, modifier = Modifier.padding(24.dp),
                )
            }
            items(rows, key = { (if (it.isDir) "d:" else "f:") + it.path }) { r ->
                Row(
                    Modifier.fillMaxWidth().clickable {
                        if (r.isDir) expanded = if (r.path in expanded) expanded - r.path else expanded + r.path
                        else rv.openBrowserFile(r.path)
                    }.padding(start = (12 + r.depth * 16).dp, end = 12.dp, top = 9.dp, bottom = 9.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Icon(if (r.isDir) Icons.Default.Folder else Icons.Default.Description, null, tint = if (r.isDir) DC.accent else DC.faint, modifier = Modifier.size(18.dp))
                    Spacer(Modifier.width(8.dp))
                    Text(r.name, fontFamily = Mono, fontSize = 13.sp, fontWeight = if (r.isDir) FontWeight.SemiBold else FontWeight.Normal, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                    if (r.isDir) Icon(if (r.expanded) Icons.Default.ExpandLess else Icons.Default.ExpandMore, null, tint = DC.faint, modifier = Modifier.size(18.dp))
                }
            }
        }
    }
}

@Composable
private fun SearchResults(rv: ReviewViewModel) {
    val r = rv.searchResult
    val groups = remember(r) { r?.let { groupHits(it.hits) }.orEmpty() }
    LazyColumn(Modifier.fillMaxSize()) {
        item {
            Text(
                when {
                    rv.query.isBlank() -> "Type to search inside the files."
                    rv.searching -> "Searching…"
                    r == null -> ""
                    else -> searchSummary(r)
                },
                fontSize = 12.sp, color = if (r?.truncated == true && !rv.searching) DC.need else DC.muted,
                modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
            )
        }
        groups.forEach { (path, hits) ->
            item(key = "p:$path") {
                Text(path, fontFamily = Mono, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = DC.accent, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 8.dp))
            }
            items(hits, key = { "h:${it.path}:${it.line}" }) { h0 ->
                val h = remember(h0) { trimHit(h0) }
                val spans = remember(h) { hitRanges(h) }
                val styled = remember(h) {
                    androidx.compose.ui.text.buildAnnotatedString {
                        append(h.text)
                        spans.forEach { addStyle(androidx.compose.ui.text.SpanStyle(background = androidx.compose.ui.graphics.Color(0x66F59A3C), fontWeight = FontWeight.Bold), it.first, it.last + 1) }
                    }
                }
                Row(Modifier.fillMaxWidth().clickable { rv.openHit(h.path, h.line) }.padding(horizontal = 16.dp, vertical = 5.dp), verticalAlignment = Alignment.Top) {
                    Text(h.line.toString(), fontFamily = Mono, fontSize = 11.sp, color = DC.faint, modifier = Modifier.width(40.dp))
                    Text(styled, fontFamily = Mono, fontSize = 12.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
                }
            }
        }
    }
}

@Composable
private fun FileView(rv: ReviewViewModel, path: String, file: FsFile?, showSource: Boolean) {
    var sel by remember(path) { mutableStateOf<Selection?>(null) }
    var composing by remember(path) { mutableStateOf(false) }
    when {
        file == null -> Text(if (rv.fileLoading) "Loading…" else "Could not open the file.", color = DC.muted, modifier = Modifier.padding(24.dp))
        isImagePath(path) && file.data != null -> ImageFileView(file)
        isHtmlPath(path) && !showSource && file.text != null ->
            HtmlFileView(file.text, base = rv.reportBase(path), fetch = { b, r -> rv.fetchAsset(b, r) })
        isMarkdownPath(path) && !showSource && file.text != null ->
            Box(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp)) { MarkdownText(file.text) }
        file.binary -> Text("Binary file (${humanSize(file.size)}), not shown.", color = DC.muted, modifier = Modifier.padding(24.dp))
        file.tooLarge || file.text == null -> Text("Too large to open here (${humanSize(file.size)}, the limit is 1 MB).", color = DC.muted, modifier = Modifier.padding(24.dp))
        else -> {
            val lines = remember(file.text) { textLines(file.text) }
            val mine = commentsForFile(rv.comments, rv.treeRoot, path, null)
            val byLine = remember(lines, mine) { commentsByLine(lines, mine) }
            val anchor = sel?.let { lineAnchor(lines, it.range) }
            val list = androidx.compose.foundation.lazy.rememberLazyListState()
            // Arrived from a content hit: scroll to its line (one-based) and mark it.
            val hitLine = rv.openLine?.minus(1)?.takeIf { it in lines.indices }
            LaunchedEffect(file.text, hitLine) { if (hitLine != null) list.scrollToItem(maxOf(hitLine - 3, 0)) }
            Column(Modifier.fillMaxSize()) {
                CodeView(
                    lines, twoGutters = false, comments = byLine, sel = sel, onTap = { sel = tapLine(sel, it) }, modifier = Modifier.weight(1f).fillMaxWidth(),
                    listState = list, current = hitLine,
                )
                if (anchor != null && !rv.outside) Row(Modifier.fillMaxWidth().background(DC.card).padding(10.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button({ composing = true }, modifier = Modifier.weight(1f).height(44.dp), shape = RoundedCornerShape(12.dp)) {
                        Text(if (anchor.end > anchor.start) "Comment on lines ${anchor.start}–${anchor.end}" else "Comment on line ${anchor.start}")
                    }
                    TextButton({ sel = null }) { Text("Clear") }
                }
            }
            if (composing && anchor != null) CommentComposer(
                label = "$path:${anchor.start}" + if (anchor.end > anchor.start) "-${anchor.end}" else "",
                quoted = anchor.quoted, onDismiss = { composing = false },
            ) { body, reset ->
                rv.addComment(path, null, rv.treeRoot, anchor.start, anchor.end, false, anchor.quoted, body) { ok ->
                    if (ok) { composing = false; sel = null } else reset()
                }
            }
        }
    }
}

@Composable
private fun EditView(
    rv: ReviewViewModel, file: FsFile?, draft: String, onChange: (String) -> Unit, dirty: Boolean, enabled: Boolean,
    onDiscard: () -> Unit, onSaved: () -> Unit,
) {
    var confirm by remember { mutableStateOf(false) }
    var saving by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var overwrite by remember { mutableStateOf(false) }
    val clipboard = LocalClipboardManager.current
    val path = rv.openPath

    fun save() {
        saving = true
        rv.saveFile(draft) { err ->
            saving = false
            if (err == null) { SaveConfirmed.done = true; onSaved() } else error = err
        }
    }

    Column(Modifier.fillMaxSize().padding(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        OutlinedTextField(
            draft, onChange, Modifier.weight(1f).fillMaxWidth(),
            textStyle = TextStyle(fontFamily = Mono, fontSize = 12.sp),
        )
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedButton(onDiscard, modifier = Modifier.weight(1f).height(44.dp), shape = RoundedCornerShape(12.dp)) { Text("Discard") }
            Button(
                { if (SaveConfirmed.done) save() else confirm = true },
                enabled = enabled && dirty && !saving && file != null,
                modifier = Modifier.weight(1f).height(44.dp), shape = RoundedCornerShape(12.dp),
            ) { Text(if (saving) "Saving…" else "Save") }
        }
    }
    if (confirm) AlertDialog(
        onDismissRequest = { confirm = false },
        title = { Text("Save to the Mac?") },
        text = { Text("This overwrites ${path.orEmpty()} on the Mac.") },
        confirmButton = { TextButton({ confirm = false; save() }) { Text("Save") } },
        dismissButton = { TextButton({ confirm = false }) { Text("Cancel") } },
        containerColor = DC.card,
    )
    if (overwrite) AlertDialog(
        onDismissRequest = { overwrite = false },
        title = { Text("Overwrite the Mac's version?") },
        text = { Text("The changes made on the Mac to ${path.orEmpty()} are lost and replaced by your edits.") },
        confirmButton = {
            TextButton({
                overwrite = false
                saving = true
                rv.overwriteFile(draft) { err ->
                    saving = false
                    if (err == null) { SaveConfirmed.done = true; onSaved() } else error = err
                }
            }) { Text("Overwrite", color = DC.err) }
        },
        dismissButton = { TextButton({ overwrite = false }) { Text("Cancel") } },
        containerColor = DC.card,
    )
    error?.let { msg ->
        val changed = "changed on the Mac" in msg
        AlertDialog(
            onDismissRequest = { error = null },
            title = { Text(if (changed) "File changed on the Mac" else "Could not save") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(msg)
                    if (changed) {
                        TextButton({ clipboard.setText(AnnotatedString(draft)); rv.toast("Copied your edits") }) { Text("Copy my edits") }
                        TextButton({ error = null; overwrite = true }) { Text("Overwrite", color = DC.err) }
                    }
                }
            },
            confirmButton = {
                if (changed) TextButton({ error = null; path?.let { rv.openBrowserFile(it) }; onSaved() }) { Text("Reload") }
                else TextButton({ error = null }) { Text("OK") }
            },
            dismissButton = { if (changed) TextButton({ error = null }) { Text("Keep my edits") } },
            containerColor = DC.card,
        )
    }
}
