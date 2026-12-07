package dev.meain.dashy.ui

import android.content.Intent
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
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
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.meain.dashy.ConnectionState
import dev.meain.dashy.DashyViewModel
import dev.meain.dashy.NoteItem
import dev.meain.dashy.addNote
import dev.meain.dashy.archiveNote
import dev.meain.dashy.editNote
import dev.meain.dashy.notes
import dev.meain.dashy.orderNotes
import dev.meain.dashy.pinNote
import dev.meain.dashy.readNote
import dev.meain.dashy.removeNote
import kotlinx.coroutines.delay

/** The Notes tab: pinned first, then recent, with a search field. Tapping one opens the editor. */
@Composable
fun NotesTab(vm: DashyViewModel, enabled: Boolean, onOpen: (String) -> Unit) {
    var list by remember { mutableStateOf<List<NoteItem>?>(null) }
    var query by rememberSaveable { mutableStateOf("") }
    // Archived notes are their own list, never mixed in with the open ones.
    var archived by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(enabled, query, archived) {
        if (!enabled) return@LaunchedEffect
        list = null
        if (query.isNotBlank()) delay(250)
        vm.remote({ it.notes(query, archived) }) { list = it?.let(::orderNotes) ?: list }
    }
    Column(Modifier.fillMaxSize()) {
        Segmented(listOf("Notes", "Archived"), if (archived) 1 else 0) { archived = it == 1 }
        PlainField(
            query, { query = it }, Modifier.fillMaxWidth().padding(horizontal = 16.dp), placeholder = "Search notes",
            icon = androidx.compose.material.icons.Icons.Default.Search, clearable = true,
        )
        val l = list
        LazyColumn(contentPadding = PaddingValues(12.dp, 4.dp, 12.dp, 88.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            if (l == null) item { Text(if (enabled) "Loading…" else "Waiting for the Mac…", color = DC.muted, modifier = Modifier.padding(24.dp)) }
            if (l != null && l.isEmpty() && query.isBlank() && !archived) item {
                EmptyState(Icons.Default.Edit, "No notes", "Jot something down; it syncs with the Mac's notes drawer.")
            }
            if (l != null && l.isEmpty() && (query.isNotBlank() || archived)) item {
                Text(
                    when { query.isNotBlank() -> "No notes match."; archived -> "Nothing archived."; else -> "No notes. Tap + to write one." },
                    color = DC.muted, modifier = Modifier.padding(24.dp),
                )
            }
            val pinned = l.orEmpty().filter { it.pinned }
            val rest = l.orEmpty().filter { !it.pinned }
            if (pinned.isNotEmpty()) item { Section("Pinned") }
            items(pinned, key = { "p" + it.id }) { NoteCard(it, onOpen) }
            if (rest.isNotEmpty() && pinned.isNotEmpty()) item { Section("Recent") }
            items(rest, key = { "r" + it.id }) { NoteCard(it, onOpen) }
        }
    }
}

@Composable
private fun NoteCard(n: NoteItem, onOpen: (String) -> Unit) {
    Column(Modifier.fillMaxWidth().card().clickable { onOpen(n.id) }.padding(12.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(n.title.ifBlank { "Untitled" }, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (n.language != "md") Text(n.language, fontSize = 11.sp, color = DC.faint)
            Text(relTime(n.modified), fontSize = 11.sp, color = DC.faint, modifier = Modifier.padding(start = 8.dp))
        }
        if (n.preview.isNotBlank()) Text(n.preview.lines().first(), fontSize = 12.sp, color = DC.muted, maxLines = 2, overflow = TextOverflow.Ellipsis)
    }
}

/**
 * One note: source with a small key row, autosaved a moment after you stop typing, and a rendered preview for markdown.
 * A new note is only created on the Mac once it has text.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun NoteScreen(vm: DashyViewModel, noteId: String?, snackbar: SnackbarHostState, onBack: () -> Unit, onSendToAgent: (String) -> Unit) {
    val ctx = LocalContext.current
    val conn by vm.connection.collectAsState()
    val enabled = conn is ConnectionState.Connected
    var id by rememberSaveable { mutableStateOf(noteId) }
    var field by remember { mutableStateOf(TextFieldValue("")) }
    var loaded by remember { mutableStateOf(noteId == null) }
    var saved by rememberSaveable { mutableStateOf("") }
    val st by vm.settings.collectAsState()
    var language by rememberSaveable { mutableStateOf(if (noteId == null) st.notesType else "md") }
    var pinned by rememberSaveable { mutableStateOf(false) }
    var archivedNote by rememberSaveable { mutableStateOf(false) }
    var preview by rememberSaveable { mutableStateOf(false) }
    var menu by remember { mutableStateOf(false) }
    var confirmDelete by remember { mutableStateOf(false) }
    var status by remember { mutableStateOf("") }
    val text = field.text

    LaunchedEffect(noteId, enabled) {
        val n = noteId
        if (n != null && enabled && !loaded) vm.remote({ it.readNote(n) }) { r ->
            if (r != null) { field = TextFieldValue(r.text); saved = r.text; language = r.language; pinned = r.pinned; archivedNote = r.archived; loaded = true }
        }
    }

    fun save(done: () -> Unit = {}) {
        val t = field.text
        if (!loaded || t == saved || !enabled) return done()
        val current = id
        status = "Saving…"
        if (current == null) {
            if (t.isBlank()) return done()
            vm.remote({ it.addNote(t, language) }) { r -> if (r != null) { id = r.id; saved = t; status = "Saved" } else status = "Not saved"; done() }
        } else vm.remote({ it.editNote(current, t) }) { r -> if (r != null) { saved = t; status = "Saved" } else status = "Not saved"; done() }
    }
    LaunchedEffect(text, loaded) {
        if (loaded && text != saved) { delay(800); save() }
    }
    // Leaving the screen saves what is pending; the view model outlives the screen so the call still completes.
    DisposableEffect(Unit) { onDispose { save() } }
    BackHandler(preview) { preview = false }

    fun insert(s: String) {
        val sel = field.selection
        val next = field.text.replaceRange(sel.min, sel.max, s)
        field = TextFieldValue(next, TextRange(sel.min + s.length))
    }

    Scaffold(
        containerColor = DC.bg,
        snackbarHost = { SnackbarHost(snackbar) },
        topBar = {
            TopAppBar(
                navigationIcon = { IconButton({ save(); onBack() }) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") } },
                title = {
                    Column {
                        Text(text.lineSequence().firstOrNull { it.isNotBlank() }?.trimStart('#', ' ')?.ifBlank { null } ?: "New note", fontWeight = FontWeight.Bold, fontSize = 17.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(listOf(language, status).filter { it.isNotBlank() }.joinToString(" · "), fontSize = 12.sp, color = DC.muted)
                    }
                },
                actions = {
                    if (language == "md") TextButton({ preview = !preview }) { Text(if (preview) "Edit" else "Preview") }
                    Box {
                        IconButton({ menu = true }) { Icon(Icons.Default.MoreVert, "More") }
                        DropdownMenu(menu, { menu = false }) {
                            DropdownMenuItem(text = { Text(if (pinned) "Unpin" else "Pin") }, enabled = enabled && id != null, onClick = {
                                menu = false
                                val n = id ?: return@DropdownMenuItem
                                vm.remote({ it.pinNote(n, !pinned) }) { if (it != null) pinned = !pinned }
                            })
                            DropdownMenuItem(text = { Text(if (archivedNote) "Unarchive" else "Archive") }, enabled = enabled && id != null && (archivedNote || !pinned), onClick = {
                                menu = false
                                val n = id ?: return@DropdownMenuItem
                                vm.remote({ it.archiveNote(n, !archivedNote) }) { if (it != null) archivedNote = !archivedNote }
                            })
                            DropdownMenuItem(text = { Text("Send to an agent…") }, enabled = text.isNotBlank(), onClick = { menu = false; save(); onSendToAgent(text) })
                            DropdownMenuItem(text = { Text("Share") }, enabled = text.isNotBlank(), onClick = {
                                menu = false
                                ctx.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, text), null))
                            })
                            DropdownMenuItem(text = { Text("Delete", color = DC.err) }, enabled = enabled && id != null, onClick = { menu = false; confirmDelete = true })
                        }
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = DC.bg),
            )
        },
        bottomBar = {
            if (!preview && st.notesKeyRow) Row(
                Modifier.fillMaxWidth().background(DC.card).imePadding().padding(horizontal = 8.dp, vertical = 4.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                listOf("#" to "# ", "-" to "- ", "☐" to "- [ ] ", "`" to "`", "[ ]" to "[]()", "⇥" to "  ").forEach { (label, ins) ->
                    Box(
                        Modifier.weight(1f).clip6().background(DC.chip).clickable { insert(ins) }.padding(vertical = 8.dp),
                        contentAlignment = Alignment.Center,
                    ) { Text(label, fontFamily = Mono, fontSize = 14.sp) }
                }
            }
        },
    ) { pad ->
        Box(Modifier.padding(pad).fillMaxSize().background(DC.card)) {
            when {
                !loaded -> Text(if (enabled) "Loading…" else "Waiting for the Mac…", color = DC.muted, modifier = Modifier.padding(16.dp))
                preview -> Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp)) { MarkdownText(text) }
                else -> {
                    val family = if (st.notesMono) Mono else androidx.compose.ui.text.font.FontFamily.Default
                    val editor: @Composable (Modifier) -> Unit = { m ->
                        BasicTextField(
                            field, { field = it }, m,
                            textStyle = TextStyle(fontFamily = family, fontSize = 14.sp, color = DC.text, lineHeight = 21.sp),
                            cursorBrush = SolidColor(DC.accent), readOnly = !enabled,
                            decorationBox = { inner -> Box { if (text.isEmpty()) Text("Write something…", fontFamily = family, fontSize = 14.sp, color = DC.faint); inner() } },
                        )
                    }
                    // Inside a horizontal scroll the width is unbounded, so lines stop wrapping.
                    if (st.notesWrap) editor(Modifier.fillMaxSize().padding(16.dp))
                    else Box(Modifier.fillMaxSize().horizontalScroll(rememberScrollState())) { editor(Modifier.fillMaxHeight().padding(16.dp)) }
                }
            }
        }
    }

    if (confirmDelete) AlertDialog(
        onDismissRequest = { confirmDelete = false },
        title = { Text("Delete this note?") },
        text = { Text("It is moved to the notes trash folder on the Mac.") },
        confirmButton = {
            TextButton({
                confirmDelete = false
                val n = id ?: return@TextButton
                vm.remote({ it.removeNote(n) }) { if (it != null) { saved = text; onBack() } }
            }) { Text("Delete", color = DC.err) }
        },
        dismissButton = { TextButton({ confirmDelete = false }) { Text("Cancel") } },
        containerColor = DC.card,
    )
}

private fun Modifier.clip6() = this.clip(RoundedCornerShape(6.dp))
