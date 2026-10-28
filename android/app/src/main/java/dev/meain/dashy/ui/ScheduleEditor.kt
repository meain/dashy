package dev.meain.dashy.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.FilterChip
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.foundation.horizontalScroll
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

/** Create ([name] null) or edit a schedule. */
@Composable
fun ScheduleEditorScreen(vm: DashyViewModel, name: String?, snackbar: SnackbarHostState, onBack: () -> Unit) {
    val schedules by vm.schedules.collectAsState()
    val conn by vm.connection.collectAsState()
    val enabled = conn is ConnectionState.Connected
    val existing = name?.let { n -> schedules.firstOrNull { it.name == n } }
    var draft by remember(existing?.id) { mutableStateOf(existing?.let(::draftOf) ?: ScheduleDraft()) }
    var projects by remember { mutableStateOf<List<Project>>(emptyList()) }
    var options by remember { mutableStateOf<StartOptions?>(null) }
    var runs by remember { mutableStateOf<List<ScheduleRun>?>(null) }
    var busy by remember { mutableStateOf(false) }
    var confirmDelete by remember { mutableStateOf(false) }
    var confirmDiscard by remember { mutableStateOf(false) }
    val dirty = draft != (existing?.let(::draftOf) ?: ScheduleDraft())
    val back: () -> Unit = { if (dirty && !busy) confirmDiscard = true else onBack() }
    BackHandler(dirty) { back() }

    LaunchedEffect(enabled) {
        if (!enabled) return@LaunchedEffect
        if (name != null && existing == null) vm.refreshSchedules()
        vm.loadProjects { projects = it }
        vm.remote({ it.startOptions() }) { options = it }
    }
    LaunchedEffect(name, enabled) {
        if (name != null && enabled) vm.remote({ it.scheduleRuns(name) }) { runs = it ?: emptyList() }
    }

    val problem = scheduleProblem(draft)
    Page(if (name == null) "New schedule" else "Edit schedule", snackbar, back, vm) { pad ->
        Column(Modifier.padding(pad).fillMaxSize().verticalScroll(rememberScrollState()).padding(12.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            OutlinedTextField(draft.name, { draft = draft.copy(name = it) }, Modifier.fillMaxWidth(), label = { Text("Name") }, singleLine = true)
            OutlinedTextField(draft.prompt, { draft = draft.copy(prompt = it) }, Modifier.fillMaxWidth(), label = { Text("Prompt") }, minLines = 3, maxLines = 8)

            Label("When")
            Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                WHEN_PRESETS.forEach { (spec, label) ->
                    FilterChip(selected = draft.`when`.trim() == spec, onClick = { draft = draft.copy(`when` = spec) }, label = { Text(label) })
                }
            }
            OutlinedTextField(
                draft.`when`, { draft = draft.copy(`when` = it) }, Modifier.fillMaxWidth(), singleLine = true,
                label = { Text("every 30m, daily 09:00, or cron") },
                supportingText = { Text("Times are local to the Mac. Cron: minute hour day month weekday.") },
            )

            Label("Project")
            Column(Modifier.fillMaxWidth().card()) {
                val list = (listOfNotNull(draft.project.takeIf { p -> p.isNotBlank() && projects.none { it.path == p } }?.let { Project(it, it.substringAfterLast('/')) }) + projects)
                if (list.isEmpty()) Text(if (enabled) "Loading…" else "Waiting for the Mac…", color = DC.muted, modifier = Modifier.padding(12.dp))
                list.take(40).forEach { p ->
                    Row(Modifier.fillMaxWidth().clickable { draft = draft.copy(project = p.path) }.padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                        RadioButton(draft.project == p.path, { draft = draft.copy(project = p.path) })
                        Column {
                            Text(p.name.ifBlank { p.path.substringAfterLast('/') }, fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                            Text(p.path, fontSize = 11.sp, color = DC.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                    }
                }
            }

            OptionPicker("Isolation", ScheduleIsolations, draft.isolation) { draft = draft.copy(isolation = it) }
            options?.let { o ->
                OptionPicker("Model", o.models, draft.model) { draft = draft.copy(model = it) }
                OptionPicker("Mode", o.modes, draft.mode) { draft = draft.copy(mode = it) }
                OptionPicker("Effort", o.efforts, draft.effort) { draft = draft.copy(effort = it) }
            }

            Row(verticalAlignment = Alignment.CenterVertically) {
                Switch(draft.catchUp, { draft = draft.copy(catchUp = it) })
                Column(Modifier.weight(1f)) {
                    Text("  Catch up missed runs")
                    Text("  Run once at launch if a run was missed while the Mac was off", fontSize = 11.sp, color = DC.muted)
                }
            }

            if (problem != null && (draft.name.isNotBlank() || draft.prompt.isNotBlank())) Text(problem, color = DC.err, fontSize = 12.sp)
            Button(
                onClick = {
                    busy = true
                    vm.saveSchedule(name, draft) { ok -> busy = false; if (ok) onBack() }
                },
                enabled = enabled && !busy && problem == null,
                modifier = Modifier.fillMaxWidth().height(48.dp), shape = RoundedCornerShape(12.dp),
            ) { Text(if (busy) "Saving…" else "Save") }
            if (name != null) OutlinedButton(
                { confirmDelete = true }, enabled = enabled && !busy,
                modifier = Modifier.fillMaxWidth().height(44.dp), shape = RoundedCornerShape(12.dp),
            ) { Text("Delete schedule", color = DC.err) }

            if (name != null) {
                Label("Runs")
                val r = runs
                when {
                    r == null -> Text("Loading…", color = DC.muted)
                    r.isEmpty() -> Text("No runs yet.", color = DC.muted)
                    else -> r.forEach { run ->
                        Row(Modifier.fillMaxWidth().card().padding(10.dp), verticalAlignment = Alignment.CenterVertically) {
                            StateDot(run.state, 8)
                            Column(Modifier.weight(1f).padding(start = 8.dp)) {
                                Text(run.title, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                Text(listOf(run.state, relTime(run.started), formatCost(run.cost)).filter { it.isNotBlank() }.joinToString(" · "), fontSize = 11.sp, color = DC.muted)
                            }
                            if (run.archived) Pill("archived", DC.faint)
                        }
                    }
                }
            }
        }
    }
    if (confirmDiscard) AlertDialog(
        onDismissRequest = { confirmDiscard = false },
        title = { Text("Discard your changes?") },
        confirmButton = { TextButton({ confirmDiscard = false; onBack() }) { Text("Discard", color = DC.err) } },
        dismissButton = { TextButton({ confirmDiscard = false }) { Text("Keep editing") } },
        containerColor = DC.card,
    )
    if (confirmDelete && name != null) AlertDialog(
        onDismissRequest = { confirmDelete = false },
        title = { Text("Delete $name?") },
        text = { Text("Its past runs stay as ordinary agents.") },
        confirmButton = { TextButton({ confirmDelete = false; vm.deleteSchedule(name); onBack() }) { Text("Delete", color = DC.err) } },
        dismissButton = { TextButton({ confirmDelete = false }) { Text("Cancel") } },
        containerColor = DC.card,
    )
}

@Composable
private fun Label(text: String) = Text(text.uppercase(), fontSize = 11.sp, fontWeight = FontWeight.Bold, color = DC.faint)
