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
import androidx.compose.ui.draw.clip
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

@Composable
fun SchedulesTab(vm: DashyViewModel, enabled: Boolean, onEdit: (String?) -> Unit = {}) {
    val list by vm.schedules.collectAsState()
    LaunchedEffect(enabled) { vm.refreshSchedules() }
    LazyColumn(contentPadding = PaddingValues(12.dp, 8.dp, 12.dp, 88.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (list.isEmpty()) item { Empty(if (enabled) "No schedules. Tap + to create one." else "Waiting for the Mac…") }
        items(list, key = { it.id.ifBlank { it.name } }) { ScheduleCard(it, vm, enabled) { onEdit(it.name) } }
    }
}

@Composable
private fun ScheduleCard(s: Schedule, vm: DashyViewModel, enabled: Boolean, onEdit: () -> Unit) {
    val buzz = rememberBuzz()
    var menu by remember { mutableStateOf(false) }
    var confirmDelete by remember { mutableStateOf(false) }
    if (confirmDelete) AlertDialog(
        onDismissRequest = { confirmDelete = false },
        title = { Text("Delete ${s.name}?") },
        text = { Text("Its past runs stay as ordinary agents.") },
        confirmButton = { TextButton({ confirmDelete = false; vm.deleteSchedule(s.name) }) { Text("Delete", color = DC.err) } },
        dismissButton = { TextButton({ confirmDelete = false }) { Text("Cancel") } },
        containerColor = DC.card,
    )
    Column(Modifier.fillMaxWidth().card().padding(12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(s.name, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
            val c = if (s.enabled) DC.work else DC.faint
            Text(
                if (s.enabled) "Enabled" else "Paused", color = c, fontSize = 11.sp, fontWeight = FontWeight.SemiBold,
                modifier = Modifier.clip(RoundedCornerShape(50)).background(c.copy(alpha = 0.14f)).padding(horizontal = 8.dp, vertical = 2.dp),
            )
            Box {
                IconButton({ menu = true }, enabled = enabled, modifier = Modifier.size(32.dp)) { Icon(Icons.Default.MoreVert, "More", tint = DC.faint) }
                DropdownMenu(menu, { menu = false }) {
                    DropdownMenuItem(text = { Text("Edit") }, onClick = { menu = false; onEdit() })
                    DropdownMenuItem(text = { Text("Delete", color = DC.err) }, onClick = { menu = false; confirmDelete = true })
                }
            }
        }
        Text(specWords(s.spec), fontSize = 13.sp)
        if (s.project.isNotBlank()) Text(s.project.substringAfterLast('/'), fontSize = 12.sp, color = DC.muted)
        if (s.enabled) Text("Next: " + nextRunText(s.next), fontSize = 12.sp, color = DC.muted)
        Text("Last: " + lastRunText(s.lastResult, s.lastRun), fontSize = 12.sp, color = if (s.lastResult?.startsWith("failed") == true) DC.err else DC.muted)
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.padding(top = 4.dp)) {
            OutlinedButton(
                onClick = { buzz(); vm.scheduleAction(s.name, if (s.enabled) "pause" else "resume") }, enabled = enabled,
                modifier = Modifier.weight(1f).height(40.dp), shape = RoundedCornerShape(12.dp),
            ) { Text(if (s.enabled) "Pause" else "Resume") }
            Button(
                onClick = { buzz(); vm.scheduleAction(s.name, "run") }, enabled = enabled,
                modifier = Modifier.weight(1f).height(40.dp), shape = RoundedCornerShape(12.dp),
            ) { Text("Run now") }
        }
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
        if (liveSaved.isEmpty() && oldSaved.isEmpty()) item { Empty("No saved agents. Bookmark one from the Agents list.") }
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
            Text(listOf(a.project, relTime(a.updated)).filter { it.isNotBlank() }.joinToString(" · "), fontSize = 12.sp, color = DC.muted, maxLines = 1)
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
                listOf(a.project, shortDate(a.updated), formatCost(a.cost)).filter { it.isNotBlank() }.joinToString(" · "),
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
