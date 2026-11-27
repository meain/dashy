package dev.meain.dashy.ui

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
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
import dev.meain.dashy.DashyViewModel
import dev.meain.dashy.VersionItem

/** The colour a version's activity gets: green working, orange needs you, purple finished, red error. */
fun versionActivityColor(activity: String?): Color = when (activity) {
    "working" -> DC.work
    "needs you" -> DC.need
    "finished" -> DC.done
    "error" -> DC.err
    else -> DC.faint
}

/** What the row says next to the name: the activity word, else the turn count. */
fun versionNote(v: VersionItem): String = when {
    v.gone -> "not available"
    v.current && v.activity == null -> "showing" + (v.turns?.let { " · $it turns" } ?: "")
    v.activity != null -> v.activity + (v.turns?.let { " · $it turns" } ?: "")
    else -> v.turns?.let { "$it turns" } ?: ""
}

/**
 * The card's versions as an outline, like the Mac's popover. Tap a row to show that version; the one on screen
 * keeps running when it is. Two buttons at the bottom make a new version from the end of this one, or copy it
 * into a card of its own.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun VersionsSheet(vm: DashyViewModel, agentId: String, enabled: Boolean, onDismiss: () -> Unit) {
    var list by remember { mutableStateOf<List<VersionItem>?>(null) }
    var busy by remember { mutableStateOf(false) }
    LaunchedEffect(agentId) { vm.versions(agentId) { list = it } }
    ModalBottomSheet(onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = DC.bg) {
        Column(Modifier.padding(horizontal = 16.dp).navigationBarsPadding().padding(bottom = 12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("VERSIONS", fontSize = 11.sp, fontWeight = FontWeight.Bold, color = DC.faint, modifier = Modifier.weight(1f))
                if (busy) CircularProgressIndicator(Modifier.size(14.dp), strokeWidth = 2.dp, color = DC.muted)
            }
            Column(Modifier.verticalScroll(rememberScrollState()).weight(1f, fill = false), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                val rows = list
                if (rows == null) Text("Loading…", color = DC.muted, fontSize = 14.sp, modifier = Modifier.padding(vertical = 8.dp))
                else if (rows.size <= 1) Text(
                    "Rewinding or forking keeps what was cut as a version you can come back to.",
                    color = DC.muted, fontSize = 13.sp, modifier = Modifier.padding(bottom = 6.dp),
                )
                rows?.forEach { v ->
                    VersionRow(v, enabled && !busy && !v.gone) {
                        if (v.current) return@VersionRow onDismiss()
                        busy = true
                        vm.switchVersion(agentId, v.id) { r -> busy = false; if (r != null) onDismiss() }
                    }
                }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedButton({
                    busy = true
                    vm.branch(agentId) { r -> busy = false; if (r != null) onDismiss() }
                }, Modifier.weight(1f), enabled = enabled && !busy, border = BorderStroke(1.dp, DC.line)) { Text("Fork here", color = DC.accent) }
                OutlinedButton({
                    busy = true
                    vm.forkToCard(agentId, null) { busy = false; onDismiss() }
                }, Modifier.weight(1f), enabled = enabled && !busy, border = BorderStroke(1.dp, DC.line)) { Text("Fork to card", color = DC.accent) }
            }
        }
    }
}

@Composable
private fun VersionRow(v: VersionItem, enabled: Boolean, onClick: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp))
            .background(if (v.current) DC.accent.copy(alpha = 0.12f) else Color.Transparent)
            .clickable(enabled = enabled, onClick = onClick)
            .padding(start = (8 + v.depth.coerceAtMost(4) * 14).dp, end = 8.dp, top = 10.dp, bottom = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(Modifier.size(8.dp).clip(CircleShape).background(if (v.current && v.activity == null) DC.accent else versionActivityColor(v.activity)))
        Spacer(Modifier.width(10.dp))
        Text(
            v.label, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis, fontSize = 15.sp,
            fontWeight = if (v.current) FontWeight.SemiBold else FontWeight.Normal, color = if (v.gone) DC.faint else DC.text,
        )
        Spacer(Modifier.width(8.dp))
        Text(versionNote(v), fontSize = 12.sp, color = if (v.activity != null) versionActivityColor(v.activity) else DC.muted, maxLines = 1)
    }
}
