package dev.meain.dashy.ui

import android.content.Intent
import android.net.Uri
import android.widget.Toast
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ExpandLess
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.PushPin
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CheckboxDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.meain.dashy.AgentWidget
import dev.meain.dashy.ButtonRoute
import dev.meain.dashy.MdPart
import dev.meain.dashy.WidgetBlock
import dev.meain.dashy.WidgetButton
import dev.meain.dashy.WidgetItem
import dev.meain.dashy.WidgetLine
import dev.meain.dashy.buttonRoute
import dev.meain.dashy.logTail
import dev.meain.dashy.markdownParts
import dev.meain.dashy.orderedWidgets
import dev.meain.dashy.pressButton
import dev.meain.dashy.relPast
import dev.meain.dashy.tableColumnDp

/** ok, warn and error as the Mac colours them; null when the block didn't say. */
internal fun toneColor(tone: String?): Color? = when (tone) {
    "ok" -> DC.work
    "warn" -> DC.need
    "error" -> DC.err
    else -> null
}

private fun toneBg(tone: String?): Color = when (tone) {
    "ok" -> DC.okBg
    "error" -> DC.errBg
    else -> DC.needBg
}

/** The card's widget line (mockup 2B): a tinted callout, or the pinned summary with a thin progress bar. */
@Composable
internal fun WidgetLineView(w: WidgetLine) {
    if (w.text.isBlank()) return
    if (w.callout) {
        val tone = w.tone ?: "warn"
        Text(
            w.text, fontSize = 12.sp, color = toneColor(tone) ?: DC.need, maxLines = 2, overflow = TextOverflow.Ellipsis,
            modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp)).background(toneBg(tone)).padding(horizontal = 8.dp, vertical = 5.dp),
        )
        return
    }
    Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
        Text(w.text, fontSize = 12.sp, color = toneColor(w.tone) ?: DC.text, maxLines = 1, overflow = TextOverflow.Ellipsis)
        w.progress?.let { Bar(it, toneColor(w.tone) ?: DC.accent, 3) }
    }
}

@Composable
private fun Bar(fraction: Double, color: Color, height: Int) {
    Box(Modifier.fillMaxWidth().height(height.dp).clip(RoundedCornerShape(50)).background(DC.chip)) {
        Box(Modifier.fillMaxWidth(fraction.toFloat().coerceIn(0f, 1f)).height(height.dp).clip(RoundedCornerShape(50)).background(color))
    }
}

/** What widget actions need from the thread: ticking rows and sending a button's text. */
class WidgetActions(
    val enabled: Boolean,
    val check: (widget: String, block: Int, index: Int, on: Boolean) -> Unit,
    val send: (String) -> Unit,
    /** Whether rows can be ticked; off for an inline widget, which isn't stored. */
    val ticks: Boolean = enabled,
)

/** Runs a widget button (send, open, copy) and asks first when it needs confirming; [content] gets the press handler. */
@Composable
private fun WidgetButtonHost(actions: WidgetActions, content: @Composable ((WidgetButton) -> Unit) -> Unit) {
    val ctx = LocalContext.current
    val clipboard = LocalClipboardManager.current
    var asking by remember { mutableStateOf<WidgetButton?>(null) }
    val run: (ButtonRoute) -> Unit = { r ->
        when (r) {
            is ButtonRoute.Send -> actions.send(r.text)
            is ButtonRoute.Open -> runCatching { ctx.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(r.url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
            is ButtonRoute.Copy -> { clipboard.setText(AnnotatedString(r.text)); Toast.makeText(ctx, "Copied", Toast.LENGTH_SHORT).show() }
            ButtonRoute.None -> Unit
        }
    }
    content { b -> pressButton(b, { asking = it }, run) }
    asking?.let { b ->
        val r = buttonRoute(b)
        AlertDialog(
            onDismissRequest = { asking = null },
            title = { Text(b.label) },
            text = {
                Text(
                    when (r) {
                        is ButtonRoute.Send -> "Send “${r.text}” to the agent?"
                        is ButtonRoute.Open -> "Open ${r.url}?"
                        is ButtonRoute.Copy -> "Copy to the clipboard?"
                        ButtonRoute.None -> ""
                    },
                )
            },
            confirmButton = { TextButton({ asking = null; run(r) }) { Text(b.label, color = DC.accent) } },
            dismissButton = { TextButton({ asking = null }) { Text("Cancel") } },
            containerColor = DC.card,
        )
    }
}

/** The Widgets tab of the thread's detail sheet: every live widget, pinned first. */
@Composable
internal fun WidgetsTab(widgets: List<AgentWidget>, actions: WidgetActions) {
    WidgetButtonHost(actions) { press ->
        LazyColumn(contentPadding = PaddingValues(12.dp), verticalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.fillMaxSize()) {
            if (widgets.isEmpty()) item { Text("No widgets.", color = DC.muted, fontSize = 14.sp) }
            items(orderedWidgets(widgets), key = { it.id }) { w -> WidgetCard(w, actions, press) }
        }
    }
}

/** A `widget_show` widget in the thread: always open, never stored; ticks are read-only, buttons work. */
@Composable
internal fun InlineWidget(w: AgentWidget, actions: WidgetActions) {
    // Ticks need a stored widget, so they are off here whatever the connection says.
    val inline = remember(actions) { WidgetActions(actions.enabled, actions.check, actions.send, ticks = false) }
    WidgetButtonHost(actions) { press ->
        Column(Modifier.fillMaxWidth().card().padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            w.title?.takeIf { it.isNotBlank() }?.let { Text(it, fontWeight = FontWeight.SemiBold, fontSize = 15.sp) }
            w.blocks.forEach { b -> BlockView(w.id, b, inline, press) }
        }
    }
}

@Composable
private fun WidgetCard(w: AgentWidget, actions: WidgetActions, press: (WidgetButton) -> Unit) {
    var open by rememberSaveable(w.id) { mutableStateOf(w.open) }
    Column(Modifier.fillMaxWidth().card().padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(Modifier.fillMaxWidth().clickable { open = !open }, verticalAlignment = Alignment.CenterVertically) {
            if (w.pinned) { Icon(Icons.Default.PushPin, "Pinned", tint = DC.accent, modifier = Modifier.size(14.dp)); Spacer(Modifier.width(6.dp)) }
            Column(Modifier.weight(1f)) {
                Text(w.title ?: w.id, fontWeight = FontWeight.SemiBold, fontSize = 15.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                if (!open) w.summary?.let { Text(it.text, fontSize = 12.sp, color = toneColor(it.tone) ?: DC.muted, maxLines = 1, overflow = TextOverflow.Ellipsis) }
            }
            relTime(w.updated).takeIf { it.isNotBlank() }?.let { Text(it, fontSize = 11.sp, color = DC.faint) }
            Icon(if (open) Icons.Default.ExpandLess else Icons.Default.ExpandMore, null, tint = DC.faint)
        }
        if (open) w.blocks.forEach { b -> BlockView(w.id, b, actions, press) }
    }
}

private fun stepGlyph(status: String?): Pair<String, Color> = when (status) {
    "done" -> "✓" to DC.work
    "running" -> "●" to DC.accent
    "failed" -> "✕" to DC.err
    "held" -> "‖" to DC.need
    else -> "○" to DC.faint
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun BlockView(widget: String, b: WidgetBlock, actions: WidgetActions, press: (WidgetButton) -> Unit) {
    val ctx = LocalContext.current
    val clipboard = LocalClipboardManager.current
    val tone = toneColor(b.tone)
    when (b.type) {
        "markdown" -> Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            markdownParts(b.text.orEmpty()).forEach { p ->
                when (p) {
                    is MdPart.Text -> MarkdownText(p.text)
                    is MdPart.Task -> CheckRow(p.text, p.done, null, actions.ticks) { actions.check(widget, b.index, p.line, it) }
                }
            }
        }
        "progress" -> Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            val f = b.fraction ?: 0.0
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(b.label.orEmpty(), fontSize = 13.sp, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text("${(f * 100).toInt()}%", fontSize = 12.sp, color = DC.muted)
            }
            Bar(f, tone ?: DC.accent, 6)
            b.detail?.let { Text(it, fontSize = 12.sp, color = DC.muted) }
        }
        "metric" -> Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                b.label?.let { Text(it, fontSize = 12.sp, color = DC.muted) }
                Text(b.value.orEmpty(), fontSize = 22.sp, fontWeight = FontWeight.Bold, color = tone ?: DC.text)
                val sub = listOfNotNull(b.detail, b.since?.let { s -> relPast(s)?.let { "since $it" } }).joinToString(" · ")
                if (sub.isNotBlank()) Text(sub, fontSize = 12.sp, color = DC.muted)
            }
            if (b.trend.size > 1) Sparkline(b.trend, tone ?: DC.accent)
        }
        "checklist" -> Column {
            b.items.forEachIndexed { i, it -> CheckRow(it.text, it.done == true, it.note, actions.ticks) { on -> actions.check(widget, b.index, i, on) } }
        }
        "steps" -> Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            b.items.forEach { it ->
                val (g, c) = stepGlyph(it.status)
                Row(verticalAlignment = Alignment.Top) {
                    Text(g, color = c, fontSize = 13.sp, modifier = Modifier.width(18.dp))
                    Column(Modifier.weight(1f)) {
                        Text(it.text, fontSize = 13.sp, color = if (it.status == "todo") DC.muted else DC.text)
                        it.note?.let { n -> Text(n, fontSize = 11.sp, color = DC.muted) }
                    }
                    it.state?.let { s -> Text(s, fontSize = 11.sp, color = c) }
                }
            }
        }
        "stats" -> FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            b.items.forEach { it ->
                Column(Modifier.clip(RoundedCornerShape(10.dp)).background(DC.quietBg).padding(horizontal = 14.dp, vertical = 10.dp)) {
                    Text(it.value.orEmpty(), fontWeight = FontWeight.Bold, fontSize = 22.sp, color = toneColor(it.tone) ?: DC.text)
                    Text(it.text, fontSize = 13.sp, color = DC.muted)
                }
            }
        }
        "kv" -> Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            b.items.forEach { it ->
                Row {
                    Text(it.text, fontSize = 12.sp, color = DC.muted, modifier = Modifier.width(110.dp), maxLines = 2, overflow = TextOverflow.Ellipsis)
                    Text(it.value.orEmpty(), fontSize = 13.sp, fontFamily = Mono, modifier = Modifier.weight(1f))
                }
            }
        }
        "chips" -> FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            b.items.forEach { Pill(it.text, toneColor(it.tone) ?: DC.muted) }
        }
        "links" -> Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            b.items.forEach { it -> LinkRow(it) }
        }
        "table", "compare" -> TableView(b.columns, b.rows, firstBold = b.type == "compare")
        "callout" -> Column(
            Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(toneBg(b.tone ?: "warn")).padding(10.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(b.text.orEmpty(), fontSize = 13.sp, color = toneColor(b.tone ?: "warn") ?: DC.text)
            if (b.buttons.isNotEmpty()) Buttons(b.buttons, actions.enabled, press)
        }
        "buttons" -> Buttons(b.buttons, actions.enabled, press)
        "code" -> CodeBox(b.text.orEmpty(), maxHeight = 240)
        "log" -> CodeBox(logTail(b).joinToString("\n"), maxHeight = 240)
        "file" -> Column(Modifier.fillMaxWidth().clickable {
            clipboard.setText(AnnotatedString(b.path.orEmpty()))
            Toast.makeText(ctx, "Path copied", Toast.LENGTH_SHORT).show()
        }) {
            b.label?.let { Text(it, fontSize = 13.sp, fontWeight = FontWeight.SemiBold) }
            Text(b.path.orEmpty(), fontFamily = Mono, fontSize = 12.sp, color = DC.muted)
        }
        else -> (b.text ?: b.value)?.let { Text(it, fontSize = 13.sp) }
    }
}

@Composable
private fun CheckRow(text: String, done: Boolean, note: String?, enabled: Boolean, onToggle: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).clickable(enabled = enabled) { onToggle(!done) }, verticalAlignment = Alignment.CenterVertically) {
        // The row takes the tap, so the box itself isn't a second target; it is 48dp wide for the eye as much as the thumb.
        Checkbox(done, null, enabled = enabled, colors = CheckboxDefaults.colors(checkedColor = DC.accent), modifier = Modifier.size(48.dp))
        Column(Modifier.weight(1f).padding(vertical = 6.dp)) {
            Text(text, fontSize = 15.sp, color = if (done) DC.muted else DC.text, textDecoration = if (done) TextDecoration.LineThrough else null)
            note?.let { Text(it, fontSize = 12.sp, color = DC.muted) }
        }
    }
}

@Composable
private fun LinkRow(it: WidgetItem) {
    val ctx = LocalContext.current
    val url = it.url?.takeIf { u -> u.startsWith("http://") || u.startsWith("https://") }
    Column(Modifier.fillMaxWidth().heightIn(min = 48.dp).clickable(enabled = url != null) {
        runCatching { ctx.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
    }.padding(vertical = 4.dp), verticalArrangement = Arrangement.Center) {
        Text(it.text, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = if (url != null) DC.accent else DC.text, maxLines = 1, overflow = TextOverflow.Ellipsis)
        (it.note ?: it.url)?.let { n -> Text(n, fontSize = 11.sp, color = DC.muted, maxLines = 1, overflow = TextOverflow.Ellipsis) }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Buttons(buttons: List<WidgetButton>, enabled: Boolean, press: (WidgetButton) -> Unit) {
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        buttons.forEach { b ->
            // Links and copies need no Mac, so they work while offline; a send doesn't.
            val on = buttonRoute(b).let { it != ButtonRoute.None && (enabled || it !is ButtonRoute.Send) }
            if (b.primary) Button({ press(b) }, enabled = on, shape = RoundedCornerShape(12.dp), modifier = Modifier.heightIn(min = 48.dp)) { Text(b.label) }
            else OutlinedButton({ press(b) }, enabled = on, shape = RoundedCornerShape(12.dp), modifier = Modifier.heightIn(min = 48.dp)) { Text(b.label) }
        }
    }
}

@Composable
private fun TableView(columns: List<String>, rows: List<List<String>>, firstBold: Boolean) {
    val n = maxOf(columns.size, rows.maxOfOrNull { it.size } ?: 0)
    if (n == 0) return
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        // Columns share the full width; only when they can't fit at their minimum does the table scroll sideways.
        val w = tableColumnDp(n, maxWidth.value).dp
        Column(Modifier.horizontalScroll(rememberScrollState())) {
            if (columns.isNotEmpty()) Row(Modifier.background(DC.quietBg)) {
                (0 until n).forEach { i -> Cell(columns.getOrElse(i) { "" }, w, bold = true, color = DC.muted) }
            }
            rows.forEach { r ->
                Row { (0 until n).forEach { i -> Cell(r.getOrElse(i) { "" }, w, bold = firstBold && i == 0) } }
            }
        }
    }
}

@Composable
private fun Cell(text: String, width: Dp, bold: Boolean, color: Color = DC.text) =
    Text(text, fontSize = 14.sp, fontWeight = if (bold) FontWeight.SemiBold else FontWeight.Normal, color = color,
        maxLines = 4, overflow = TextOverflow.Ellipsis, modifier = Modifier.width(width).padding(horizontal = 8.dp, vertical = 8.dp))

@Composable
private fun Sparkline(values: List<Double>, color: Color) {
    Canvas(Modifier.size(84.dp, 30.dp)) {
        val lo = values.min()
        val span = (values.max() - lo).takeIf { it > 0 } ?: 1.0
        val step = size.width / (values.size - 1)
        val path = Path()
        values.forEachIndexed { i, v ->
            val p = Offset(i * step, size.height - ((v - lo) / span).toFloat() * size.height)
            if (i == 0) path.moveTo(p.x, p.y) else path.lineTo(p.x, p.y)
        }
        drawPath(path, color, style = Stroke(width = 2.dp.toPx()))
    }
}
