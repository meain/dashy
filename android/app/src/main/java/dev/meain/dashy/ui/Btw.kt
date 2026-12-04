package dev.meain.dashy.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.meain.dashy.BtwChat
import dev.meain.dashy.DashyViewModel
import dev.meain.dashy.btwToolLine

/**
 * The /btw card above the composer: the side chat's questions with their tool rows and answers, as on the Mac.
 * Typing `/btw question` in the composer asks (a follow-up continues this chat); Past lists the agent's earlier chats.
 */
@Composable
fun BtwCard(agentId: String, ui: DashyViewModel.BtwUi, vm: DashyViewModel, enabled: Boolean) {
    Column(Modifier.fillMaxWidth().padding(horizontal = 8.dp).padding(top = 6.dp).clip(RoundedCornerShape(12.dp)).background(DC.chip).padding(10.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("btw · read-only", fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = DC.accent, modifier = Modifier.weight(1f))
            if (ui.chat != null) Text("New", fontSize = 12.sp, color = DC.muted, modifier = Modifier.clickable { vm.btwNew(agentId) }.padding(8.dp))
            val past = ui.past.size
            if (past > 0 && !ui.showPast) Text("Past ($past)", fontSize = 12.sp, color = DC.muted, modifier = Modifier.clickable { vm.btwShowPast(agentId, true) }.padding(8.dp))
            Icon(Icons.Default.Close, "Close", tint = DC.muted, modifier = Modifier.clickable { vm.btwClose(agentId) }.padding(4.dp))
        }
        Column(Modifier.heightIn(max = 280.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            val chat = ui.chat
            when {
                ui.showPast -> {
                    if (ui.past.isEmpty()) Text("No earlier side chats.", fontSize = 13.sp, color = DC.muted)
                    ui.past.forEach { c ->
                        Text(
                            c.title, fontSize = 14.sp, maxLines = 2, overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.fillMaxWidth().clickable { vm.btwPick(agentId, c) }.padding(vertical = 4.dp),
                        )
                    }
                }
                chat == null -> Text("Type /btw and a question. The answer comes from a copy of the conversation, so the agent is not interrupted.", fontSize = 13.sp, color = DC.muted)
                else -> BtwTurns(chat)
            }
        }
    }
}

@Composable
private fun BtwTurns(chat: BtwChat) {
    chat.turns.forEachIndexed { i, t ->
        val last = i == chat.turns.lastIndex
        Text(t.question, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = DC.muted)
        t.tools.forEach { Text(btwToolLine(it), fontFamily = Mono, fontSize = 12.sp, color = if (it.failed) DC.err else DC.faint, maxLines = 1, overflow = TextOverflow.Ellipsis) }
        if (t.answer.isNotBlank()) MarkdownText(t.answer)
        t.error?.let { Text(it, fontSize = 13.sp, color = DC.err) }
        if (last && chat.answering && t.error == null) Text(if (t.answer.isBlank()) "Thinking…" else "…", fontSize = 12.sp, color = DC.faint)
    }
}
