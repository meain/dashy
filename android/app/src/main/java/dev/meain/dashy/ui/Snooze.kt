package dev.meain.dashy.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.meain.dashy.AgentCard
import dev.meain.dashy.DashyViewModel
import dev.meain.dashy.SNOOZE_CHOICES
import dev.meain.dashy.snoozeLabel

/** Snooze: the Mac's presets. The agent folds into the Later row until then (or its next message, or the end of its turn). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SnoozeSheet(a: AgentCard, vm: DashyViewModel, onDismiss: () -> Unit) {
    ModalBottomSheet(onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = DC.card) {
        Column(Modifier.padding(horizontal = 16.dp).navigationBarsPadding().padding(bottom = 12.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text("Snooze", fontWeight = FontWeight.Bold, fontSize = 17.sp)
            Text(a.title, color = DC.muted, fontSize = 13.sp, maxLines = 1, modifier = Modifier.padding(bottom = 6.dp))
            SNOOZE_CHOICES.forEach { (label, until) ->
                Text(
                    label, fontSize = 16.sp,
                    modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp)).clickable { vm.snooze(a.id, until); onDismiss() }.padding(vertical = 12.dp, horizontal = 4.dp),
                )
            }
        }
    }
}

/** The Later row at the bottom of Agents: snoozed agents folded away, a tap unfolds them, each with Wake now. */
@Composable
fun LaterRow(later: List<AgentCard>, expanded: Boolean, onToggle: () -> Unit, vm: DashyViewModel, enabled: Boolean, onOpen: (String) -> Unit) {
    Column(Modifier.fillMaxWidth().card(DC.line, 1).padding(vertical = 4.dp)) {
        Row(Modifier.fillMaxWidth().clickable(onClick = onToggle).padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("Later · ${later.size}", fontWeight = FontWeight.SemiBold, fontSize = 14.sp, modifier = Modifier.weight(1f))
            Text(if (expanded) "▴" else "▾", color = DC.faint)
        }
        if (expanded) later.forEach { a ->
            Row(Modifier.fillMaxWidth().padding(start = 12.dp, end = 8.dp, top = 2.dp, bottom = 2.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f).clickable { onOpen(a.id) }.padding(vertical = 4.dp)) {
                    Text(a.title, fontSize = 14.sp, maxLines = 1)
                    Text(a.snoozed?.let { snoozeLabel(it) }.orEmpty(), fontSize = 12.sp, color = DC.muted)
                }
                MiniButton("Wake now", enabled = enabled) { vm.unsnooze(a.id) }
            }
        }
    }
}
