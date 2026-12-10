package dev.meain.dashy

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/** Managing agents, starting them with options, and the schedule editor. */

@Serializable data class ValueName(@Serializable(LString::class) val value: String = "", val name: String = "")

@Serializable
data class OptionDefaults(val mode: String = "", val model: String = "", val effort: String = "", val isolation: String = "")

@Serializable data class ProviderRef(val id: String = "", val name: String = "")

@Serializable
data class StartOptions(
    /** The agent these lists are for, and every agent that is on (empty while only Claude is). */
    val provider: String = "",
    val providers: List<ProviderRef> = emptyList(),
    /** Models starred on the Mac and the ones last picked, for a long model list's search page. */
    val starred: List<String> = emptyList(),
    val recent: List<String> = emptyList(),
    val modes: List<ValueName> = emptyList(),
    val models: List<ValueName> = emptyList(),
    val efforts: List<ValueName> = emptyList(),
    val isolations: List<ValueName> = emptyList(),
    val defaults: OptionDefaults = OptionDefaults(),
)

@Serializable data class PastChat(val sessionId: String = "", val title: String = "", val updated: String = "")

@Serializable data class PastChatList(val chats: List<PastChat> = emptyList())

@Serializable data class TextResult(val text: String = "")

@Serializable
data class ScheduleRun(
    @Serializable(LString::class) val id: String = "",
    val title: String = "",
    val state: String = "",
    val started: String = "",
    val cost: Double = 0.0,
    val archived: Boolean = false,
)

/** Everything `start` can take; null or blank fields are left out so the Mac applies its defaults. */
data class StartParams(
    val project: String,
    val prompt: String,
    val plan: Boolean = false,
    val planOnly: Boolean = false,
    val isolation: String? = null,
    val model: String? = null,
    val mode: String? = null,
    val effort: String? = null,
    val title: String? = null,
    val resume: String? = null,
    /** The agent to run on; null = the Mac's default. */
    val provider: String? = null,
)

fun startArgs(p: StartParams): JsonObject = buildJsonObject {
    put("project", p.project)
    put("prompt", p.prompt)
    if (p.plan) put("plan", true)
    if (p.planOnly) put("planOnly", true)
    p.isolation?.takeIf { it.isNotBlank() }?.let { put("isolation", it) }
    p.model?.takeIf { it.isNotBlank() }?.let { put("model", it) }
    p.mode?.takeIf { it.isNotBlank() }?.let { put("mode", it) }
    p.effort?.takeIf { it.isNotBlank() }?.let { put("effort", it) }
    p.title?.trim()?.takeIf { it.isNotEmpty() }?.let { put("title", it) }
    p.resume?.takeIf { it.isNotBlank() }?.let { put("resume", it) }
    p.provider?.takeIf { it.isNotBlank() }?.let { put("provider", it) }
}

suspend fun RemoteClient.startOptions(provider: String? = null): StartOptions =
    call("options", buildJsonObject { provider?.takeIf { it.isNotBlank() }?.let { put("provider", it) } }).decode()

@Serializable data class StarResult(val starred: List<String> = emptyList())

/** Star or unstar a model on the Mac (it toggles); returns the starred list. */
suspend fun RemoteClient.starModel(provider: String?, model: String): List<String> =
    call("model.star", buildJsonObject { provider?.takeIf { it.isNotBlank() }?.let { put("provider", it) }; put("model", model) }).decode<StarResult>().starred

suspend fun RemoteClient.pastChats(project: String, provider: String? = null): List<PastChat> =
    call("past-chats", buildJsonObject { put("project", project); provider?.takeIf { it.isNotBlank() }?.let { put("provider", it) } }).decode<PastChatList>().chats

suspend fun RemoteClient.startAgent(p: StartParams): AgentCard? = call("start", startArgs(p)).decode<AgentResult>().agent

suspend fun RemoteClient.begin(agent: String, mode: String? = null) {
    call("begin", buildJsonObject { put("agent", agent); mode?.let { put("mode", it) } })
}

suspend fun RemoteClient.rename(agent: String, title: String) {
    call("rename", buildJsonObject { put("agent", agent); put("title", title) })
}

suspend fun RemoteClient.tag(agent: String, tag: String) {
    call("tag", buildJsonObject { put("agent", agent); put("tag", tag) })
}

suspend fun RemoteClient.unarchive(id: String) {
    call("unarchive", buildJsonObject { put("id", id) })
}

suspend fun RemoteClient.deleteArchived(id: String) {
    call("delete", buildJsonObject { put("id", id) })
}

/** Returns the user text that was cut off the conversation. */
suspend fun RemoteClient.rewind(agent: String, entry: String): String =
    call("rewind", buildJsonObject { put("agent", agent); put("entry", entry) }, 60_000).decode<TextResult>().text

/** Rewinds and forks keep what was cut as a version. A fork leaves the current version running. */
suspend fun RemoteClient.forkVersion(agent: String, entry: String) {
    call("rewind", buildJsonObject { put("agent", agent); put("entry", entry); put("kind", "fork") }, 60_000)
}

/** One version of a card, in outline order. [activity] is set when it has a session running. */
@Serializable
data class VersionItem(
    val id: String = "",
    val label: String = "",
    val kind: String = "",
    val depth: Int = 0,
    val current: Boolean = false,
    val turns: Int? = null,
    val parent: String? = null,
    val gone: Boolean = false,
    val activity: String? = null,
    val detail: String? = null,
)

@Serializable data class VersionList(val versions: List<VersionItem> = emptyList())

suspend fun RemoteClient.versions(agent: String): List<VersionItem> =
    call("versions", buildJsonObject { put("agent", agent) }).decode<VersionList>().versions

/** Shows another version in the card. The one on screen keeps running if it is. */
suspend fun RemoteClient.switchVersion(agent: String, version: String): List<VersionItem> =
    call("switch", buildJsonObject { put("agent", agent); put("version", version) }, 60_000).decode<VersionList>().versions

/** A new version from the end of the current one. */
suspend fun RemoteClient.branch(agent: String): List<VersionItem> =
    call("branch", buildJsonObject { put("agent", agent) }, 60_000).decode<VersionList>().versions

/** Forks the conversation into a new card: up to [entry] when given, else all of it. */
suspend fun RemoteClient.forkCard(agent: String, entry: String? = null): AgentCard? =
    call("fork", buildJsonObject { put("agent", agent); entry?.takeIf { it.isNotBlank() }?.let { put("entry", it) } }, 60_000).decode<AgentResult>().agent

suspend fun RemoteClient.summarize(agent: String, entry: String) {
    call("summarize", buildJsonObject { put("agent", agent); put("entry", entry) }, 120_000)
}

// Schedules

/** What the editor holds. [isolation] is the schedule form: same, jj or git. */
data class ScheduleDraft(
    val name: String = "",
    val prompt: String = "",
    val `when`: String = "daily 09:00",
    val project: String = "",
    val isolation: String = "same",
    val model: String = "default",
    val mode: String = "default",
    val effort: String = "default",
    val catchUp: Boolean = false,
)

/** `start` uses the Isolation raw values, schedules use same, jj and git. */
fun scheduleIsolation(raw: String): String = when (raw) {
    "jjWorkspace", "jj" -> "jj"
    "gitWorktree", "git" -> "git"
    else -> "same"
}

fun draftOf(s: Schedule) = ScheduleDraft(
    name = s.name, prompt = s.prompt, `when` = s.spec, project = s.project, isolation = scheduleIsolation(s.isolation),
    model = s.model ?: "default", mode = s.mode ?: "default", effort = s.effort ?: "default", catchUp = s.catchUp,
)

fun scheduleAddArgs(d: ScheduleDraft): JsonObject = buildJsonObject {
    put("name", d.name.trim())
    put("prompt", d.prompt.trim())
    put("project", d.project)
    put("when", d.`when`.trim())
    put("isolation", scheduleIsolation(d.isolation))
    // For a new schedule an unset override is simply absent.
    d.model.takeIf { it.isNotBlank() && it != "default" }?.let { put("model", it) }
    d.mode.takeIf { it.isNotBlank() && it != "default" }?.let { put("mode", it) }
    d.effort.takeIf { it.isNotBlank() && it != "default" }?.let { put("effort", it) }
    put("catchUp", d.catchUp)
}

/** Edits address the schedule by its current name; `newName` only when it changed. "default" clears an override. */
fun scheduleEditArgs(originalName: String, d: ScheduleDraft, originalProject: String? = null): JsonObject = buildJsonObject {
    put("name", originalName)
    if (d.name.trim() != originalName) put("newName", d.name.trim())
    put("prompt", d.prompt.trim())
    // The Mac rejects projects that are not in its project list, so only send a changed one.
    if (d.project != originalProject) put("project", d.project)
    put("when", d.`when`.trim())
    put("isolation", scheduleIsolation(d.isolation))
    put("model", d.model.ifBlank { "default" })
    put("mode", d.mode.ifBlank { "default" })
    put("effort", d.effort.ifBlank { "default" })
    put("catchUp", d.catchUp)
}

/** Null when it can be saved, otherwise what is missing. */
fun scheduleProblem(d: ScheduleDraft): String? = when {
    d.name.isBlank() -> "Give it a name"
    d.prompt.isBlank() -> "Write a prompt"
    d.project.isBlank() -> "Pick a project"
    !validWhen(d.`when`) -> "Use hourly, daily 09:00, weekdays 09:00, every 30m or a five-field cron"
    else -> null
}

private val WHEN_TIME = Regex("""^(daily|weekdays)\s+([01]?\d|2[0-3]):[0-5]\d$""")
private val WHEN_EVERY = Regex("""^every\s+\d+\s*[smhd]$""")
private val CRON_FIELD = Regex("""^[\d*/,\-]+$""")

/** A loose client-side check of the spec forms; the Mac has the final say. */
fun validWhen(spec: String): Boolean {
    val s = spec.trim().lowercase()
    if (s == "hourly" || WHEN_TIME.matches(s) || WHEN_EVERY.matches(s)) return true
    val f = s.split(Regex("\\s+"))
    return f.size == 5 && f.all { CRON_FIELD.matches(it) }
}

val WHEN_PRESETS = listOf("hourly" to "Hourly", "daily 09:00" to "Daily 09:00", "weekdays 09:00" to "Weekdays 09:00")

suspend fun RemoteClient.scheduleAdd(d: ScheduleDraft) {
    call("schedule.add", scheduleAddArgs(d))
}

suspend fun RemoteClient.scheduleEdit(originalName: String, d: ScheduleDraft, originalProject: String? = null) {
    call("schedule.edit", scheduleEditArgs(originalName, d, originalProject))
}

suspend fun RemoteClient.scheduleRemove(name: String) {
    call("schedule.rm", buildJsonObject { put("name", name) })
}

/** `schedule.runs` replies with a bare array, so this reads the raw result. */
suspend fun RemoteClient.scheduleRuns(name: String): List<ScheduleRun> {
    val r = callRaw("schedule.runs", buildJsonObject { put("name", name) })
    return (r as? JsonArray)?.map { it.decode<ScheduleRun>() } ?: emptyList()
}

// Chat export (the Mac's export popover)

/** The export sheet's switches; the defaults are the phone's (a readable chat to share, secrets redacted). */
data class ExportChoice(
    val markdown: Boolean = true,
    val tools: Boolean = true,
    val subagents: Boolean = false,
    val thinking: Boolean = false,
    val diffs: Boolean = true,
    val redact: Boolean = true,
)

fun exportArgs(agent: String, c: ExportChoice): JsonObject = buildJsonObject {
    put("agent", agent)
    put("format", if (c.markdown) "markdown" else "html")
    put("tools", c.tools)
    put("subagents", c.subagents)
    put("thinking", c.thinking)
    put("diffs", c.diffs)
    put("redact", c.redact)
}

@Serializable data class ExportResult(val text: String = "", val format: String = "markdown", val name: String = "chat.md")

suspend fun RemoteClient.exportChat(agent: String, c: ExportChoice): ExportResult = call("export", exportArgs(agent, c), 60_000).decode()

/** Takes a queued message back: Edit returns its text for the composer, Remove drops it. Both cancel the running turn. */
suspend fun RemoteClient.unqueue(agent: String, entry: String, edit: Boolean): String =
    call(if (edit) "queue.edit" else "queue.remove", buildJsonObject { put("agent", agent); put("entry", entry) }, 60_000).decode<TextResult>().text

@Serializable private data class QueueCancelResult(val text: String? = null)

/** Sends a repo-queued message now, whatever the other agents are doing. */
suspend fun RemoteClient.queueRelease(agent: String) { call("queue.release", buildJsonObject { put("agent", agent) }) }

/** Takes a repo-queued message back; returns its text for the composer. */
suspend fun RemoteClient.queueCancel(agent: String): String? =
    call("queue.cancel", buildJsonObject { put("agent", agent) }).decode<QueueCancelResult>().text

// Context breakdown and compaction

@Serializable data class BreakdownTop(val label: String = "", val tokens: Int = 0, val count: Int = 1)

@Serializable
data class BreakdownRow(val kind: String = "", val title: String = "", val tokens: Int = 0, val count: Int = 0, val top: BreakdownTop? = null)

@Serializable data class BreakdownSuggestion(val entry: String = "", val label: String = "")

/** The Mac's `context.breakdown`: [used] and [size] are the adapter's, the rows are an estimate. No rows before any usage. */
@Serializable
data class ContextBreakdown(
    val used: Int = 0,
    val size: Int = 0,
    val canCompact: Boolean = false,
    val rows: List<BreakdownRow> = emptyList(),
    val suggestion: BreakdownSuggestion? = null,
)

suspend fun RemoteClient.contextBreakdown(agent: String): ContextBreakdown =
    call("context.breakdown", buildJsonObject { put("agent", agent) }, 30_000).decode()

/** Starts the compaction and returns at once; the card's chip says "compacting…" until it is done. */
suspend fun RemoteClient.compact(agent: String): AgentResult = call("compact", buildJsonObject { put("agent", agent) }, 30_000).decode()

suspend fun RemoteClient.compactUndo(agent: String, id: String, redo: Boolean): AgentResult =
    call(if (redo) "compact.redo" else "compact.undo", buildJsonObject { put("agent", agent); put("id", id) }, 120_000).decode()

// /btw side questions

@Serializable data class BtwTool(val id: String = "", val kind: String = "", val title: String = "", val subject: String = "", val failed: Boolean = false)

@Serializable
data class BtwTurn(val question: String = "", val answer: String = "", val askedAt: String = "", val error: String? = null, val tools: List<BtwTool> = emptyList())

/** A side chat as the Mac keeps it; [answering] while its fork is still working on the last question. */
@Serializable
data class BtwChat(
    val id: String = "", val title: String = "", val createdAt: String = "", val updatedAt: String = "",
    val answering: Boolean = false, val turns: List<BtwTurn> = emptyList(),
)

@Serializable data class BtwResult(val chat: BtwChat? = null)
@Serializable data class BtwList(val chats: List<BtwChat> = emptyList())

/** Starts a question (a follow-up in [chat], else a new chat) and returns at once; read the answer with [btwGet]. */
suspend fun RemoteClient.btw(agent: String, text: String, chat: String?): BtwResult =
    call("btw", buildJsonObject { put("agent", agent); put("text", text); chat?.let { put("chat", it) } }, 60_000).decode()

suspend fun RemoteClient.btwGet(agent: String, chat: String): BtwResult =
    call("btw.get", buildJsonObject { put("agent", agent); put("chat", chat) }, 30_000).decode()

suspend fun RemoteClient.btwList(agent: String): BtwList = call("btw.list", buildJsonObject { put("agent", agent) }, 30_000).decode()

// `!` shell commands from the composer (off unless the Mac's Settings turned them on for this phone)

@Serializable data class ShellStatus(val enabled: Boolean = false)

suspend fun RemoteClient.shellStatus(): ShellStatus = call("shell.status", buildJsonObject {}, 15_000).decode()

/** Runs [text] (the whole prompt, with its leading `!`) on the Mac and returns at once; the card arrives in the thread when it finishes. */
suspend fun RemoteClient.shell(agent: String, text: String, keep: Boolean) {
    call("shell", buildJsonObject { put("agent", agent); put("text", text); put("keep", keep) }, 30_000)
}
