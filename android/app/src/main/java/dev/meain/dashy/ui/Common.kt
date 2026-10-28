package dev.meain.dashy.ui

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.meain.dashy.ConnectionState
import dev.meain.dashy.Request
import dev.meain.dashy.isRisky
import java.time.Duration
import java.time.Instant
import java.time.OffsetDateTime
import kotlinx.coroutines.launch

object DC {
    val bg = Color(0xFFF6F6F8)
    val card = Color.White
    val line = Color(0xFFE3E3E6)
    val text = Color(0xFF1D1D1F)
    val muted = Color(0xFF6E6E73)
    val faint = Color(0xFFA1A1A6)
    val accent = Color(0xFF0A66E6)
    val need = Color(0xFFE8780C)
    val needBg = Color(0xFFFFF4E8)
    val work = Color(0xFF1F9D55)
    val done = Color(0xFF7D4DDC)
    val err = Color(0xFFD93126)
    val bgy = Color(0xFFF2C20F)
    val chip = Color(0xFFECECF0)
    val codeBg = Color(0xFF1F2328)
    val codeFg = Color(0xFFE6EDF3)
}

val Mono = FontFamily.Monospace

fun stateColor(state: String): Color = when (state) {
    "needs-you" -> DC.need
    "working", "starting" -> DC.work
    "done" -> DC.done
    "error" -> DC.err
    "background" -> DC.bgy
    else -> DC.faint
}

@Composable
fun DashyTheme(content: @Composable () -> Unit) {
    MaterialTheme(
        colorScheme = lightColorScheme(
            primary = DC.accent,
            background = DC.bg,
            surface = DC.card,
            onSurface = DC.text,
            error = DC.err,
        ),
        content = content,
    )
}

@Composable
fun StateDot(state: String, size: Int = 9) {
    Box(Modifier.size(size.dp).clip(CircleShape).background(stateColor(state)))
}

fun relTime(iso: String, now: Instant = Instant.now()): String {
    if (iso.isBlank()) return ""
    val t = runCatching { Instant.parse(iso) }.getOrNull()
        ?: runCatching { OffsetDateTime.parse(iso).toInstant() }.getOrNull() ?: return ""
    val s = Duration.between(t, now).seconds.coerceAtLeast(0)
    return when {
        s < 45 -> "now"
        s < 3600 -> "${(s / 60).coerceAtLeast(1)}m"
        s < 86400 -> "${s / 3600}h"
        else -> "${s / 86400}d"
    }
}

fun clockTime(ms: Long?): String =
    if (ms == null) "never" else java.text.SimpleDateFormat("HH:mm", java.util.Locale.getDefault()).format(java.util.Date(ms))

@Composable
fun ConnectionStrip(state: ConnectionState, host: String?) {
    val (bgc, fg, label) = when (state) {
        is ConnectionState.Connected -> Triple(Color(0xFFEAF8EF), DC.work, "Connected" + (host?.let { " to $it" } ?: ""))
        is ConnectionState.Connecting -> Triple(DC.needBg, DC.need, "Connecting…")
        is ConnectionState.Reconnecting -> Triple(DC.needBg, DC.need, "Reconnecting… (attempt ${state.attempt})")
        is ConnectionState.Unreachable -> Triple(Color(0xFFF3F3F5), DC.muted, "Mac unreachable · last seen ${clockTime(state.lastSeen)}")
        is ConnectionState.Unpaired -> Triple(Color(0xFFF3F3F5), DC.muted, "Not paired")
    }
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 4.dp)
            .clip(RoundedCornerShape(50)).background(bgc).padding(horizontal = 10.dp, vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Box(Modifier.size(8.dp).clip(CircleShape).background(fg))
        Text(label, color = fg, fontSize = 12.sp, maxLines = 1)
    }
}

@Composable
fun CodeBox(text: String, modifier: Modifier = Modifier, maxHeight: Int = 160) {
    Box(
        modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp)).background(DC.codeBg)
            .heightIn(max = maxHeight.dp).verticalScroll(rememberScrollState()),
    ) {
        SelectionContainer {
            Text(
                text, color = DC.codeFg, fontFamily = Mono, fontSize = 12.sp, lineHeight = 17.sp,
                modifier = Modifier.horizontalScroll(rememberScrollState()).padding(8.dp),
            )
        }
    }
}

/** Fills over [holdMs] while pressed; fires [onDone] when full, cancels on release. */
@Composable
fun HoldButton(label: String, enabled: Boolean, onDone: () -> Unit, modifier: Modifier = Modifier, holdMs: Int = 700) {
    val progress = remember { Animatable(0f) }
    val scope = rememberCoroutineScope()
    val base = if (enabled) DC.accent else DC.faint
    Box(
        modifier.height(44.dp).clip(RoundedCornerShape(12.dp)).background(base.copy(alpha = 0.3f))
            .pointerInput(enabled) {
                if (!enabled) return@pointerInput
                detectTapGestures(onPress = {
                    val job = scope.launch {
                        progress.animateTo(1f, tween(holdMs, easing = LinearEasing))
                        onDone()
                        progress.snapTo(0f)
                    }
                    tryAwaitRelease()
                    if (job.isActive) {
                        job.cancel()
                        scope.launch { progress.animateTo(0f, tween(150)) }
                    }
                })
            },
        contentAlignment = Alignment.Center,
    ) {
        Box(Modifier.fillMaxHeight().fillMaxWidth(progress.value).background(base).align(Alignment.CenterStart))
        Text(label, color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
    }
}

/** The pending request, inline: used on Home cards and above the composer in a thread. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun RequestPanel(
    req: Request,
    enabled: Boolean,
    onApprove: (option: String?) -> Unit,
    onDeny: () -> Unit,
    onAnswer: (String) -> Unit,
    modifier: Modifier = Modifier,
    more: Int = 0,
) {
    Column(
        modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(DC.needBg).padding(10.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        val header = when {
            req.plan -> "Plan approval"
            req.kind == "question" -> "Question"
            req.kind == "permission" -> "Permission"
            else -> "Needs you"
        } + if (more > 0) " · +$more more" else ""
        Text(header, color = DC.need, fontSize = 11.sp, fontWeight = FontWeight.Bold)
        when (req.kind) {
            "permission" -> {
                if (req.summary.isNotBlank()) {
                    Text(
                        req.summary, fontWeight = FontWeight.SemiBold, fontSize = 14.sp,
                        modifier = if (req.plan) Modifier.heightIn(max = 160.dp).verticalScroll(rememberScrollState()) else Modifier,
                    )
                }
                req.command?.takeIf { it.isNotBlank() }?.let { CodeBox(it) }
                req.detail?.takeIf { it.isNotBlank() && it != req.command }?.let {
                    Text(it, fontFamily = Mono, fontSize = 12.sp, color = DC.muted)
                }
                val risky = isRisky(req.command ?: req.summary)
                val extras = req.options.filter { it.kind == "allow_once" }.drop(1)
                var showMore by remember { mutableStateOf(false) }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    OutlinedButton(
                        onClick = onDeny, enabled = enabled, modifier = Modifier.weight(1f).height(44.dp),
                        shape = RoundedCornerShape(12.dp),
                        colors = ButtonDefaults.outlinedButtonColors(contentColor = DC.err),
                        border = BorderStroke(1.dp, DC.line),
                    ) { Text("Deny") }
                    if (risky) {
                        HoldButton(if (req.plan) "Hold to approve plan" else "Hold to approve", enabled, { onApprove(null) }, Modifier.weight(1.4f))
                    } else {
                        Button(
                            onClick = { onApprove(null) }, enabled = enabled,
                            modifier = Modifier.weight(1.4f).height(44.dp), shape = RoundedCornerShape(12.dp),
                        ) { Text(if (req.plan) "Approve plan" else "Approve") }
                    }
                }
                if (risky) Text("Risky command: press and hold to approve", fontSize = 11.sp, color = DC.muted)
                if (extras.isNotEmpty()) {
                    TextButton(onClick = { showMore = !showMore }) { Text(if (showMore) "Less" else "More") }
                    if (showMore) extras.forEach {
                        OutlinedButton(
                            onClick = { onApprove(it.id) }, enabled = enabled, modifier = Modifier.fillMaxWidth(),
                            shape = RoundedCornerShape(12.dp),
                        ) { Text(it.name) }
                    }
                }
            }
            "question" -> {
                var text by remember { mutableStateOf("") }
                if (req.summary.isNotBlank() && req.questions.isEmpty()) Text(req.summary, fontWeight = FontWeight.SemiBold)
                req.questions.forEach { q ->
                    Text(q.question, fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        q.options.forEach { o ->
                            androidx.compose.material3.AssistChip(
                                onClick = { onAnswer(o) }, enabled = enabled, label = { Text(o) },
                                border = BorderStroke(1.dp, DC.accent.copy(alpha = 0.4f)),
                            )
                        }
                    }
                }
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    OutlinedTextField(
                        text, { text = it }, Modifier.weight(1f), placeholder = { Text("Or type an answer") },
                        enabled = enabled, maxLines = 4,
                    )
                    Button(
                        onClick = { onAnswer(text.trim()); text = "" }, enabled = enabled && text.isNotBlank(),
                        shape = RoundedCornerShape(12.dp),
                    ) { Text("Send") }
                }
            }
            else -> {
                if (req.summary.isNotBlank()) Text(req.summary, fontSize = 14.sp)
                Text("Answer on the Mac", fontWeight = FontWeight.SemiBold, color = DC.need)
            }
        }
    }
}

fun Modifier.card(border: Color = DC.line, width: Int = 1): Modifier =
    this.clip(RoundedCornerShape(14.dp)).background(DC.card).border(width.dp, border, RoundedCornerShape(14.dp))
