package dev.meain.dashy

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/** Agent widgets (`widget_set` / `widget_patch` on the Mac): the shapes from `RemoteJSON.widget`. */

/** The Overview card's widget line: the first callout, else "<pinned title>: <summary>" with its progress. */
@Serializable
data class WidgetLine(val text: String = "", val tone: String? = null, val callout: Boolean = false, val progress: Double? = null)

@Serializable
data class WidgetItem(
    val text: String = "",
    val done: Boolean? = null,
    val url: String? = null,
    val note: String? = null,
    /** The agent's own word (steps). */
    val state: String? = null,
    /** done, running, todo, failed or held when the Mac knows the word. */
    val status: String? = null,
    val value: String? = null,
    val tone: String? = null,
)

@Serializable
data class WidgetButton(
    val label: String = "",
    val confirm: Boolean = false,
    val primary: Boolean = false,
    val action: String? = null,
    val open: String? = null,
    val copy: String? = null,
)

@Serializable
data class WidgetBlock(
    val type: String = "",
    val index: Int = 0,
    val id: String? = null,
    val text: String? = null,
    val label: String? = null,
    val value: String? = null,
    val detail: String? = null,
    val tone: String? = null,
    val path: String? = null,
    val since: String? = null,
    val fraction: Double? = null,
    val trend: List<Double> = emptyList(),
    val columns: List<String> = emptyList(),
    val rows: List<List<String>> = emptyList(),
    val lines: List<String> = emptyList(),
    val max: Int? = null,
    val notify: Boolean = false,
    val items: List<WidgetItem> = emptyList(),
    val buttons: List<WidgetButton> = emptyList(),
)

@Serializable data class WidgetSummaryText(val text: String = "", val tone: String? = null)

@Serializable
data class AgentWidget(
    val id: String = "",
    val title: String? = null,
    val pinned: Boolean = false,
    /** The Mac's open or collapsed state. */
    val open: Boolean = true,
    val updated: String = "",
    val expires: String? = null,
    val summary: WidgetSummaryText? = null,
    val blocks: List<WidgetBlock> = emptyList(),
)

@Serializable data class WidgetList(val widgets: List<AgentWidget> = emptyList())

@Serializable data class WidgetsEvent(@Serializable(LString::class) val agent: String = "", val widgets: List<AgentWidget> = emptyList())

/** The Mac sends them pinned first then newest first; keep that, but never let a pinned one sink. */
fun orderedWidgets(list: List<AgentWidget>): List<AgentWidget> = list.sortedBy { if (it.pinned) 0 else 1 }

/** The lines a log block shows: the last [WidgetBlock.max] when it is set. */
fun logTail(b: WidgetBlock): List<String> = b.max?.takeIf { it > 0 }?.let { b.lines.takeLast(it) } ?: b.lines

private val TASK_LINE = Regex("""^\s*[-*+]\s+\[([ xX])]\s?(.*)$""")

/** A markdown "- [ ]" / "- [x]" line: its text and whether it is ticked; null for any other line. */
fun markdownTask(line: String): Pair<String, Boolean>? =
    TASK_LINE.matchEntire(line)?.let { m -> m.groupValues[2] to (m.groupValues[1] != " ") }

/** [list] with one row ticked or unticked, as the Mac will show it: a checklist item or a markdown "- [ ]" line. Anything else is unchanged. */
fun tickedWidgets(list: List<AgentWidget>, widget: String, block: Int, index: Int, on: Boolean): List<AgentWidget> =
    list.map { w ->
        if (w.id != widget) return@map w
        w.copy(blocks = w.blocks.mapIndexed { bi, b ->
            if (bi != block && b.index != block) return@mapIndexed b
            when (b.type) {
                "checklist" -> b.copy(items = b.items.mapIndexed { i, it -> if (i == index) it.copy(done = on) else it })
                "markdown" -> b.copy(text = b.text?.split("\n")?.mapIndexed { i, l ->
                    if (i == index && markdownTask(l) != null) l.replaceFirst(Regex("\\[[ xX]]"), if (on) "[x]" else "[ ]") else l
                }?.joinToString("\n"))
                else -> b
            }
        })
    }

/** Columns for a table in [availableDp]: each at least [minDp] wide, stretched to fill; scrolls only when [minDp] * n overflows. */
fun tableColumnDp(n: Int, availableDp: Float, minDp: Float = 110f): Float =
    if (n <= 0) minDp else maxOf(minDp, availableDp / n)

/** A markdown block split into runs of plain text and tickable lines (with their 0-based line number). */
sealed interface MdPart {
    data class Text(val text: String) : MdPart
    data class Task(val line: Int, val text: String, val done: Boolean) : MdPart
}

fun markdownParts(text: String): List<MdPart> {
    val out = mutableListOf<MdPart>()
    val buf = mutableListOf<String>()
    fun flush() { if (buf.any { it.isNotBlank() }) out += MdPart.Text(buf.joinToString("\n")); buf.clear() }
    text.split("\n").forEachIndexed { i, l ->
        val t = markdownTask(l)
        if (t == null) buf += l else { flush(); out += MdPart.Task(i, t.first, t.second) }
    }
    flush()
    return out
}

fun widgetCheckArgs(agent: String, widget: String, block: Int, index: Int, on: Boolean): JsonObject = buildJsonObject {
    put("agent", agent)
    put("widget", widget)
    put("block", block)
    put("index", index)
    put("on", on)
}

/** What a widget button does on the phone. */
sealed interface ButtonRoute {
    /** `send {agent, text}`. */
    data class Send(val text: String) : ButtonRoute
    /** Open an http(s) link in the phone's browser. */
    data class Open(val url: String) : ButtonRoute
    data class Copy(val text: String) : ButtonRoute
    /** Nothing the phone can do (an empty button or a link that isn't http(s)). */
    data object None : ButtonRoute
}

fun buttonRoute(b: WidgetButton): ButtonRoute = when {
    !b.action.isNullOrBlank() -> ButtonRoute.Send(b.action)
    !b.open.isNullOrBlank() -> b.open.trim().let { u ->
        if (u.startsWith("https://", true) || u.startsWith("http://", true)) ButtonRoute.Open(u) else ButtonRoute.None
    }
    b.copy != null -> ButtonRoute.Copy(b.copy)
    else -> ButtonRoute.None
}

/** A press: [ButtonRoute] at once, or ask first when the button says `confirm`. */
fun pressButton(b: WidgetButton, ask: (WidgetButton) -> Unit, run: (ButtonRoute) -> Unit) {
    val r = buttonRoute(b)
    if (r == ButtonRoute.None) return
    if (b.confirm) ask(b) else run(r)
}

fun widgetChipLabel(n: Int): String = "Widgets $n"

suspend fun RemoteClient.widgets(agent: String): List<AgentWidget> =
    call("widgets", buildJsonObject { put("agent", agent) }).decode<WidgetList>().widgets

suspend fun RemoteClient.checkWidget(agent: String, widget: String, block: Int, index: Int, on: Boolean): List<AgentWidget> =
    call("widget.check", widgetCheckArgs(agent, widget, block, index, on)).decode<WidgetList>().widgets
