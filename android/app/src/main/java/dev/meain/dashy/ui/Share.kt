package dev.meain.dashy.ui

import android.graphics.Bitmap
import android.net.Uri
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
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
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.meain.dashy.AgentSort
import dev.meain.dashy.ConnectionState
import dev.meain.dashy.DashyViewModel
import dev.meain.dashy.ImagePayload
import dev.meain.dashy.Project
import dev.meain.dashy.StartParams
import dev.meain.dashy.ValueName
import dev.meain.dashy.guessProject
import dev.meain.dashy.sectionAgents

/** What another app shared: text and any number of content:// files (photos or anything else). */
data class Incoming(val text: String?, val uris: List<Uri>, val mimes: List<String?> = emptyList())

/** The Mac takes this many attachments per message. */
const val MAX_ATTACHMENTS = 4

/**
 * The share sheet: start a new agent (the project guessed from a GitHub link in the text) or add it to an
 * existing agent's conversation, with the shared files attached.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ShareSheet(vm: DashyViewModel, incoming: Incoming, onDismiss: () -> Unit, onDone: (String) -> Unit) {
    val conn by vm.connection.collectAsState()
    val enabled = conn is ConnectionState.Connected
    val agents by vm.agents.collectAsState()
    var target by rememberSaveable { mutableStateOf("new") }
    var text by rememberSaveable { mutableStateOf(incoming.text.orEmpty()) }
    var projects by remember { mutableStateOf<List<Project>?>(null) }
    var project by rememberSaveable { mutableStateOf<String?>(null) }
    var guessed by rememberSaveable { mutableStateOf(false) }
    var agent by rememberSaveable { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    var projectMenu by remember { mutableStateOf(false) }
    val atts = remember { mutableStateListOf<Pair<ImagePayload, Bitmap?>>() }
    var loading by remember { mutableStateOf(incoming.uris.isNotEmpty()) }

    LaunchedEffect(enabled) {
        if (enabled && projects == null) vm.loadProjects { list ->
            projects = list
            val g = guessProject(incoming.text, list)
            if (project == null) {
                project = g?.path ?: vm.prefs.lastProject?.takeIf { last -> list.any { it.path == last } }
                guessed = g != null
            }
        }
    }
    LaunchedEffect(incoming) {
        incoming.uris.take(MAX_ATTACHMENTS).forEachIndexed { i, u ->
            val mime = incoming.mimes.getOrNull(i)
            val a = if (mime?.startsWith("image/") == true) vm.encodeImage(u)?.let { it.first to it.second } else vm.encodeFile(u)?.let { it to null }
            a?.let { atts.add(it) }
        }
        if (incoming.uris.size > MAX_ATTACHMENTS) vm.toast("Only the first $MAX_ATTACHMENTS files are attached")
        loading = false
    }

    val canSend = enabled && !busy && !loading && (text.isNotBlank() || atts.isNotEmpty()) &&
        (if (target == "new") project != null else agent != null)
    ModalBottomSheet(onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = DC.card) {
        Column(Modifier.fillMaxWidth().navigationBarsPadding().imePadding().padding(horizontal = 16.dp).padding(bottom = 12.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text("Share to Dashy", fontWeight = FontWeight.Bold, fontSize = 16.sp)
            OptionPicker("Send to", listOf(ValueName("new", "New agent"), ValueName("existing", "Existing agent")), target) { target = it }
            if (target == "new") Box {
                val name = projects?.firstOrNull { it.path == project }?.let { it.name.ifBlank { it.path.substringAfterLast('/') } } ?: project?.substringAfterLast('/')
                Column(Modifier.clickable(enabled = projects != null) { projectMenu = true }.padding(vertical = 4.dp)) {
                    Text("PROJECT", fontSize = 11.sp, fontWeight = FontWeight.Bold, color = DC.faint)
                    Text(
                        "▾ " + (name ?: if (projects == null) (if (enabled) "Loading…" else "Waiting for the Mac…") else "Choose project") +
                            if (guessed && name != null) "  (from the link)" else "",
                        color = DC.accent, fontWeight = FontWeight.SemiBold, fontSize = 14.sp,
                    )
                }
                DropdownMenu(projectMenu, { projectMenu = false }, Modifier.heightIn(max = 360.dp)) {
                    projects.orEmpty().forEach { p ->
                        DropdownMenuItem(text = { Text(p.name.ifBlank { p.path.substringAfterLast('/') }) }, onClick = { projectMenu = false; project = p.path; guessed = false })
                    }
                }
            } else {
                val list = sectionAgents(agents, AgentSort.NEEDS).flatMap { it.second }
                Text("AGENT", fontSize = 11.sp, fontWeight = FontWeight.Bold, color = DC.faint)
                LazyColumn(Modifier.heightIn(max = 220.dp)) {
                    if (list.isEmpty()) item { Text(if (enabled) "No agents." else "Waiting for the Mac…", color = DC.muted, modifier = Modifier.padding(8.dp)) }
                    items(list, key = { it.id }) { a ->
                        val on = a.id == agent
                        Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp)).background(if (on) DC.chip else Color.Transparent).clickable { agent = a.id }.padding(8.dp), verticalAlignment = Alignment.CenterVertically) {
                            StateDot(a.state, 8)
                            Spacer(Modifier.width(8.dp))
                            Text(a.title.ifBlank { "Untitled" }, fontWeight = if (on) FontWeight.Bold else FontWeight.Normal, color = if (on) DC.accent else DC.text, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                            Text(a.project, fontSize = 11.sp, color = DC.faint, maxLines = 1)
                        }
                    }
                }
            }
            PlainField(text, { text = it }, Modifier.fillMaxWidth(), singleLine = false, minLines = 2, maxLines = 8, placeholder = if (target == "new") "What should this agent do?" else "Message")
            if (loading || atts.isNotEmpty()) Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                if (loading) Text("Reading files…", fontSize = 12.sp, color = DC.muted)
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
            Row {
                Spacer(Modifier.weight(1f))
                Button(
                    onClick = {
                        busy = true
                        val files = atts.map { it.first }
                        val msg = text.trim().ifBlank { if (files.size == 1) "Look at the attached file." else "Look at the attached files." }
                        if (target == "new") {
                            vm.prefs.lastProject = project
                            vm.startWith(StartParams(project = project!!, prompt = msg), files) { id -> busy = false; if (id != null) onDone(id) }
                        } else {
                            val id = agent!!
                            vm.send(id, msg, files) { ok -> busy = false; if (ok) onDone(id) }
                        }
                    },
                    enabled = canSend, shape = RoundedCornerShape(20.dp), modifier = Modifier.height(44.dp).width(150.dp),
                ) { Text(if (busy) "Working…" else if (target == "new") "Start" else "Send") }
            }
        }
    }
}
