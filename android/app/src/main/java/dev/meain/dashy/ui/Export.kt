package dev.meain.dashy.ui

import android.widget.Toast
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CheckBox
import androidx.compose.material.icons.filled.CheckBoxOutlineBlank
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.meain.dashy.DashyViewModel
import dev.meain.dashy.ExportChoice
import dev.meain.dashy.ExportResult

/** The phone's export switches, kept while the app runs so the next export starts where this one left off. */
private var lastChoice = ExportChoice()

/**
 * Export chat: the Mac's switches (tool calls, subagents, thinking, diffs, redaction) and a format; the Mac renders it
 * (`export`) and the phone shares the file or copies the text.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ExportSheet(vm: DashyViewModel, agentId: String, enabled: Boolean, onDismiss: () -> Unit) {
    val ctx = LocalContext.current
    val clip = LocalClipboardManager.current
    var c by remember { mutableStateOf(lastChoice) }
    var busy by rememberSaveable { mutableStateOf(false) }
    fun run(then: (ExportResult) -> Unit) {
        lastChoice = c
        busy = true
        vm.exportChat(agentId, c) { r -> busy = false; if (r != null) then(r) }
    }
    ModalBottomSheet(onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = DC.card) {
        Column(Modifier.padding(horizontal = 16.dp).navigationBarsPadding().padding(bottom = 12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Export chat", fontWeight = FontWeight.Bold, fontSize = 17.sp, modifier = Modifier.weight(1f))
                if (busy) CircularProgressIndicator(Modifier.size(14.dp), strokeWidth = 2.dp, color = DC.muted)
            }
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                FormatChip("Markdown", c.markdown) { c = c.copy(markdown = true) }
                FormatChip("HTML", !c.markdown) { c = c.copy(markdown = false) }
            }
            Toggle("Tool calls", c.tools) { c = c.copy(tools = it) }
            Toggle("Subagents", c.subagents) { c = c.copy(subagents = it) }
            Toggle("Thinking", c.thinking) { c = c.copy(thinking = it) }
            Toggle("Diffs", c.diffs) { c = c.copy(diffs = it) }
            Toggle("Redact secrets", c.redact) { c = c.copy(redact = it) }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.padding(top = 4.dp)) {
                MiniButton("Share…", enabled = enabled && !busy, primary = true) {
                    run { r ->
                        shareTextFile(ctx, r.name, r.text, if (r.format == "html") "text/html" else "text/markdown")
                        onDismiss()
                    }
                }
                MiniButton("Copy", enabled = enabled && !busy) {
                    run { r ->
                        clip.setText(AnnotatedString(r.text))
                        Toast.makeText(ctx, if (r.format == "html") "Copied HTML source" else "Copied markdown", Toast.LENGTH_SHORT).show()
                        onDismiss()
                    }
                }
            }
        }
    }
}

@Composable
private fun FormatChip(label: String, on: Boolean, onClick: () -> Unit) {
    Text(
        label, fontSize = 13.sp, color = if (on) DC.accent else DC.text,
        modifier = Modifier.clip(RoundedCornerShape(12.dp)).background(if (on) DC.accent.copy(alpha = 0.12f) else DC.chip)
            .clickable(onClick = onClick).padding(horizontal = 12.dp, vertical = 4.dp),
    )
}

@Composable
private fun Toggle(label: String, on: Boolean, onChange: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth().clickable { onChange(!on) }.padding(vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(if (on) Icons.Default.CheckBox else Icons.Default.CheckBoxOutlineBlank, null, tint = if (on) DC.accent else DC.faint, modifier = Modifier.size(20.dp))
        Spacer(Modifier.width(10.dp))
        Text(label, fontSize = 15.sp)
    }
}
