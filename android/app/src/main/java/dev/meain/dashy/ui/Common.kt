package dev.meain.dashy.ui

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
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
import androidx.compose.material.icons.filled.Close
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import dev.meain.dashy.Tok
import dev.meain.dashy.highlight
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalHapticFeedback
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
    /** Snapshot state, so every reader recomposes when the theme flips. */
    var dark by mutableStateOf(false)
    private fun p(light: Long, dk: Long) = Color(if (dark) dk else light)
    val bg get() = p(0xFFF6F6F8, 0xFF111214)
    val card get() = p(0xFFFFFFFF, 0xFF1C1D20)
    val line get() = p(0xFFE3E3E6, 0xFF2E3034)
    val text get() = p(0xFF1D1D1F, 0xFFECECEF)
    val muted get() = p(0xFF6E6E73, 0xFF9A9AA2)
    val faint get() = p(0xFFA1A1A6, 0xFF6B6B73)
    val accent get() = p(0xFF0A66E6, 0xFF4C9AFF)
    val need get() = p(0xFFE8780C, 0xFFF59A3C)
    val needBg get() = p(0xFFFFF4E8, 0xFF33261A)
    val work get() = p(0xFF1F9D55, 0xFF3CC878)
    val done get() = p(0xFF7D4DDC, 0xFFA283F0)
    val err get() = p(0xFFD93126, 0xFFFF6B60)
    val bgy get() = p(0xFFF2C20F, 0xFFF2C20F)
    val chip get() = p(0xFFECECF0, 0xFF2A2B2F)
    val codeBg get() = p(0xFF1F2328, 0xFF0B0C0E)
    val codeFg get() = p(0xFFE6EDF3, 0xFFE6EDF3)
    /** Markdown code fences follow the theme (diffs and shell output keep the always-dark codeBg). */
    val fenceBg get() = p(0xFFF2F4F7, 0xFF0B0C0E)
    val fenceFg get() = p(0xFF1F2328, 0xFFE6EDF3)
    val toolBg get() = p(0xFFEFEFF2, 0xFF26272B)
    val errBg get() = p(0xFFFDECEA, 0xFF3A1F1D)
    val okBg get() = p(0xFFEAF8EF, 0xFF16301F)
    val quietBg get() = p(0xFFF3F3F5, 0xFF26272B)
    val addBg get() = p(0xFFE6F6EA, 0xFF16301F)
    val delBg get() = p(0xFFFCE8E6, 0xFF3A1F1D)
    val onAccent = Color.White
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
fun DashyTheme(theme: String = "light", textScale: Float = 0f, content: @Composable () -> Unit) {
    val dark = theme == "dark" || (theme == "system" && isSystemInDarkTheme())
    DC.dark = dark
    val base = if (dark) darkColorScheme() else lightColorScheme()
    // A chosen text size replaces the system font scale; 0 keeps following the system.
    val density = androidx.compose.ui.platform.LocalDensity.current
    val scaled = if (textScale > 0f) androidx.compose.ui.unit.Density(density.density, textScale) else density
    androidx.compose.runtime.CompositionLocalProvider(androidx.compose.ui.platform.LocalDensity provides scaled) {
    MaterialTheme(
        colorScheme = base.copy(
            primary = DC.accent, onPrimary = DC.onAccent, background = DC.bg, onBackground = DC.text,
            surface = DC.card, onSurface = DC.text, onSurfaceVariant = DC.muted, error = DC.err, outline = DC.line, outlineVariant = DC.line,
            surfaceVariant = DC.chip, secondaryContainer = DC.chip, onSecondaryContainer = DC.text,
            surfaceContainer = DC.card, surfaceContainerLow = DC.card, surfaceContainerHigh = DC.card, surfaceContainerHighest = DC.chip,
        ),
        content = content,
    )
    }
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
    // Connected is shown as a small dot beside the Mac's name on Home; only problems get a banner.
    if (state is ConnectionState.Connected) return
    val (bgc, fg, label) = when (state) {
        is ConnectionState.Connected -> Triple(DC.okBg, DC.work, "Connected" + (host?.let { " to $it" } ?: ""))
        is ConnectionState.Connecting -> Triple(DC.needBg, DC.need, "Connecting…")
        is ConnectionState.Reconnecting -> Triple(DC.needBg, DC.need, "Reconnecting… (attempt ${state.attempt})")
        is ConnectionState.Unreachable -> Triple(DC.quietBg, DC.muted, "Mac unreachable · last seen ${clockTime(state.lastSeen)}")
        is ConnectionState.Unpaired -> Triple(DC.quietBg, DC.muted, "Not paired")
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
fun CodeBox(text: String, modifier: Modifier = Modifier, maxHeight: Int = 160, lang: String = "") {
    val colored = remember(text, lang, DC.dark) { codeText(text, lang, DC.dark) }
    Box(
        modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp)).background(DC.fenceBg)
            .heightIn(max = maxHeight.dp).verticalScroll(rememberScrollState()),
    ) {
        SelectionContainer {
            Text(
                colored, color = DC.fenceFg, fontFamily = Mono, fontSize = 12.sp, lineHeight = 17.sp,
                modifier = Modifier.horizontalScroll(rememberScrollState()).padding(8.dp),
            )
        }
    }
}

/** The colour of each token kind on the fence background (GitHub's light and dark palettes). */
private fun tokColor(t: Tok, dark: Boolean) = if (dark) darkTok(t) else lightTok(t)

private fun lightTok(t: Tok) = when (t) {
    Tok.Keyword -> Color(0xFFCF222E)
    Tok.Type -> Color(0xFF953800)
    Tok.String -> Color(0xFF0A3069)
    Tok.Comment -> Color(0xFF6E7781)
    Tok.Number -> Color(0xFF0550AE)
    Tok.Literal -> Color(0xFF0550AE)
    Tok.Key -> Color(0xFF116329)
}

private fun darkTok(t: Tok) = when (t) {
    Tok.Keyword -> Color(0xFFFF7B72)
    Tok.Type -> Color(0xFFFFA657)
    Tok.String -> Color(0xFFA5D6FF)
    Tok.Comment -> Color(0xFF8B949E)
    Tok.Number -> Color(0xFF79C0FF)
    Tok.Literal -> Color(0xFF79C0FF)
    Tok.Key -> Color(0xFF7EE787)
}

/** [text] with [highlight]'s colours for [lang] (plain when the language is unknown). */
fun codeText(text: String, lang: String, dark: Boolean): AnnotatedString = buildAnnotatedString {
    append(text)
    for (r in highlight(lang, text)) addStyle(SpanStyle(color = tokColor(r.tok, dark)), r.start, r.end)
}

/** Fills over [holdMs] while pressed; fires [onDone] when full, cancels on release. */
@Composable
fun HoldButton(label: String, enabled: Boolean, onDone: () -> Unit, modifier: Modifier = Modifier, holdMs: Int = 700, key: Any? = null) {
    val progress = remember { Animatable(0f) }
    val scope = rememberCoroutineScope()
    val done by rememberUpdatedState(onDone)
    val base = if (enabled) DC.accent else DC.faint
    Box(
        modifier.height(44.dp).clip(RoundedCornerShape(12.dp)).background(base.copy(alpha = 0.3f))
            .pointerInput(enabled, key) {
                if (!enabled) return@pointerInput
                detectTapGestures(onPress = {
                    val job = scope.launch {
                        progress.animateTo(1f, tween(holdMs, easing = LinearEasing))
                        done()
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
    enabledIn: Boolean,
    approve: (option: String?) -> Unit,
    deny: () -> Unit,
    answer: (String) -> Unit,
    modifier: Modifier = Modifier,
    more: Int = 0,
) {
    val buzz = rememberBuzz()
    // One press per request: locked until the request changes (or a few seconds pass, so a failed call can be retried).
    var pressed by remember(req.id) { mutableStateOf(false) }
    LaunchedEffect(pressed, req.id) {
        if (pressed) {
            kotlinx.coroutines.delay(4000)
            pressed = false
        }
    }
    val enabled = enabledIn && !pressed
    val onApprove = { o: String? -> if (!pressed) { pressed = true; buzz(); approve(o) } }
    val onDeny = { if (!pressed) { pressed = true; buzz(); deny() } }
    val onAnswer = { s: String -> if (!pressed) { pressed = true; buzz(); answer(s) } }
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
                        HoldButton(if (req.plan) "Hold to approve plan" else "Hold to approve", enabled, { onApprove(null) }, Modifier.weight(1.4f), key = req.id)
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
                    PlainField(text, { text = it }, Modifier.weight(1f), placeholder = "Or type an answer", singleLine = false, maxLines = 4, enabled = enabled)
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

@Composable
fun rememberBuzz(): () -> Unit {
    val haptic = LocalHapticFeedback.current
    return { haptic.performHapticFeedback(HapticFeedbackType.LongPress) }
}

fun Modifier.card(border: Color = DC.line, width: Int = 1): Modifier =
    this.clip(RoundedCornerShape(14.dp)).background(DC.card).border(width.dp, border, RoundedCornerShape(14.dp))

/** A small inline button (Retry, Continue, Edit, Remove): outlined, or filled accent when [primary]. */
@Composable
fun MiniButton(label: String, enabled: Boolean = true, primary: Boolean = false, color: Color? = null, onClick: () -> Unit) {
    val shape = RoundedCornerShape(8.dp)
    val bg = if (primary) DC.accent else DC.card
    val fg = when { !enabled -> DC.faint; primary -> DC.onAccent; else -> color ?: DC.text }
    Text(
        label, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = fg,
        modifier = Modifier.clip(shape).background(bg).border(1.dp, if (primary) DC.accent else DC.line, shape)
            .clickable(enabled = enabled, onClick = onClick).padding(horizontal = 12.dp, vertical = 5.dp),
    )
}

/**
 * The app's text field: no outline box, a hairline under it that turns accent while it has focus, 15sp text and
 * about 40dp tall when it is one line. A small label sits above it when [label] is given, and a search field gets
 * a leading [icon] and a clear button ([clearable]).
 */
@Composable
fun PlainField(
    value: String, onChange: (String) -> Unit, modifier: Modifier = Modifier,
    placeholder: String = "", label: String? = null, singleLine: Boolean = true,
    minLines: Int = 1, maxLines: Int = if (singleLine) 1 else 8,
    icon: androidx.compose.ui.graphics.vector.ImageVector? = null, clearable: Boolean = false,
    keyboardOptions: androidx.compose.foundation.text.KeyboardOptions =
        // Prose fields start sentences with a capital; one-line fields (search, names, URLs, paths) are left alone.
        if (singleLine) androidx.compose.foundation.text.KeyboardOptions.Default
        else androidx.compose.foundation.text.KeyboardOptions(capitalization = androidx.compose.ui.text.input.KeyboardCapitalization.Sentences),
    supporting: String? = null, enabled: Boolean = true,
    focusRequester: androidx.compose.ui.focus.FocusRequester? = null,
) {
    var focused by remember { mutableStateOf(false) }
    Column(modifier) {
        if (label != null) Text(label.uppercase(), fontSize = 11.sp, fontWeight = FontWeight.Bold, color = DC.faint)
        Row(Modifier.padding(vertical = 8.dp), verticalAlignment = if (singleLine) Alignment.CenterVertically else Alignment.Top) {
            if (icon != null) {
                androidx.compose.material3.Icon(icon, null, tint = DC.faint, modifier = Modifier.size(18.dp))
                androidx.compose.foundation.layout.Spacer(Modifier.size(8.dp, 1.dp))
            }
            androidx.compose.foundation.text.BasicTextField(
                value, onChange,
                Modifier.weight(1f)
                    .onFocusChanged { focused = it.isFocused }
                    .let { m -> if (focusRequester != null) m.focusRequester(focusRequester) else m },
                enabled = enabled, singleLine = singleLine, minLines = minLines, maxLines = maxLines,
                textStyle = androidx.compose.ui.text.TextStyle(fontSize = 15.sp, color = if (enabled) DC.text else DC.faint),
                cursorBrush = androidx.compose.ui.graphics.SolidColor(DC.accent), keyboardOptions = keyboardOptions,
                decorationBox = { inner -> Box { if (value.isEmpty() && placeholder.isNotEmpty()) Text(placeholder, fontSize = 15.sp, color = DC.faint); inner() } },
            )
            if (clearable && value.isNotEmpty()) androidx.compose.material3.Icon(
                androidx.compose.material.icons.Icons.Default.Close, "Clear", tint = DC.faint,
                modifier = Modifier.size(18.dp).clickable { onChange("") },
            )
        }
        Box(Modifier.fillMaxWidth().height(if (focused) 2.dp else 1.dp).background(if (focused) DC.accent else DC.line))
        if (supporting != null) Text(supporting, fontSize = 11.sp, color = DC.muted, modifier = Modifier.padding(top = 3.dp))
    }
}
