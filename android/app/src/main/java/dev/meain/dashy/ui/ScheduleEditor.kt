package dev.meain.dashy.ui

import androidx.activity.compose.BackHandler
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
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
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
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.meain.dashy.ConnectionState
import dev.meain.dashy.DashyViewModel
import dev.meain.dashy.Project
import dev.meain.dashy.ScheduleDraft
import dev.meain.dashy.ScheduleRun
import dev.meain.dashy.StartOptions
import dev.meain.dashy.ValueName
import dev.meain.dashy.WHEN_PRESETS
import dev.meain.dashy.draftOf
import dev.meain.dashy.formatCost
import dev.meain.dashy.scheduleProblem
import dev.meain.dashy.scheduleRuns
import dev.meain.dashy.startOptions

private val ScheduleIsolations = listOf(
    ValueName("same", "Same directory"), ValueName("jj", "New jj workspace"), ValueName("git", "New git worktree"),
)

private enum class SchedPage { Main, Project, Options, Runs }

private fun valueLabel(list: List<ValueName>, value: String) = list.firstOrNull { it.value == value }?.name?.ifBlank { value } ?: value

@Composable
private fun TextChoice(text: String, accent: Boolean = false, onClick: () -> Unit) {
    Text(
        text, fontSize = 14.sp, fontWeight = if (accent) FontWeight.SemiBold else FontWeight.Normal, color = if (accent) DC.accent else DC.muted,
        maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.clickable(onClick = onClick).padding(vertical = 8.dp),
    )
}

/**
 * Create ([name] null) or edit a schedule, as a sheet over Home like the new-agent sheet: project and options
 * chips, the repeat rule, the prompt and Save. [initialPrompt] fills the prompt of a new schedule.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ScheduleSheet(vm: DashyViewModel, name: String?, initialPrompt: String = "", onDismiss: () -> Unit) {
    val schedules by vm.schedules.collectAsState()
    val conn by vm.connection.collectAsState()
    val enabled = conn is ConnectionState.Connected
    val existing = name?.let { n -> schedules.firstOrNull { it.name == n } }
    val base = existing?.let(::draftOf) ?: ScheduleDraft(prompt = initialPrompt)
    var draft by remember(existing?.id) { mutableStateOf(base) }
    var projects by remember { mutableStateOf<List<Project>>(emptyList()) }
    var options by remember { mutableStateOf<StartOptions?>(null) }
    var runs by remember { mutableStateOf<List<ScheduleRun>?>(null) }
    var busy by remember { mutableStateOf(false) }
    var confirmDelete by remember { mutableStateOf(false) }
    var confirmDiscard by remember { mutableStateOf(false) }
    var menu by remember { mutableStateOf(false) }
    var page by rememberSaveable { mutableStateOf(SchedPage.Main) }
    var query by rememberSaveable { mutableStateOf("") }
    val dirty = draft != base
    val close: () -> Unit = { if (dirty && !busy) confirmDiscard = true else onDismiss() }
    BackHandler(page != SchedPage.Main) { page = SchedPage.Main }

    LaunchedEffect(enabled) {
        if (!enabled) return@LaunchedEffect
        if (name != null && existing == null) vm.refreshSchedules()
        vm.loadProjects { projects = it }
        vm.remote({ it.startOptions() }) { options = it }
    }
    LaunchedEffect(name, enabled, page) {
        if (name != null && enabled && page == SchedPage.Runs) vm.remote({ it.scheduleRuns(name) }) { runs = it ?: emptyList() }
    }

    val problem = scheduleProblem(draft)
    val projectName = draft.project.takeIf { it.isNotBlank() }?.let { p -> projects.firstOrNull { it.path == p }?.name?.ifBlank { null } ?: p.substringAfterLast('/') }
    val summary = options?.let { o ->
        listOf(valueLabel(o.models, draft.model), valueLabel(o.modes, draft.mode), draft.effort, valueLabel(ScheduleIsolations, draft.isolation))
            .filter { it.isNotBlank() && it != "default" }.joinToString(" · ").ifBlank { "Default options" }
    } ?: "Options"

    ModalBottomSheet(close, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = DC.card) {
        Column(Modifier.fillMaxWidth().navigationBarsPadding().imePadding().padding(horizontal = 16.dp).padding(bottom = 12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            when (page) {
                SchedPage.Main -> Column(Modifier.heightIn(max = 560.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(if (name == null) "New schedule" else "Edit schedule", fontWeight = FontWeight.Bold, fontSize = 16.sp)
                    Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(18.dp)) {
                        TextChoice("▾ " + (projectName ?: "Choose project"), accent = true) { page = SchedPage.Project }
                        TextChoice("▾ $summary") { page = SchedPage.Options }
                    }
                    PlainField(draft.name, { draft = draft.copy(name = it) }, Modifier.fillMaxWidth(), label = "Name", placeholder = "e.g. morning report")
                    Text("REPEAT", fontSize = 11.sp, fontWeight = FontWeight.Bold, color = DC.faint)
                    Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(18.dp)) {
                        WHEN_PRESETS.forEach { (spec, label) -> TextChoice(label, accent = draft.`when`.trim() == spec) { draft = draft.copy(`when` = spec) } }
                    }
                    PlainField(
                        draft.`when`, { draft = draft.copy(`when` = it) }, Modifier.fillMaxWidth(),
                        placeholder = "every 30m, daily 09:00, or cron",
                        supporting = "Times are local to the Mac. Cron: minute hour day month weekday.",
                    )
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(18.dp)) {
                        Text("If missed", fontSize = 14.sp, color = DC.muted)
                        TextChoice("Skip", accent = !draft.catchUp) { draft = draft.copy(catchUp = false) }
                        TextChoice("Catch up", accent = draft.catchUp) { draft = draft.copy(catchUp = true) }
                    }
                    PlainField(
                        draft.prompt, { draft = draft.copy(prompt = it) }, Modifier.fillMaxWidth(),
                        placeholder = "What should it do each time it runs?", singleLine = false, minLines = 3, maxLines = 6,
                    )
                    if (problem != null && (draft.name.isNotBlank() || draft.prompt.isNotBlank())) Text(problem, color = DC.err, fontSize = 12.sp)
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        if (name != null) Box {
                            IconButton({ menu = true }) { Icon(Icons.Default.MoreVert, "More", tint = DC.muted) }
                            DropdownMenu(menu, { menu = false }) {
                                DropdownMenuItem(text = { Text("Past runs") }, onClick = { menu = false; page = SchedPage.Runs })
                                DropdownMenuItem(text = { Text("Delete schedule", color = DC.err) }, enabled = enabled && !busy, onClick = { menu = false; confirmDelete = true })
                            }
                        }
                        Spacer(Modifier.weight(1f))
                        Button(
                            onClick = {
                                busy = true
                                vm.saveSchedule(name, draft) { ok -> busy = false; if (ok) onDismiss() }
                            },
                            enabled = enabled && !busy && problem == null, shape = RoundedCornerShape(20.dp), modifier = Modifier.height(44.dp).width(150.dp),
                        ) { Text(if (busy) "Saving…" else "Save") }
                    }
                }
                SchedPage.Project -> {
                    SchedHeader("Project") { page = SchedPage.Main }
                    PlainField(query, { query = it }, Modifier.fillMaxWidth(), placeholder = "Filter projects", icon = androidx.compose.material.icons.Icons.Default.Search, clearable = true)
                    val list = (listOfNotNull(draft.project.takeIf { p -> p.isNotBlank() && projects.none { it.path == p } }?.let { Project(it, it.substringAfterLast('/')) }) + projects)
                        .filter { query.isBlank() || it.name.contains(query, true) || it.path.contains(query, true) }
                    LazyColumn(Modifier.heightIn(max = 340.dp)) {
                        if (list.isEmpty()) item { Text(if (enabled) "No match." else "Waiting for the Mac…", color = DC.muted, modifier = Modifier.padding(12.dp)) }
                        items(list.take(60), key = { it.path }) { p ->
                            Column(Modifier.fillMaxWidth().clickable { draft = draft.copy(project = p.path); query = ""; page = SchedPage.Main }.padding(vertical = 8.dp)) {
                                Text(p.name.ifBlank { p.path.substringAfterLast('/') }, fontWeight = FontWeight.SemiBold, color = if (draft.project == p.path) DC.accent else DC.text)
                                Text(p.path, fontSize = 11.sp, color = DC.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            }
                        }
                    }
                }
                SchedPage.Options -> {
                    SchedHeader("Options") { page = SchedPage.Main }
                    OptionPicker("Isolation", ScheduleIsolations, draft.isolation) { draft = draft.copy(isolation = it) }
                    options?.let { o ->
                        OptionPicker("Model", o.models, draft.model) { draft = draft.copy(model = it) }
                        OptionPicker("Mode", o.modes, draft.mode) { draft = draft.copy(mode = it) }
                        OptionPicker("Effort", o.efforts, draft.effort) { draft = draft.copy(effort = it) }
                    }
                    Button({ page = SchedPage.Main }, Modifier.fillMaxWidth().height(44.dp), shape = RoundedCornerShape(20.dp)) { Text("Done") }
                }
                SchedPage.Runs -> {
                    SchedHeader("Past runs") { page = SchedPage.Main }
                    val r = runs
                    LazyColumn(Modifier.heightIn(max = 340.dp)) {
                        if (r == null) item { Text("Loading…", color = DC.muted, modifier = Modifier.padding(12.dp)) }
                        if (r != null && r.isEmpty()) item { Text("No runs yet.", color = DC.muted, modifier = Modifier.padding(12.dp)) }
                        items(r.orEmpty(), key = { it.id }) { run ->
                            Row(Modifier.fillMaxWidth().padding(vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                                StateDot(run.state, 8)
                                Column(Modifier.weight(1f).padding(start = 8.dp)) {
                                    Text(run.title, fontSize = 14.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                    Text(listOf(run.state, relTime(run.started), formatCost(run.cost)).filter { it.isNotBlank() }.joinToString(" · "), fontSize = 11.sp, color = DC.muted)
                                }
                                if (run.archived) Text("archived", fontSize = 11.sp, color = DC.faint)
                            }
                        }
                    }
                }
            }
        }
    }
    if (confirmDiscard) AlertDialog(
        onDismissRequest = { confirmDiscard = false },
        title = { Text("Discard your changes?") },
        confirmButton = { TextButton({ confirmDiscard = false; onDismiss() }) { Text("Discard", color = DC.err) } },
        dismissButton = { TextButton({ confirmDiscard = false }) { Text("Keep editing") } },
        containerColor = DC.card,
    )
    if (confirmDelete && name != null) AlertDialog(
        onDismissRequest = { confirmDelete = false },
        title = { Text("Delete $name?") },
        text = { Text("Its past runs stay as ordinary agents.") },
        confirmButton = { TextButton({ confirmDelete = false; vm.deleteSchedule(name); onDismiss() }) { Text("Delete", color = DC.err) } },
        dismissButton = { TextButton({ confirmDelete = false }) { Text("Cancel") } },
        containerColor = DC.card,
    )
}

@Composable
private fun SchedHeader(title: String, onBack: () -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        IconButton(onBack, Modifier.size(36.dp)) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") }
        Text(title, fontWeight = FontWeight.Bold, fontSize = 16.sp)
    }
}
