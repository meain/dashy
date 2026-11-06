package dev.meain.dashy.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.meain.dashy.DashyViewModel
import dev.meain.dashy.Instance

/** The small orange tag that marks a debug instance wherever its name shows. */
@Composable
fun DebugBadge() {
    Text(
        "DEBUG", fontSize = 9.sp, fontWeight = FontWeight.Bold, color = DC.need,
        modifier = Modifier.clip(RoundedCornerShape(99.dp)).background(DC.needBg).border(1.dp, DC.need, RoundedCornerShape(99.dp)).padding(horizontal = 6.dp),
    )
}

/** One row per saved instance: tap to switch, the pencil renames (and forgets). */
@Composable
fun InstanceRows(vm: DashyViewModel, onSwitched: () -> Unit = {}) {
    val list by vm.instances.collectAsState()
    var editing by remember { mutableStateOf<Instance?>(null) }
    Column(Modifier.fillMaxWidth().card()) {
        list.items.forEachIndexed { i, inst ->
            val active = inst.id == list.activeId
            Column(Modifier.fillMaxWidth().clickable { if (!active) { vm.switchTo(inst.id); onSwitched() } }) {
                Row(Modifier.fillMaxWidth().padding(start = 14.dp, top = 6.dp, bottom = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.size(9.dp).clip(CircleShape).background(if (inst.debug) DC.need else if (active) DC.work else DC.faint))
                    Column(Modifier.weight(1f).padding(start = 10.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            Text(inst.label, fontSize = 16.sp, fontWeight = if (active) FontWeight.Bold else FontWeight.Normal, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                            if (inst.debug) DebugBadge()
                        }
                        Text(
                            listOfNotNull(
                                inst.hostName.takeIf { it.isNotBlank() && it != inst.label },
                                inst.host?.removePrefix("http://"), inst.node?.let { "iroh" },
                                if (inst.token == null) "needs pairing" else null,
                            ).joinToString(" · "),
                            fontSize = 12.sp, color = DC.muted, maxLines = 1, overflow = TextOverflow.Ellipsis,
                        )
                    }
                    if (active) Text("Active", fontSize = 12.sp, color = DC.accent, fontWeight = FontWeight.Bold)
                    IconButton({ editing = inst }) { Icon(Icons.Default.Edit, "Rename ${inst.label}", tint = DC.muted, modifier = Modifier.size(18.dp)) }
                }
                if (i < list.items.lastIndex) Box(Modifier.fillMaxWidth().height(1.dp).background(DC.line))
            }
        }
    }
    editing?.let { inst ->
        var name by remember(inst.id) { mutableStateOf(inst.name) }
        var confirmForget by remember(inst.id) { mutableStateOf(false) }
        AlertDialog(
            onDismissRequest = { editing = null },
            title = { Text(if (confirmForget) "Forget ${inst.label}?" else "Name this instance") },
            text = {
                if (confirmForget) Text("This phone drops its pairing with it. Pair again with a new code to use it.")
                else Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    PlainField(name, { name = it }, Modifier.fillMaxWidth(), placeholder = inst.hostName.ifBlank { "Mac" }, label = "Name")
                    Text("Leave it empty to use the Mac's own name.", fontSize = 12.sp, color = DC.muted)
                }
            },
            confirmButton = {
                if (confirmForget) TextButton({ vm.forget(inst.id); editing = null }) { Text("Forget", color = DC.err) }
                else TextButton({ vm.renameInstance(inst.id, name); editing = null }) { Text("Save") }
            },
            dismissButton = {
                if (confirmForget) TextButton({ confirmForget = false }) { Text("Cancel") }
                else Row {
                    TextButton({ confirmForget = true }) { Text("Forget", color = DC.err) }
                    TextButton({ editing = null }) { Text("Cancel") }
                }
            },
        )
    }
}

/** Opened from the Agents header: switch instance, add one, or manage them in Settings. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun InstanceSwitcherSheet(vm: DashyViewModel, onDismiss: () -> Unit, onAdd: () -> Unit, onManage: () -> Unit) {
    ModalBottomSheet(onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = DC.bg) {
        Column(Modifier.padding(horizontal = 16.dp).navigationBarsPadding().padding(bottom = 12.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text("SWITCH INSTANCE", fontSize = 11.sp, fontWeight = FontWeight.Bold, color = DC.faint)
            InstanceRows(vm, onSwitched = onDismiss)
            OutlinedButton({ onDismiss(); onAdd() }, Modifier.fillMaxWidth().height(48.dp)) { Text("Add instance") }
            OutlinedButton({ onDismiss(); onManage() }, Modifier.fillMaxWidth().height(48.dp)) { Text("Manage in Settings") }
        }
    }
}
