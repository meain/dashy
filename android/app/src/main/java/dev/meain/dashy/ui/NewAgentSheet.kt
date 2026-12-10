package dev.meain.dashy.ui

import android.graphics.Bitmap
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.material.icons.filled.AddPhotoAlternate
import androidx.compose.material.icons.filled.AttachFile
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.rememberCoroutineScope
import kotlinx.coroutines.launch
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.meain.dashy.ConnectionState
import dev.meain.dashy.DashyViewModel
import dev.meain.dashy.ImagePayload
import dev.meain.dashy.PastChat
import dev.meain.dashy.Project
import dev.meain.dashy.Shared
import dev.meain.dashy.StartOptions
import dev.meain.dashy.StartParams
import dev.meain.dashy.ValueName
import dev.meain.dashy.pastChats
import dev.meain.dashy.startOptions
import dev.meain.dashy.starModel

private enum class NewPage { Main, Project, Settings, Resume }

private fun label(list: List<ValueName>, value: String) = list.firstOrNull { it.value == value }?.name?.ifBlank { value } ?: value

@Composable
private fun SheetChip(text: String, accent: Boolean = false, enabled: Boolean = true, onClick: () -> Unit) {
    // Plain text: the accent colour marks the project, the rest are muted until tapped.
    val c = if (accent) DC.accent else DC.muted
    Row(Modifier.clickable(enabled = enabled, onClick = onClick).padding(vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(text, color = c, fontSize = 14.sp, fontWeight = if (accent) FontWeight.SemiBold else FontWeight.Normal, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
private fun PageHeader(title: String, onBack: () -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        IconButton(onBack, Modifier.size(36.dp)) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") }
        Text(title, fontWeight = FontWeight.Bold, fontSize = 16.sp)
    }
}

/**
 * Starting an agent: a compact sheet over Home. The main page is the project and a one-line summary of the options,
 * the prompt and Start; the project list, the options and past chats are further pages of the same sheet.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun NewAgentSheet(vm: DashyViewModel, share: Shared?, onDismiss: () -> Unit, onSchedule: (String) -> Unit, onStarted: (String) -> Unit) {
    val conn by vm.connection.collectAsState()
    val enabled = conn is ConnectionState.Connected
    var projects by remember { mutableStateOf<List<Project>?>(null) }
    var selected by rememberSaveable { mutableStateOf<String?>(null) }
    var prompt by rememberSaveable { mutableStateOf(share?.text.orEmpty()) }
    var planOnly by rememberSaveable { mutableStateOf(false) }
    var title by rememberSaveable { mutableStateOf("") }
    var titling by rememberSaveable { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    val atts = remember { mutableStateListOf<Pair<ImagePayload, Bitmap?>>() }
    val scope = rememberCoroutineScope()
    val imagePicker = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia(4)) { uris ->
        scope.launch { for (u in uris) if (atts.size < 4) vm.encodeImage(u)?.let { atts.add(it) } }
    }
    val filePicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        scope.launch { for (u in uris) if (atts.size < 4) vm.encodeFile(u)?.let { atts.add(it to null) } }
    }
    var options by remember { mutableStateOf<StartOptions?>(null) }
    var provider by rememberSaveable { mutableStateOf<String?>(null) }
    var mode by rememberSaveable { mutableStateOf<String?>(null) }
    var model by rememberSaveable { mutableStateOf<String?>(null) }
    var effort by rememberSaveable { mutableStateOf<String?>(null) }
    var isolation by rememberSaveable { mutableStateOf<String?>(null) }
    var resume by rememberSaveable { mutableStateOf<String?>(null) }
    var resumeTitle by rememberSaveable { mutableStateOf<String?>(null) }
    var chats by remember { mutableStateOf<List<PastChat>?>(null) }
    var page by rememberSaveable { mutableStateOf(NewPage.Main) }
    var menu by remember { mutableStateOf(false) }
    var query by rememberSaveable { mutableStateOf("") }

    LaunchedEffect(enabled, provider) {
        if (enabled) {
            vm.loadProjects { list ->
                projects = list
                // The last project used is preselected so the common case is type and Start.
                if (selected == null) selected = vm.prefs.lastProject?.takeIf { last -> list.any { it.path == last } }
            }
            vm.remote({ it.startOptions(provider) }) { options = it }
        }
    }
    LaunchedEffect(share?.image) { share?.image?.let { u -> vm.encodeImage(u)?.let { atts.add(it) } } }
    LaunchedEffect(selected, page, provider) {
        chats = null
        val p = selected
        if (page == NewPage.Resume && p != null) vm.remote({ it.pastChats(p, provider) }) { chats = it ?: emptyList() }
    }
    BackHandler(page != NewPage.Main) { page = NewPage.Main }

    val projectName = projects?.firstOrNull { it.path == selected }?.let { it.name.ifBlank { it.path.substringAfterLast('/') } }
        ?: selected?.substringAfterLast('/')
    val summary = options?.let { o ->
        val d = o.defaults
        // The agent first, once there is more than one to pick from.
        val agent = o.providers.takeIf { it.size > 1 }?.let { l -> l.firstOrNull { it.id == (provider ?: o.provider) }?.name }
        listOf(agent.orEmpty(), label(o.modes, mode ?: d.mode), label(o.models, model ?: d.model), effort ?: d.effort).filter { it.isNotBlank() }.joinToString(" · ")
    }.orEmpty().ifBlank { "Options" }
    val canStart = enabled && !busy && selected != null && (prompt.isNotBlank() || atts.isNotEmpty() || resume != null)

    ModalBottomSheet(onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = DC.card) {
        Column(Modifier.fillMaxWidth().navigationBarsPadding().imePadding().padding(horizontal = 16.dp).padding(bottom = 12.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            when (page) {
                NewPage.Main -> {
                    Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(18.dp)) {
                        SheetChip("▾ " + (projectName ?: "Choose project"), accent = true) { page = NewPage.Project }
                        SheetChip("▾ $summary") { page = NewPage.Settings }
                    }
                    val focus = remember { FocusRequester() }
                    LaunchedEffect(Unit) { if (selected != null || projects == null) focus.requestFocus() }
                    PlainField(
                        prompt, { prompt = it }, Modifier.fillMaxWidth(), singleLine = false, minLines = 3, maxLines = 8, focusRequester = focus,
                        placeholder = if (resume != null) "Optional message to send when it resumes…" else "What should this agent do?",
                    )
                    if (atts.isNotEmpty()) Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        atts.toList().forEach { a ->
                            Box {
                                val bmp = a.second
                                if (bmp != null) Image(bmp.asImageBitmap(), null, Modifier.size(56.dp).clip(RoundedCornerShape(8.dp)), contentScale = ContentScale.Crop)
                                else Box(Modifier.size(56.dp).clip(RoundedCornerShape(8.dp)).background(DC.chip).padding(4.dp), contentAlignment = Alignment.Center) {
                                    Text(a.first.name ?: "file", fontSize = 10.sp, color = DC.muted, maxLines = 2, overflow = TextOverflow.Ellipsis)
                                }
                                Box(Modifier.align(Alignment.TopEnd).size(20.dp).clip(CircleShape).background(DC.text).clickable { atts.remove(a) }, contentAlignment = Alignment.Center) {
                                    Icon(Icons.Default.Close, "Remove", tint = DC.card, modifier = Modifier.size(12.dp))
                                }
                            }
                        }
                    }
                    if (planOnly || resume != null || titling) Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        if (planOnly) SheetChip("Plan for later  ✕", accent = true) { planOnly = false }
                        if (resume != null) SheetChip("Resuming: ${resumeTitle ?: "chat"}  ✕", accent = true) { resume = null; resumeTitle = null }
                        if (titling) SheetChip((if (title.isBlank()) "Title" else "Title: $title") + "  ✕", accent = true) { titling = false; title = "" }
                    }
                    if (titling) PlainField(title, { title = it }, Modifier.fillMaxWidth(), placeholder = "Title")
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Box {
                            IconButton({ menu = true }) { Icon(Icons.Default.MoreVert, "More", tint = DC.muted) }
                            DropdownMenu(menu, { menu = false }) {
                                DropdownMenuItem(text = { Text(if (planOnly) "Start now instead" else "Plan for later") }, onClick = { menu = false; planOnly = !planOnly })
                                DropdownMenuItem(text = { Text("Resume a past chat") }, enabled = selected != null, onClick = { menu = false; page = NewPage.Resume })
                                DropdownMenuItem(text = { Text("Schedule…") }, onClick = { menu = false; onSchedule(prompt) })
                                DropdownMenuItem(text = { Text("Set a title") }, onClick = { menu = false; titling = true })
                            }
                        }
                        IconButton({ imagePicker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) }, enabled = atts.size < 4) { Icon(Icons.Default.AddPhotoAlternate, "Attach image", tint = DC.muted) }
                        IconButton({ filePicker.launch(arrayOf("*/*")) }, enabled = atts.size < 4) { Icon(Icons.Default.AttachFile, "Attach file", tint = DC.muted) }
                        Spacer(Modifier.weight(1f))
                        Button(
                            onClick = {
                                busy = true
                                val text = prompt.trim().ifBlank { if (atts.isNotEmpty()) "Look at the attached files." else "" }
                                vm.prefs.lastProject = selected
                                val p = StartParams(
                                    project = selected!!, prompt = text, planOnly = planOnly,
                                    mode = mode, model = model, effort = effort, isolation = isolation, title = title, resume = resume, provider = provider,
                                )
                                vm.startWith(p, atts.map { it.first }) { id ->
                                    busy = false
                                    if (id != null) onStarted(id)
                                }
                            },
                            enabled = canStart, shape = RoundedCornerShape(20.dp), modifier = Modifier.height(44.dp).width(150.dp),
                        ) { Text(if (busy) "Working…" else if (planOnly) "Save plan" else if (resume != null) "Resume" else "Start") }
                    }
                }
                NewPage.Project -> {
                    PageHeader("Project") { page = NewPage.Main }
                    PlainField(query, { query = it }, Modifier.fillMaxWidth(), placeholder = "Filter, or type a path", icon = Icons.Default.Search, clearable = true)
                    val all = projects.orEmpty()
                    val shown = all.filter { query.isBlank() || it.name.contains(query, true) || it.path.contains(query, true) }
                    LazyColumn(Modifier.heightIn(max = 340.dp)) {
                        if (projects == null) item { Text(if (enabled) "Loading…" else "Waiting for the Mac…", color = DC.muted, modifier = Modifier.padding(12.dp)) }
                        if (projects != null && shown.isEmpty() && !query.startsWith("/") && !query.startsWith("~")) item { Text("No match. Type a full path.", color = DC.muted, modifier = Modifier.padding(12.dp)) }
                        if (query.startsWith("/") || query.startsWith("~")) item {
                            Column(Modifier.fillMaxWidth().clickable { selected = query; query = ""; page = NewPage.Main }.padding(vertical = 8.dp)) {
                                Text("Use $query", fontWeight = FontWeight.SemiBold, color = DC.accent)
                            }
                        }
                        items(shown, key = { it.path }) { p ->
                            Column(Modifier.fillMaxWidth().clickable { selected = p.path; query = ""; page = NewPage.Main }.padding(vertical = 8.dp)) {
                                Text(p.name.ifBlank { p.path.substringAfterLast('/') }, fontWeight = if (p.path == selected) FontWeight.Bold else FontWeight.SemiBold, color = if (p.path == selected) DC.accent else DC.text)
                                Text(p.path, fontSize = 11.sp, color = DC.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            }
                        }
                    }
                }
                NewPage.Settings -> {
                    PageHeader("Options") { page = NewPage.Main }
                    options?.let { o ->
                        val d = o.defaults
                        if (o.providers.size > 1) OptionPicker("Agent", o.providers.map { ValueName(it.id, it.name) }, provider ?: o.provider) {
                            // Another agent has its own models, modes and past chats: start from its defaults.
                            provider = it; mode = null; model = null; effort = null; resume = null; resumeTitle = null; options = null
                        }
                        if (o.modes.isNotEmpty()) OptionPicker("Mode", o.modes, mode ?: d.mode) { mode = it }
                        OptionPicker(
                            "Model", o.models, model ?: d.model, starred = o.starred, recent = o.recent,
                            onStar = { m -> vm.remote({ it.starModel(provider, m) }) { r -> if (r != null) options = options?.copy(starred = r) } },
                        ) { model = it }
                        if (o.efforts.isNotEmpty()) OptionPicker("Effort", o.efforts, effort ?: d.effort) { effort = it }
                        OptionPicker("Isolation", o.isolations, isolation ?: d.isolation) { isolation = it }
                    } ?: Text("Loading…", color = DC.muted)
                    Button({ page = NewPage.Main }, Modifier.fillMaxWidth().height(44.dp), shape = RoundedCornerShape(20.dp)) { Text("Done") }
                }
                NewPage.Resume -> {
                    PageHeader("Resume a past chat") { page = NewPage.Main }
                    val c = chats
                    LazyColumn(Modifier.heightIn(max = 340.dp)) {
                        if (c == null) item { Text("Loading…", color = DC.muted, modifier = Modifier.padding(12.dp)) }
                        if (c != null && c.isEmpty()) item { Text("No past chats in this project.", color = DC.muted, modifier = Modifier.padding(12.dp)) }
                        items(c.orEmpty(), key = { it.sessionId }) { chat ->
                            Column(Modifier.fillMaxWidth().clickable { resume = chat.sessionId; resumeTitle = chat.title; page = NewPage.Main }.padding(vertical = 8.dp)) {
                                Text(chat.title, fontSize = 14.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
                                if (chat.updated.isNotBlank()) Text(relTime(chat.updated), fontSize = 11.sp, color = DC.muted)
                            }
                        }
                    }
                }
            }
        }
    }
}
