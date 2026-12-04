package dev.meain.dashy.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.clickable
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.meain.dashy.AgentCard
import dev.meain.dashy.ContextBreakdown
import dev.meain.dashy.DashyViewModel
import dev.meain.dashy.compactionChipText
import dev.meain.dashy.summarizeOffer
import dev.meain.dashy.tokensLabel
import dev.meain.dashy.windowShare
import kotlinx.coroutines.delay
import java.time.Instant

private fun rowColor(kind: String): Color = when (kind) {
    "rest" -> Color(0xFF667085)
    "files" -> Color(0xFF4C9A6A)
    "commands" -> Color(0xFFE8A33D)
    "edits" -> Color(0xFF7D4DDC)
    "subagents" -> Color(0xFF0A66E6)
    "lookups" -> Color(0xFF14A3B8)
    else -> Color(0xFFD93126)
}

/** What fills the context window: a bar, a row per kind with its largest item, then Summarize and Compact all. All of it but the total is an estimate. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ContextSheet(a: AgentCard?, agentId: String, percent: Int, vm: DashyViewModel, enabled: Boolean, onDismiss: () -> Unit) {
    val b by produceState<ContextBreakdown?>(null, agentId) { vm.contextBreakdown(agentId) { value = it ?: ContextBreakdown() } }
    var confirm by remember { mutableStateOf<String?>(null) } // "summarize" or "compact"
    ModalBottomSheet(onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = DC.card) {
        Column(Modifier.padding(horizontal = 16.dp).navigationBarsPadding().padding(bottom = 12.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text("Context · $percent% (≈)", fontWeight = FontWeight.Bold, fontSize = 17.sp)
            val d = b
            when {
                d == null -> Text("Reading the transcript…", color = DC.muted, fontSize = 13.sp)
                d.rows.isEmpty() -> Text("Nothing to show yet: the agent hasn't reported its context size.", color = DC.muted, fontSize = 13.sp)
                else -> {
                    Row(Modifier.fillMaxWidth().height(10.dp).clip(RoundedCornerShape(5.dp)).background(DC.line)) {
                        d.rows.forEach { r ->
                            val w = windowShare(r.tokens, d.size).toFloat()
                            if (w > 0f) Box(Modifier.weight(w).height(10.dp).background(rowColor(r.kind)))
                        }
                        val free = (1f - windowShare(d.used, d.size).toFloat())
                        if (free > 0f) Box(Modifier.weight(free).height(10.dp))
                    }
                    Text("≈ ${tokensLabel(d.used)} of ${tokensLabel(d.size)} tokens, split by the size of the text in the chat", color = DC.muted, fontSize = 12.sp)
                    d.rows.forEach { r ->
                        Row(Modifier.fillMaxWidth().padding(top = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                            Box(Modifier.width(10.dp).height(10.dp).clip(RoundedCornerShape(3.dp)).background(rowColor(r.kind)))
                            Text(if (r.count > 0) "${r.title} · ${r.count}" else r.title, fontSize = 14.sp, modifier = Modifier.weight(1f).padding(start = 8.dp))
                            Text("≈ ${tokensLabel(r.tokens)} · ${Math.round(windowShare(r.tokens, d.size) * 100)}%", fontSize = 13.sp, color = DC.muted)
                        }
                        r.top?.let { t ->
                            if (r.count > 1 || t.tokens * 4 >= r.tokens) Row(Modifier.fillMaxWidth().padding(start = 18.dp)) {
                                Text("largest: ${t.label}" + if (t.count > 1) " ${t.count}×" else "", fontSize = 12.sp, color = DC.faint, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                                if (r.count > 1) Text("≈ ${tokensLabel(t.tokens)}", fontSize = 12.sp, color = DC.faint)
                            }
                        }
                    }
                    val offer = summarizeOffer(d)
                    Column(Modifier.padding(top = 10.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        if (offer != null) MiniButton("Summarize from before ${offer.label}", enabled = enabled, primary = true) { confirm = "summarize" }
                        if (d.canCompact) MiniButton("Compact all", enabled = enabled) { confirm = "compact" }
                    }
                }
            }
        }
    }
    confirm?.let { what ->
        val offer = b?.let { summarizeOffer(it) }
        AlertDialog(
            onDismissRequest = { confirm = null },
            title = { Text(if (what == "compact") "Compact the conversation?" else "Summarize from before ${offer?.label.orEmpty()}?") },
            text = {
                Text(
                    if (what == "compact") "The whole conversation is replaced by a summary. It can be undone from the card."
                    else "Everything after the reply that came before it is replaced by a summary the agent writes. The full conversation stays as an earlier version.",
                )
            },
            confirmButton = {
                TextButton({
                    confirm = null
                    onDismiss()
                    if (what == "compact") vm.compact(agentId) else offer?.let { vm.summarize(agentId, it.entry) }
                }) { Text(if (what == "compact") "Compact" else "Summarize", color = DC.accent) }
            },
            dismissButton = { TextButton({ confirm = null }) { Text("Cancel") } },
            containerColor = DC.card,
        )
    }
}

/** The card's chip: "compacts in 2m", "compacting…", "compacted · Undo" or "restored · Redo". */
@Composable
fun CompactionChipView(a: AgentCard, vm: DashyViewModel, enabled: Boolean) {
    val c = a.compaction ?: return
    val now by produceState(Instant.now()) { while (true) { delay(30_000); value = Instant.now() } }
    val text = compactionChipText(c, now) ?: return
    val action = when (c.kind) { "undo" -> "Undo"; "redo" -> "Redo"; else -> null }
    if (action == null) Pill(text, DC.accent)
    else Row(verticalAlignment = Alignment.CenterVertically) {
        Pill("$text ·", if (c.kind == "undo") DC.done else DC.accent)
        Text(
            action, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = if (enabled) DC.done else DC.faint,
            modifier = Modifier.clickable(enabled = enabled) { vm.compactUndo(a.id, c.id.orEmpty(), redo = c.kind == "redo") }.padding(horizontal = 6.dp, vertical = 4.dp),
        )
    }
}
