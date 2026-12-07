package dev.meain.dashy.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.Send
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.Close
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.meain.dashy.DashyViewModel
import dev.meain.dashy.QuickAction
import dev.meain.dashy.QuickAsk
import dev.meain.dashy.quickActions
import dev.meain.dashy.quickStartedAgent

/**
 * The quick ask, the first row of the Agents list: one line goes to the Mac's ⇧⌘N helper. The answer streams into a card
 * with "Make it an agent"; a task shows the helper's pick with Start; a started agent opens.
 */
@Composable
internal fun QuickAskDock(vm: DashyViewModel, enabled: Boolean, onOpen: (String) -> Unit, modifier: Modifier = Modifier) {
    val q by vm.quickAsk.collectAsState()
    var text by rememberSaveable { mutableStateOf("") }
    var follow by rememberSaveable { mutableStateOf("") }
    val started = quickStartedAgent(q)
    LaunchedEffect(started) {
        if (started != null) { vm.clearQuickAsk(); onOpen(started) }
    }
    Column(modifier, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        q?.let { QuickCard(it, enabled, follow, { follow = it }, vm) }
        // The field hides behind a card that has its own follow-up box.
        if (q == null) AskField(text, { text = it }, "Quick ask", enabled) {
            vm.quickAsk(text) { ok -> if (ok) text = "" }
        }
    }
}

@Composable
private fun AskField(value: String, onChange: (String) -> Unit, placeholder: String, enabled: Boolean, onSend: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(22.dp)).background(DC.card).border(1.dp, DC.line, RoundedCornerShape(22.dp))
            .padding(start = 14.dp, end = 2.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(Icons.Default.AutoAwesome, null, tint = DC.faint, modifier = Modifier.size(16.dp))
        Spacer(Modifier.width(8.dp))
        androidx.compose.foundation.text.BasicTextField(
            value, onChange, Modifier.weight(1f).padding(vertical = 10.dp), enabled = enabled, maxLines = 4,
            textStyle = androidx.compose.ui.text.TextStyle(fontSize = 15.sp, color = if (enabled) DC.text else DC.faint),
            cursorBrush = androidx.compose.ui.graphics.SolidColor(DC.accent),
            keyboardOptions = androidx.compose.foundation.text.KeyboardOptions(capitalization = androidx.compose.ui.text.input.KeyboardCapitalization.Sentences),
            decorationBox = { inner -> androidx.compose.foundation.layout.Box { if (value.isEmpty()) Text(placeholder, fontSize = 15.sp, color = DC.faint); inner() } },
        )
        IconButton(onSend, enabled = enabled && value.isNotBlank()) {
            Icon(Icons.AutoMirrored.Filled.Send, "Ask", tint = if (enabled && value.isNotBlank()) DC.accent else DC.faint)
        }
    }
}

@Composable
private fun QuickCard(q: QuickAsk, enabled: Boolean, follow: String, onFollow: (String) -> Unit, vm: DashyViewModel) {
    val acts = quickActions(q)
    Column(
        Modifier.fillMaxWidth().card(if (q.state == "failed") DC.err else DC.line).padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(q.question, fontWeight = FontWeight.SemiBold, fontSize = 14.sp, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
            if (QuickAction.Dismiss in acts) IconButton({ vm.dismissQuickAsk() }, Modifier.size(32.dp)) { Icon(Icons.Default.Close, "Close", tint = DC.faint) }
        }
        if (q.busy) Row(verticalAlignment = Alignment.CenterVertically) {
            CircularProgressIndicator(Modifier.size(12.dp), strokeWidth = 2.dp, color = DC.work)
            Spacer(Modifier.width(8.dp))
            val what = q.activity?.takeIf { it.isNotBlank() } ?: if (q.state == "starting") "Starting an agent" + (q.task?.name?.let { " in $it" } ?: "") + "…" else "Thinking…"
            Text(what, fontSize = 12.sp, color = DC.work, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        // No height cap: the card lives in the list, which scrolls.
        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            when (q.state) {
                "task" -> q.task?.let { t ->
                    Text("Looks like a task for an agent", fontSize = 12.sp, color = DC.muted)
                    Text(t.name.ifBlank { t.project }, fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                    if (t.project.isNotBlank()) Text(t.project, fontFamily = Mono, fontSize = 11.sp, color = DC.faint, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    if (t.summary.isNotBlank()) Text(t.summary, fontSize = 13.sp)
                    val opts = listOfNotNull(t.model, t.mode, t.effort, t.isolation.takeIf { it.isNotBlank() && it != "sameDirectory" }).joinToString(" · ")
                    if (opts.isNotBlank()) Text(opts, fontSize = 11.sp, color = DC.muted)
                }
                "failed" -> Text(q.error ?: "The quick ask failed", fontSize = 13.sp, color = DC.err)
                "started" -> Text("Started", fontSize = 13.sp, color = DC.work)
                else -> if (q.text.isNotBlank()) MarkdownText(q.text)
            }
            if (q.state == "answered" && q.sources.isNotEmpty()) Text("Sources: " + q.sources.joinToString(" · "), fontSize = 11.sp, color = DC.muted)
        }
        if (QuickAction.FollowUp in acts) AskField(follow, onFollow, "Follow up", enabled) {
            vm.quickAsk(follow, previous = q.id) { ok -> if (ok) onFollow("") }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            if (QuickAction.Start in acts) Button({ vm.quickAskAgent() }, enabled = enabled, modifier = Modifier.weight(1f).height(40.dp), shape = RoundedCornerShape(12.dp)) { Text("Start") }
            if (QuickAction.Cancel in acts) OutlinedButton({ vm.dismissQuickAsk() }, modifier = Modifier.weight(1f).height(40.dp), shape = RoundedCornerShape(12.dp)) { Text("Cancel") }
            if (QuickAction.MakeAgent in acts) OutlinedButton({ vm.quickAskAgent() }, enabled = enabled, modifier = Modifier.height(40.dp), shape = RoundedCornerShape(12.dp)) {
                Text("Make it an agent")
            }
        }
    }
}
