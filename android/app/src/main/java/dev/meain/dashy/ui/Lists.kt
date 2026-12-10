package dev.meain.dashy.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.background
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Schedule
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.filled.StarBorder
import androidx.compose.foundation.layout.Box
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.TextButton
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.material3.Button
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import dev.meain.dashy.relFuture
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.meain.dashy.AgentCard
import dev.meain.dashy.DashyViewModel
import dev.meain.dashy.Schedule
import dev.meain.dashy.formatCost
import dev.meain.dashy.lastRunText
import dev.meain.dashy.nextRunText
import dev.meain.dashy.shortDate
import dev.meain.dashy.specWords

@Composable
private fun Empty(text: String) = Text(text, color = DC.muted, modifier = Modifier.padding(24.dp))

/** An empty tab: an icon, what the tab is for, and (when there is one) the button that fills it. */
@Composable
internal fun EmptyState(icon: androidx.compose.ui.graphics.vector.ImageVector, title: String, hint: String, action: String? = null, onAction: () -> Unit = {}) {
    Column(Modifier.fillMaxWidth().padding(horizontal = 24.dp, vertical = 56.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        Box(Modifier.size(56.dp).clip(CircleShape).background(DC.card), contentAlignment = Alignment.Center) {
            Icon(icon, null, tint = DC.faint, modifier = Modifier.size(26.dp))
        }
        Spacer(Modifier.height(14.dp))
        Text(title, fontWeight = FontWeight.SemiBold)
        Spacer(Modifier.height(4.dp))
        Text(hint, color = DC.muted, fontSize = 14.sp, textAlign = androidx.compose.ui.text.style.TextAlign.Center)
        if (action != null) {
            Spacer(Modifier.height(16.dp))
            Button(onClick = onAction) { Text(action) }
        }
    }
}

@Composable
fun SchedulesTab(vm: DashyViewModel, enabled: Boolean, onEdit: (String?) -> Unit = {}) {
    val list by vm.schedules.collectAsState()
    LaunchedEffect(enabled) { vm.refreshSchedules() }
    // One row per schedule; tapping opens its details and actions in place, one at a time.
    var open by rememberSaveable { mutableStateOf<String?>(null) }
    LazyColumn(contentPadding = PaddingValues(0.dp, 4.dp, 0.dp, 88.dp)) {
        if (list.isEmpty() && !enabled) item { Empty("Waiting for the Mac…") }
        if (list.isEmpty() && enabled) item {
            EmptyState(Icons.Default.Schedule, "Nothing scheduled", "Agents that run at a set time show up here.", "New schedule") { onEdit(null) }
        }
        items(list, key = { it.id.ifBlank { it.name } }) { s ->
            ScheduleRow(s, vm, enabled, expanded = open == s.name, onToggle = { open = if (open == s.name) null else s.name }) { onEdit(s.name) }
        }
    }
}

/** Green when the last run went fine, red when it failed, grey when paused or never run. */
private fun scheduleHealth(s: Schedule): Color = when {
    !s.enabled -> DC.faint
    s.lastResult?.startsWith("failed") == true -> DC.err
    s.lastResult.isNullOrBlank() -> DC.faint
    else -> DC.work
}

@Composable
private fun ScheduleRow(s: Schedule, vm: DashyViewModel, enabled: Boolean, expanded: Boolean, onToggle: () -> Unit, onEdit: () -> Unit) {
    val buzz = rememberBuzz()
    val failed = s.lastResult?.startsWith("failed") == true
    Column(Modifier.fillMaxWidth().clickable(onClick = onToggle)) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 11.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.size(8.dp).clip(CircleShape).background(scheduleHealth(s)))
            Text(
                s.name, fontWeight = FontWeight.SemiBold, color = if (s.enabled) DC.text else DC.faint,
                modifier = Modifier.weight(1f).padding(start = 10.dp), maxLines = 1, overflow = TextOverflow.Ellipsis,
            )
            Text(if (s.enabled) relFuture(s.next).orEmpty() else "paused", fontSize = 13.sp, color = if (s.enabled) DC.muted else DC.faint)
        }
        if (expanded) Column(Modifier.fillMaxWidth().background(DC.chip.copy(alpha = 0.5f)).padding(start = 34.dp, end = 16.dp, top = 6.dp, bottom = 10.dp), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Text(listOf(specWords(s.spec), s.project.takeIf { it.isNotBlank() }?.substringAfterLast('/')).filterNotNull().joinToString(" · "), fontSize = 13.sp, color = DC.muted)
            if (s.enabled) Text("Next: " + nextRunText(s.next), fontSize = 12.sp, color = DC.muted)
            Text("Last: " + lastRunText(s.lastResult, s.lastRun), fontSize = 12.sp, color = if (failed) DC.err else DC.muted)
            Row(Modifier.padding(top = 6.dp), horizontalArrangement = Arrangement.spacedBy(22.dp)) {
                listOf(
                    "Run now" to { buzz(); vm.scheduleAction(s.name, "run") },
                    (if (s.enabled) "Pause" else "Resume") to { buzz(); vm.scheduleAction(s.name, if (s.enabled) "pause" else "resume") },
                    "Edit" to onEdit,
                ).forEach { (label, act) ->
                    Text(label, fontWeight = FontWeight.SemiBold, color = if (enabled) DC.accent else DC.faint, modifier = Modifier.clickable(enabled = enabled, onClick = act).padding(vertical = 4.dp))
                }
            }
        }
        Box(Modifier.fillMaxWidth().padding(start = 34.dp).height(1.dp).background(DC.line))
    }
}

@Composable
private fun StarButton(on: Boolean, enabled: Boolean, onClick: () -> Unit) {
    IconButton(onClick = onClick, enabled = enabled, modifier = Modifier.size(36.dp)) {
        Icon(if (on) Icons.Default.Star else Icons.Default.StarBorder, if (on) "Remove bookmark" else "Bookmark", tint = if (on) DC.bgy else DC.faint)
    }
}

@Composable
fun SavedTab(vm: DashyViewModel, enabled: Boolean, onOpen: (String) -> Unit) {
    val live by vm.agents.collectAsState()
    val archived by vm.archived.collectAsState()
    LaunchedEffect(enabled) { vm.refreshArchived() }
    val liveSaved = live.filter { it.bookmarked }
    val oldSaved = archived.filter { it.bookmarked }
    LazyColumn(contentPadding = PaddingValues(12.dp, 4.dp, 12.dp, 24.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (liveSaved.isEmpty() && oldSaved.isEmpty()) item {
            EmptyState(Icons.Default.StarBorder, "No saved agents", "Tap the star on an agent in the Agents list to keep it here.")
        }
        if (liveSaved.isNotEmpty()) {
            item { Section("Live") }
            items(liveSaved, key = { "l" + it.id }) { SavedRow(it, enabled, onClick = { onOpen(it.id) }) { vm.bookmark(it.id, false) } }
        }
        if (oldSaved.isNotEmpty()) {
            item { Section("Archived") }
            items(oldSaved, key = { "a" + it.id }) { ArchivedRow(it, enabled, vm) { vm.bookmark(it.id, false) } }
        }
    }
}

@Composable
private fun SavedRow(a: AgentCard, enabled: Boolean, onClick: () -> Unit, onToggle: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().card().clickable(onClick = onClick).padding(start = 12.dp, top = 8.dp, bottom = 8.dp, end = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        StateDot(a.state)
        Spacer(Modifier.width(10.dp))
        Column(Modifier.weight(1f)) {
            Text(a.title.ifBlank { "Untitled" }, fontWeight = FontWeight.SemiBold, fontSize = 14.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(listOfNotNull(a.providerName, shortProject(a.project), relTime(a.updated)).filter { it.isNotBlank() }.joinToString(" · "), fontSize = 12.sp, color = DC.muted, maxLines = 1)
        }
        StarButton(a.bookmarked, enabled, onToggle)
    }
}

@Composable
private fun ArchivedRow(a: AgentCard, enabled: Boolean, vm: DashyViewModel, onToggle: () -> Unit) {
    var menu by remember { mutableStateOf(false) }
    var confirmDelete by remember { mutableStateOf(false) }
    if (confirmDelete) AlertDialog(
        onDismissRequest = { confirmDelete = false },
        title = { Text("Delete ${a.title.ifBlank { "this agent" }}?") },
        text = { Text("Removes the record and its review comments. This can't be undone.") },
        confirmButton = { TextButton({ confirmDelete = false; vm.deleteArchived(a.id) }) { Text("Delete", color = DC.err) } },
        dismissButton = { TextButton({ confirmDelete = false }) { Text("Cancel") } },
        containerColor = DC.card,
    )
    Row(
        Modifier.fillMaxWidth().card().padding(start = 12.dp, top = 8.dp, bottom = 8.dp, end = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text(a.title.ifBlank { "Untitled" }, fontWeight = FontWeight.SemiBold, fontSize = 14.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(
                listOfNotNull(a.providerName, shortProject(a.project), shortDate(a.updated), formatCost(a.cost)).filter { it.isNotBlank() }.joinToString(" · "),
                fontSize = 12.sp, color = DC.muted, maxLines = 1, overflow = TextOverflow.Ellipsis,
            )
        }
        StarButton(a.bookmarked, enabled, onToggle)
        Box {
            IconButton({ menu = true }, enabled = enabled, modifier = Modifier.size(32.dp)) { Icon(Icons.Default.MoreVert, "More", tint = DC.faint) }
            DropdownMenu(menu, { menu = false }) {
                DropdownMenuItem(text = { Text("Unarchive") }, onClick = { menu = false; vm.unarchive(a.id) })
                if (!a.bookmarked) DropdownMenuItem(text = { Text("Delete", color = DC.err) }, onClick = { menu = false; confirmDelete = true })
            }
        }
    }
}

@Composable
fun ArchivedTab(vm: DashyViewModel, enabled: Boolean) {
    val list by vm.archived.collectAsState()
    LaunchedEffect(enabled) { vm.refreshArchived() }
    LazyColumn(contentPadding = PaddingValues(12.dp, 8.dp, 12.dp, 24.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (list.isEmpty()) item { Empty(if (enabled) "Nothing archived." else "Waiting for the Mac…") }
        items(list, key = { it.id }) { a -> ArchivedRow(a, enabled, vm) { vm.bookmark(a.id, !a.bookmarked) } }
    }
}
