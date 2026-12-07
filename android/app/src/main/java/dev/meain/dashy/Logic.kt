package dev.meain.dashy

import java.net.URI
import java.time.Duration
import java.time.Instant
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

/** Pure helpers: no Android types, so they are unit tested directly. */

// Slash commands and quick replies

fun commandName(c: SlashCommand) = c.name.trimStart('/')

/** Commands to offer while the composer holds just "/xyz" (no space yet): prefix matches first, then substring. */
fun slashMatches(text: String, commands: List<SlashCommand>, limit: Int = 6): List<SlashCommand> {
    if (!text.startsWith("/") || text.any { it.isWhitespace() }) return emptyList()
    val q = text.drop(1).lowercase()
    val (pre, rest) = commands.filter { commandName(it).lowercase().contains(q) }
        .partition { commandName(it).lowercase().startsWith(q) }
    return (pre + rest).distinctBy { commandName(it) }.take(limit)
}

/** The agent's commands plus Dashy's own `/btw` (a side question), which the agent doesn't list. */
fun withBtw(commands: List<SlashCommand>): List<SlashCommand> =
    if (commands.any { commandName(it) == "btw" }) commands else commands + SlashCommand("btw", "ask a side question, read-only")

/** The question after `/btw` ("" for a bare `/btw`, which only opens the card), or null when [text] isn't a /btw message. */
fun btwQuestion(text: String): String? {
    val t = text.trim()
    if (t == "/btw") return ""
    if (!t.startsWith("/btw") || !t[4].isWhitespace()) return null
    return t.drop(4).trim()
}

/** A side chat holds this many questions on the Mac; past it a follow-up starts a new chat. */
const val BTW_MAX_TURNS = 12

/** Whether the next /btw question continues [chat] (it is open, idle and has room) rather than starting a new chat. */
fun btwContinues(chat: BtwChat?) = chat != null && !chat.answering && chat.turns.size < BTW_MAX_TURNS

/** A tool row of a side answer: "Read net/client.go", with a marker when it failed. */
fun btwToolLine(t: BtwTool): String {
    val s = if (t.subject.isBlank() || t.title.contains(t.subject)) t.title else "${t.title} ${t.subject}"
    return if (t.failed) "$s (failed)" else s
}

data class Chip(val label: String, val prompt: String)

/** The agent's own suggestions first, then the Mac's chips that fit the state ("while working" or "when finished or idle"). */
fun quickChips(suggested: List<String>, quick: List<QuickReply>, working: Boolean): List<Chip> {
    val want = if (working) "while working" else "when finished or idle"
    val all = suggested.filter { it.isNotBlank() }.map { Chip(it, it) } +
        quick.filter { it.`when` == want && it.prompt.isNotBlank() }.map { Chip(it.label.ifBlank { it.prompt }, it.prompt) }
    return all.distinctBy { it.prompt }
}

// Home

fun matchesQuery(a: AgentCard, q: String): Boolean {
    val s = q.trim()
    if (s.isEmpty()) return true
    return listOf(a.title, a.project, a.lastMessage.orEmpty()).any { it.contains(s, ignoreCase = true) }
}

/** need, work, done, planned or idle: the section an agent sits in when sorted "Needs you first". */
fun agentBucket(a: AgentCard): String = when {
    a.state == "needs-you" || a.state == "error" -> "need"
    a.state in ACTIVE_STATES -> "work"
    a.state == "done" -> "done"
    a.state == "planned" -> "planned"
    else -> "idle"
}

enum class AgentSort(val label: String) {
    NEEDS("Needs you first"), RECENT("Recently updated"), PROJECT("Project"), COST("Cost");

    companion object {
        fun of(name: String?) = entries.firstOrNull { it.name == name } ?: NEEDS
    }
}

/** The state chip [state] (all, need, work, done, idle; idle includes planned), a project and a tag, all optional. */
fun filterAgents(all: List<AgentCard>, query: String, state: String = "all", project: String? = null, tag: String? = null): List<AgentCard> =
    all.filter { a ->
        matchesQuery(a, query) && (project == null || a.project == project) && (tag == null || a.tag == tag) &&
            when (state) {
                "all" -> true
                "idle" -> agentBucket(a) == "idle" || agentBucket(a) == "planned"
                else -> agentBucket(a) == state
            }
    }

private val SECTION_ORDER = listOf("need" to "Needs you", "work" to "Working", "done" to "Done", "planned" to "Planned", "idle" to "Idle")

/** The list in sections (a blank title means no header). Needs-you agents stay first within a project. */
fun sectionAgents(list: List<AgentCard>, sort: AgentSort): List<Pair<String, List<AgentCard>>> {
    val recent = compareByDescending<AgentCard> { parseIso(it.updated) ?: java.time.Instant.EPOCH }
    // Pinned agents come first in every sort, in a section of their own.
    val (pinned, rest) = list.partition { it.pinned }
    val top = if (pinned.isEmpty()) emptyList() else listOf(PINNED_SECTION to pinned.sortedWith(recent))
    return top + sectionUnpinned(rest, sort, recent)
}

/** What the snooze sheet offers: the label and the `until` the Mac reads. */
val SNOOZE_CHOICES = listOf(
    "Its next message" to "message", "Until it's done" to "done", "1 hour" to "1h", "3 hours" to "3h",
    "Tomorrow 9:00" to "tomorrow", "Monday 9:00" to "monday",
)

/** Awake agents for the sections, and the snoozed ones for the Later row (soonest to wake first, then the rest by recency). */
fun splitLater(list: List<AgentCard>): Pair<List<AgentCard>, List<AgentCard>> {
    val (later, now) = list.partition { it.snoozed != null }
    val far = java.time.Instant.MAX
    return now to later.sortedWith(compareBy<AgentCard> { parseIso(it.snoozed?.until) ?: far }.thenByDescending { parseIso(it.updated) ?: java.time.Instant.EPOCH })
}

/** "until 09:00" style text for a Later row. */
fun snoozeLabel(s: Snoozed, zone: java.time.ZoneId = java.time.ZoneId.systemDefault(), now: java.time.Instant = java.time.Instant.now()): String {
    val at = parseIso(s.until) ?: return if (s.kind == "done") "until it's done" else "until its next message"
    val t = at.atZone(zone)
    val day = if (t.toLocalDate() == now.atZone(zone).toLocalDate()) "" else t.dayOfWeek.getDisplayName(java.time.format.TextStyle.SHORT, java.util.Locale.ENGLISH) + " "
    return "until $day%02d:%02d".format(t.hour, t.minute)
}

/** An edited queued message goes back in front of whatever is already drafted, as on the Mac. */
fun draftWithBack(existing: String, back: String): String = if (existing.isBlank()) back else back + "\n\n" + existing

/** A "Summarize from before ..." is offered when the largest item holds this share of the window. */
const val SUMMARIZE_SHARE = 0.08

/** The Mac's suggestion, only when the item it names holds 8% or more of the window. */
fun summarizeOffer(b: ContextBreakdown): BreakdownSuggestion? {
    val s = b.suggestion ?: return null
    val top = b.rows.mapNotNull { it.top }.firstOrNull { it.label == s.label } ?: return null
    return if (b.size > 0 && top.tokens.toDouble() / b.size >= SUMMARIZE_SHARE) s else null
}

/** 152_300 -> "152K", 1_240_000 -> "1.2M", as on the Mac. */
fun tokensLabel(n: Int): String = when {
    n >= 1_000_000 -> "%.1fM".format(Locale.ENGLISH, n / 1_000_000.0)
    n >= 1000 -> "${Math.round(n / 1000.0)}K"
    else -> "$n"
}

/** A row's share of the window, as a 0..1 fraction (zero when the size is unknown). */
fun windowShare(tokens: Int, size: Int): Double = if (size > 0) (tokens.toDouble() / size).coerceIn(0.0, 1.0) else 0.0

/** What the card's compaction chip says now, or null when it is hidden. The countdown shows in the last 10 minutes only. */
fun compactionChipText(c: CompactionChip?, now: Instant = Instant.now()): String? = when (c?.kind) {
    "compacting" -> "compacting…"
    "undo" -> "compacted"
    "redo" -> "restored"
    "soon" -> parseIso(c.at)?.let { at ->
        val left = Duration.between(now, at).seconds
        if (left in 0..600) "compacts in ${maxOf(1, Math.ceil(left / 60.0).toInt())}m" else null
    }
    else -> null
}

const val PINNED_SECTION = "📌 Pinned"

private fun sectionUnpinned(list: List<AgentCard>, sort: AgentSort, recent: Comparator<AgentCard>): List<Pair<String, List<AgentCard>>> {
    return when (sort) {
        AgentSort.NEEDS -> SECTION_ORDER.mapNotNull { (k, title) -> list.filter { agentBucket(it) == k }.takeIf { it.isNotEmpty() }?.let { title to it } }
        AgentSort.RECENT -> listOf("" to list.sortedWith(recent)).filter { it.second.isNotEmpty() }
        AgentSort.COST -> listOf("" to list.sortedWith(compareByDescending<AgentCard> { it.cost }.then(recent))).filter { it.second.isNotEmpty() }
        AgentSort.PROJECT -> list.groupBy { it.project.ifBlank { "No project" } }.toSortedMap(String.CASE_INSENSITIVE_ORDER)
            .map { (p, l) -> p to l.sortedWith(compareBy<AgentCard> { if (agentBucket(it) == "need") 0 else 1 }.then(recent)) }
    }
}

/** Home shows the agent list and the thread side by side from this width (a tablet, landscape, an open foldable). */
const val TWO_PANE_DP = 600

fun twoPane(widthDp: Int) = widthDp >= TWO_PANE_DP

fun formatCost(c: Double) = if (c <= 0) "" else String.format(Locale.US, "$%.2f", c)

fun linkLabel(l: LinkItem): String =
    l.title?.takeIf { it.isNotBlank() } ?: runCatching { URI(l.url).host }.getOrNull()?.takeIf { it.isNotBlank() } ?: l.url

// Time

fun parseIso(iso: String?): Instant? {
    if (iso.isNullOrBlank()) return null
    return runCatching { Instant.parse(iso) }.getOrNull() ?: runCatching { OffsetDateTime.parse(iso).toInstant() }.getOrNull()
}

private fun span(s: Long) = when {
    s < 60 -> "<1m"
    s < 3600 -> "${s / 60}m"
    s < 86400 -> "${s / 3600}h"
    else -> "${s / 86400}d"
}

fun relFuture(iso: String?, now: Instant = Instant.now()): String? {
    val t = parseIso(iso) ?: return null
    val s = Duration.between(now, t).seconds
    return if (s <= 0) "now" else "in " + span(s)
}

fun relPast(iso: String?, now: Instant = Instant.now()): String? {
    val t = parseIso(iso) ?: return null
    val s = Duration.between(t, now).seconds
    return if (s < 45) "just now" else span(s) + " ago"
}

/** "in 3h · Wed 09:00", or "-" when nothing is scheduled. */
fun nextRunText(iso: String?, now: Instant = Instant.now(), zone: ZoneId = ZoneId.systemDefault()): String {
    val t = parseIso(iso) ?: return "-"
    val abs = DateTimeFormatter.ofPattern("EEE HH:mm", Locale.US).withZone(zone).format(t)
    return "${relFuture(iso, now)} · $abs"
}

fun lastRunText(result: String?, lastRun: String?, now: Instant = Instant.now()): String {
    val r = result?.takeIf { it.isNotBlank() }
    val whenText = relPast(lastRun, now)
    return when {
        r == null && whenText == null -> "never run"
        r == null -> "ran $whenText"
        whenText == null -> r
        else -> "$r · $whenText"
    }
}

private fun plural(n: Long, unit: String) = if (n == 1L) "Every $unit" else "Every $n ${unit}s"

private val DAYS = listOf("Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday")

/** Schedule spec in words: "every 30m", "daily 09:00", "weekdays 09:00" or a five-field cron; unknown specs are returned as typed. */
fun specWords(spec: String): String {
    val s = spec.trim().lowercase()
    val w = s.split(Regex("\\s+"))
    if (s.isEmpty()) return spec
    if (w[0] == "every" && w.size == 2) {
        val n = w[1].dropLast(1).toLongOrNull() ?: return spec
        return when (w[1].last()) {
            's' -> plural(n, "second")
            'm' -> plural(n, "minute")
            'h' -> plural(n, "hour")
            'd' -> plural(n, "day")
            else -> spec
        }
    }
    if (s == "hourly") return "Every hour"
    if ((w[0] == "daily" || w[0] == "weekdays") && w.size == 2) return (if (w[0] == "daily") "Daily at " else "Weekdays at ") + w[1]
    if (w.size != 5 || w[2] != "*" || w[3] != "*") return spec
    val (m, h, _, _, dow) = w
    val mi = m.toIntOrNull()
    val hi = h.toIntOrNull()
    return when {
        m == "*" && h == "*" && dow == "*" -> "Every minute"
        m.startsWith("*/") && h == "*" && dow == "*" -> m.drop(2).toLongOrNull()?.let { plural(it, "minute") } ?: spec
        mi != null && h == "*" && dow == "*" -> if (mi == 0) "Every hour" else "Every hour at :" + "%02d".format(mi)
        mi != null && hi != null -> {
            val time = "%02d:%02d".format(hi, mi)
            when {
                dow == "*" -> "Daily at $time"
                dow == "1-5" -> "Weekdays at $time"
                dow == "0,6" || dow == "6,0" -> "Weekends at $time"
                dow.toIntOrNull() in 0..7 -> "${DAYS[dow.toInt()]}s at $time"
                else -> spec
            }
        }
        else -> spec
    }
}

// Quiet hours

data class QuietHours(val enabled: Boolean = false, val startMin: Int = 22 * 60, val endMin: Int = 7 * 60) {
    /** [minuteOfDay] is 0..1439. The window may wrap past midnight. */
    fun isQuiet(minuteOfDay: Int): Boolean = when {
        !enabled || startMin == endMin -> false
        startMin < endMin -> minuteOfDay in startMin until endMin
        else -> minuteOfDay >= startMin || minuteOfDay < endMin
    }
}

fun formatMinutes(m: Int) = "%02d:%02d".format(m / 60, m % 60)

// App lock

/** Lock again after the app has been in the background for longer than [graceMs]. */
fun shouldLock(enabled: Boolean, backgroundedAt: Long?, now: Long, graceMs: Long = 30_000): Boolean =
    enabled && backgroundedAt != null && now - backgroundedAt > graceMs

/**
 * Whether a new activity instance starts locked. A fresh launch ([savedLocked] null) is locked; a restored one
 * (rotation, process death) keeps its saved state, but is always locked when the process is new
 * ([processUnlocked] false, i.e. nobody unlocked in this process).
 */
fun initialLocked(enabled: Boolean, savedLocked: Boolean?, processUnlocked: Boolean): Boolean = when {
    !enabled -> false
    savedLocked == null -> true
    else -> savedLocked || !processUnlocked
}

/**
 * True when traffic to [input] (an address as typed or stored) is not clearly on a trusted network: loopback,
 * Tailscale (100.64.0.0/10), private LAN ranges or *.local are fine, and https is encrypted. Blank input is not flagged.
 */
fun isUnencryptedExposed(input: String?): Boolean {
    val s = input?.trim().orEmpty()
    if (s.isEmpty()) return false
    if (s.startsWith("https://", ignoreCase = true)) return false
    val authority = s.substringAfter("://").substringBefore('/')
    val host = (if (authority.startsWith("[")) authority.substringAfter('[').substringBefore(']') else authority.substringBeforeLast(':', authority).let { if (authority.count { it == ':' } > 1) authority else it })
        .lowercase()
    if (host == "localhost" || host.endsWith(".local") || host == "::1") return false
    if (host.startsWith("fe80:") || host.startsWith("fc") && host.contains(':') || host.startsWith("fd") && host.contains(':')) return false
    val p = host.split('.').map { it.toIntOrNull() ?: return true }
    if (p.size != 4 || p.any { it !in 0..255 }) return true
    return !(p[0] == 127 || p[0] == 10 || (p[0] == 100 && p[1] in 64..127) || (p[0] == 172 && p[1] in 16..31) ||
        (p[0] == 192 && p[1] == 168) || (p[0] == 169 && p[1] == 254))
}

const val UNENCRYPTED_WARNING = "Not encrypted: token and traffic can be read on this network"

/** Shared streams are only trusted as content:// URIs; file:// would let another app point us at our own files. */
fun isContentUri(scheme: String?) = scheme.equals("content", ignoreCase = true)

// Alerts

enum class AlertKind { NEEDS_YOU, DONE }

data class Alert(
    val key: String, val agentId: String, val kind: AlertKind, val title: String, val text: String,
    /** The request a needs-you alert is about, for its actions and expanded text. */
    val request: Request? = null,
)

/** What a notification offers besides opening the app. */
enum class NotifAction { APPROVE, DENY, REPLY, ARCHIVE }

/**
 * Permission alerts get Approve and Deny, finished agents Reply and Archive. Plans and questions only open the
 * app, and a risky command gets Deny alone: in the app it needs press-and-hold, which a notification can't do.
 */
fun notificationActions(a: Alert): List<NotifAction> = when (a.kind) {
    AlertKind.DONE -> listOf(NotifAction.REPLY, NotifAction.ARCHIVE)
    AlertKind.NEEDS_YOU -> {
        val r = a.request
        when {
            r == null || r.kind != "permission" || r.plan -> emptyList()
            isRisky(r.command ?: r.summary) -> listOf(NotifAction.DENY)
            else -> listOf(NotifAction.APPROVE, NotifAction.DENY)
        }
    }
}

/** The remote command a notification action runs, and its arguments. Approve sends no option: the Mac picks allow-once. */
fun notificationCommand(action: NotifAction, agent: String, request: String?, text: String?): Pair<String, Map<String, String>>? = when (action) {
    NotifAction.APPROVE -> request?.let { "approve" to mapOf("agent" to agent, "request" to it) }
    NotifAction.DENY -> request?.let { "deny" to mapOf("agent" to agent, "request" to it) }
    NotifAction.REPLY -> text?.trim()?.takeIf { it.isNotEmpty() }?.let { "send" to mapOf("agent" to agent, "text" to it) }
    NotifAction.ARCHIVE -> "archive" to mapOf("agent" to agent)
}

/** The expanded notification text: the summary and the full command, so nothing is approved unseen. */
fun requestDetail(r: Request?): String? {
    if (r == null || r.kind != "permission" || r.plan) return null
    return listOfNotNull(r.summary.trim().ifBlank { null }, r.command?.trim()?.ifBlank { null }?.let { "$ $it" }, r.detail?.trim()?.ifBlank { null }?.takeIf { it != r.command?.trim() })
        .joinToString("\n").ifBlank { null }
}

data class AlertUpdate(val alerts: List<Alert>, val cleared: List<String>)

/** The notification body: the summary for a plan or question, never a command. */
fun requestBody(r: Request?): String = when {
    r == null -> "Waiting for you"
    r.plan || r.kind == "question" -> r.summary.trim().take(140).ifBlank { if (r.plan) "Plan approval" else "Has a question" }
    r.kind == "permission" -> "Wants permission"
    else -> "Needs you"
}

/**
 * Turns successive agent lists into alerts. Each alert has a key (agent id plus request id) that is only
 * emitted once while it stays live; keys that disappear are returned in `cleared`. The first list only
 * sets the baseline, so reconnecting to an old queue does not buzz.
 */
class AlertTracker {
    private val prev = HashMap<String, String>()
    private val live = LinkedHashSet<String>()
    private var primed = false

    fun reset() {
        prev.clear(); live.clear(); primed = false
    }

    fun update(agents: List<AgentCard>): AlertUpdate {
        val alerts = mutableListOf<Alert>()
        val current = LinkedHashSet<String>()
        for (a in agents) {
            val title = a.title.ifBlank { "Agent" }
            if (a.state == "needs-you") {
                val reqs: List<Request?> = a.pendingRequests.ifEmpty { listOf(null) }
                for (r in reqs) {
                    val key = "${a.id}:${r?.id ?: "needs"}"
                    current += key
                    if (live.add(key) && primed) alerts += Alert(key, a.id, AlertKind.NEEDS_YOU, "$title needs you", requestBody(r), r)
                }
            } else if (a.state == "done") {
                val key = "${a.id}:done"
                current += key
                if (live.add(key) && primed && prev[a.id] in ACTIVE_STATES) alerts += Alert(key, a.id, AlertKind.DONE, "$title is done", a.lastMessage?.lines()?.firstOrNull { it.isNotBlank() }?.trim()?.take(140) ?: "Finished")
            }
        }
        val cleared = live.filter { it !in current }
        live.removeAll(cleared.toSet())
        prev.clear()
        agents.forEach { prev[it.id] = it.state }
        primed = true
        return AlertUpdate(alerts, cleared)
    }
}

/** "28 Oct 2026" in [zone], or "" when the date does not parse. */
fun shortDate(iso: String?, zone: ZoneId = ZoneId.systemDefault()): String =
    parseIso(iso)?.let { DateTimeFormatter.ofPattern("d MMM yyyy", Locale.US).withZone(zone).format(it) }.orEmpty()

/**
 * The divider under a finished turn, worded like the Mac's: "Turn 3 done · 14:32". [stop] is the raw stop reason the
 * Mac sends ("end_turn", "cancelled", ...); an unknown or blank one falls back to "Turn N".
 */
fun turnEndLabel(stop: String, turn: Int, iso: String?, zone: ZoneId = ZoneId.systemDefault()): String {
    val base = when (stop) {
        "end_turn" -> "Turn $turn done"
        "cancelled" -> "Cancelled"
        "max_tokens" -> "Stopped: max tokens"
        "max_turn_requests" -> "Stopped: too many requests"
        "refusal" -> "Refused"
        else -> "Turn $turn"
    }
    val at = parseIso(iso)?.let { DateTimeFormatter.ofPattern("HH:mm", Locale.US).withZone(zone).format(it) }
    return if (at == null) base else "$base · $at"
}

// Thread tool runs

// An inline widget is a result, never folded into a run (as on the Mac).
private fun isRunEntry(e: Entry) = (e.kind == "tool" && e.tool?.widget == null) || e.kind == "thought"

/**
 * Index ranges of tool runs to fold: consecutive tool and thought entries with at least two tool calls that
 * something else follows (an agent message, the next turn). The run at the very end stays open, since the agent
 * may still be working through it.
 */
fun foldedRuns(entries: List<Entry>): List<IntRange> {
    val out = mutableListOf<IntRange>()
    var i = 0
    while (i < entries.size) {
        if (!isRunEntry(entries[i])) { i++; continue }
        var j = i
        while (j < entries.size && isRunEntry(entries[j])) j++
        if (j < entries.size && (i until j).count { entries[it].kind == "tool" && entries[it].tool != null } >= 2) out += i until j
        i = j
    }
    return out
}

/** The text of a folded run's row, and how many of its calls failed (shown in red after it). */
data class FoldSummary(val text: String, val failed: Int)

fun foldSummary(tools: List<Tool>): FoldSummary {
    fun bucket(t: Tool) = if (t.subagent != null) "other" else if (t.kind in setOf("edit", "execute", "read", "search", "fetch", "delete")) t.kind else "other"
    val names = mapOf(
        "edit" to ("edit" to "edits"), "execute" to ("command" to "commands"), "read" to ("read" to "reads"),
        "search" to ("search" to "searches"), "fetch" to ("fetch" to "fetches"), "delete" to ("delete" to "deletes"), "other" to ("other" to "other"),
    )
    val counts = tools.groupingBy(::bucket).eachCount()
    val parts = names.keys.mapNotNull { k -> counts[k]?.let { n -> "$n " + names.getValue(k).let { (one, many) -> if (n == 1) one else many } } }
    val head = if (tools.size == 1) "1 tool call" else "${tools.size} tool calls"
    return FoldSummary((listOf(head) + parts).joinToString(" · "), tools.count { it.status == "failed" })
}

/** A summary entry collapsed to its first [lines] lines (cut, then "…"), and whether there was more. Like the Mac's. */
fun summaryPreview(text: String, lines: Int = 8): Pair<String, Boolean> {
    val all = text.split("\n")
    return if (all.size > lines) (all.take(lines).joinToString("\n") + "\n…") to true else text to false
}

/** The short bold name before a tool's argument, or "" when the title says it all (MCP tools, subagents, todo lists). */
fun toolName(t: Tool): String = when {
    t.subagent != null -> ""
    else -> when (t.kind) {
        "read" -> "Read"; "edit" -> "Edit"; "execute" -> "Bash"; "search" -> "Search"
        "fetch" -> "Fetch"; "delete" -> "Delete"; else -> ""
    }
}

/** What the tool acted on: a file name, a command's description (or its first line), or the title without a repeated name. */
fun toolArg(t: Tool): String {
    val name = toolName(t)
    val title = t.title.trim().let { if (name.isNotEmpty() && it.startsWith("$name ", ignoreCase = true)) it.substring(name.length + 1).trim() else it }
    return when (t.kind) {
        "execute" -> t.description?.takeIf { it.isNotBlank() } ?: t.command?.lineSequence()?.firstOrNull { it.isNotBlank() }?.trim() ?: title
        "read", "edit" -> t.paths.firstOrNull()?.substringAfterLast('/')?.takeIf { it.isNotBlank() } ?: title
        else -> title.ifBlank { t.kind }
    }
}

/** The muted second line: the command under its description, or the end of the folder a file is in. */
fun toolDetail(t: Tool): String? = when (t.kind) {
    "execute" -> t.command?.lineSequence()?.firstOrNull { it.isNotBlank() }?.trim()?.takeIf { it != toolArg(t) }
    "read", "edit" -> t.paths.firstOrNull()?.takeIf { '/' in it }?.substringBeforeLast('/')?.let { if (it.length > 40) "…" + it.takeLast(39) else it }
    else -> null
}

/** The count line over content-search results: "2 files · 3 matches", or the cap notice when the Mac cut the list short. */
fun searchSummary(r: FsSearch): String {
    if (r.hits.isEmpty()) return "No matches."
    val files = if (r.files == 1) "1 file" else "${r.files} files"
    val n = r.hits.size
    return if (r.truncated) "$files · first $n matches, narrow the search" else "$files · $n ${if (n == 1) "match" else "matches"}"
}

/** The matched spans of a hit's text as clamped, ordered [start, end) pairs; malformed ranges are dropped. */
fun hitRanges(h: SearchHit): List<IntRange> =
    h.ranges.mapNotNull { r ->
        val s = r.getOrNull(0) ?: return@mapNotNull null
        val e = minOf(r.getOrNull(1) ?: return@mapNotNull null, h.text.length)
        if (s in 0 until e) s until e else null
    }.sortedBy { it.first }

/** Leading indentation is cut so a hit is readable on a narrow screen; ranges shift with the text. */
fun trimHit(h: SearchHit): SearchHit {
    val cut = h.text.length - h.text.trimStart().length
    if (cut == 0) return h
    return h.copy(text = h.text.substring(cut), ranges = h.ranges.mapNotNull { r ->
        val s = r.getOrNull(0) ?: return@mapNotNull null
        val e = r.getOrNull(1) ?: return@mapNotNull null
        if (e <= cut) null else listOf(maxOf(s - cut, 0), e - cut)
    })
}

/** Hits grouped by file, in the order the files first appear. */
fun groupHits(hits: List<SearchHit>): List<Pair<String, List<SearchHit>>> =
    hits.groupBy { it.path }.toList()

/** The command in a prompt that starts with `!`; null for anything else, including `\\!` (a literal bang) and a bare `!`. */
fun shellCommand(text: String): String? {
    if (!text.startsWith("!")) return null
    return text.drop(1).trim().ifEmpty { null }
}

/** The composer is in shell mode while the text starts with `!` (a `\\!` message is plain text). */
fun isShellText(text: String) = text.startsWith("!")

/** The header of a shell card: "! make test · exit 0 · 12s", "timed out" in place of the exit code when it did. */
fun shellSummary(s: ShellInfo): String {
    val secs = if (s.seconds < 10) "%.1fs".format(java.util.Locale.US, s.seconds) else "${s.seconds.toInt()}s"
    val status = if (s.timedOut) "timed out" else "exit ${s.exitCode}"
    return "! ${s.command} · $status · $secs"
}

const val SHELL_OFF_HINT = "Shell commands are off for this phone. Turn them on for it in Settings → Remote on the Mac."
