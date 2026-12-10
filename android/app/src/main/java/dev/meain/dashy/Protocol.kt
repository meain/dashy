package dev.meain.dashy

import kotlinx.serialization.KSerializer
import kotlinx.serialization.Serializable
import kotlinx.serialization.descriptors.PrimitiveKind
import kotlinx.serialization.descriptors.PrimitiveSerialDescriptor
import kotlinx.serialization.descriptors.SerialDescriptor
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonDecoder
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.decodeFromJsonElement

/** Lenient JSON for the dashy-remote/1 protocol: unknown keys ignored, nulls become defaults. */
val ProtoJson = Json {
    ignoreUnknownKeys = true
    coerceInputValues = true
    isLenient = true
    explicitNulls = false
}

/** Ids may arrive as strings or numbers; keep them as strings. */
object LString : KSerializer<String> {
    override val descriptor: SerialDescriptor = PrimitiveSerialDescriptor("LString", PrimitiveKind.STRING)
    override fun deserialize(decoder: Decoder): String {
        val el = (decoder as? JsonDecoder)?.decodeJsonElement() ?: return decoder.decodeString()
        return if (el is JsonNull) "" else (el as? JsonPrimitive)?.contentOrNull ?: ""
    }
    override fun serialize(encoder: Encoder, value: String) = encoder.encodeString(value)
}

@Serializable data class Option(@Serializable(LString::class) val id: String = "", val name: String = "", val kind: String = "")

@Serializable data class Question(val question: String = "", val options: List<String> = emptyList())

@Serializable
data class Request(
    @Serializable(LString::class) val id: String = "",
    val kind: String = "permission",
    val summary: String = "",
    val plan: Boolean = false,
    val options: List<Option> = emptyList(),
    val command: String? = null,
    val detail: String? = null,
    val questions: List<Question> = emptyList(),
    val url: String? = null,
)

@Serializable
data class Snoozed(val kind: String = "message", val until: String? = null)

/** The card's compaction chip: `compacting`, `soon` (idle compaction at [at]), `undo` or `redo` (the mark [id]). */
@Serializable
data class CompactionChip(val kind: String = "", val at: String? = null, val id: String? = null)

@Serializable
data class AgentCard(
    @Serializable(LString::class) val id: String = "",
    val title: String = "",
    val state: String = "idle",
    val project: String = "",
    val cwd: String = "",
    val turn: Int = 0,
    val cost: Double = 0.0,
    val pending: Int = 0,
    val bookmarked: Boolean = false,
    /** Pinned to the top of the list (the Mac's Pin to Top). */
    val pinned: Boolean = false,
    /** Snoozed (folded into Later) until a time, its next message or the end of its turn. */
    val snoozed: Snoozed? = null,
    val compaction: CompactionChip? = null,
    val updated: String = "",
    val tag: String? = null,
    val model: String? = null,
    val mode: String? = null,
    /** Which agent runs it (Claude Code, OpenCode…); only sent once more than one is on. */
    val providerName: String? = null,
    val lastMessage: String? = null,
    /** Your last message, on one line. */
    val lastUser: String? = null,
    val error: String? = null,
    val schedule: String? = null,
    val activity: String = "",
    val context: Double = 0.0,
    val pendingRequests: List<Request> = emptyList(),
    /** The soonest pending wakeup the agent set for itself, so an idle card doesn't look finished. */
    val nextWakeup: NextWakeup? = null,
    /** The pinned widget's line (or the first callout), as on the Mac's Overview card. */
    val widgetSummary: WidgetLine? = null,
    /** Set while a message (or the agent's start) waits for the other agents in its repo: the Mac's "queued · 1st". */
    val queued: QueueInfo? = null,
)

/** Where a repo-queued message stands: [place] 1 is next, [waitingOn] the busy agents, [held] after a Mac restart. */
@Serializable data class QueueInfo(val place: Int = 1, val waitingOn: List<String> = emptyList(), val held: Boolean = false, val text: String? = null)

@Serializable data class NextWakeup(val title: String = "", val due: String? = null)

@Serializable
data class Wakeup(
    @Serializable(LString::class) val id: String = "",
    /** "wakeup" or "cron". */
    val kind: String = "wakeup",
    /** pending, fired, cancelled or expired. */
    val state: String = "pending",
    val title: String = "",
    val prompt: String? = null,
    val due: String? = null,
    val firedAt: String? = null,
    val expires: String? = null,
    val schedule: String? = null,
    val recurring: Boolean = false,
    val cancellable: Boolean = false,
    val cancelling: Boolean = false,
    val fired: Int = 0,
    val reply: String? = null,
)

@Serializable data class DiffLine(val t: String = " ", val text: String = "")

@Serializable
data class Diff(
    val path: String = "",
    val added: Int = 0,
    val removed: Int = 0,
    val lines: List<DiffLine> = emptyList(),
)

@Serializable
data class Tool(
    @Serializable(LString::class) val id: String = "",
    val title: String = "",
    val kind: String = "",
    val status: String = "",
    val command: String? = null,
    val description: String? = null,
    val paths: List<String> = emptyList(),
    val exitCode: Int? = null,
    val output: String? = null,
    val diffs: List<Diff> = emptyList(),
    val subagent: String? = null,
    /** The widget an agent put inline with `widget_show`. */
    val widget: AgentWidget? = null,
)

@Serializable
data class Entry(
    val i: Int = 0,
    @Serializable(LString::class) val id: String = "",
    val kind: String = "agent",
    val text: String = "",
    val turn: Int = 0,
    val date: String = "",
    val tool: Tool? = null,
    /** A notice that marks where a wakeup fired. */
    val wakeup: Boolean = false,
    /** A message of yours the agent hasn't taken in yet (sent while it works): shown dimmed with Edit and Remove. */
    val queued: Boolean = false,
    /** A `!command` run on the Mac (a turn that carries its output, or [ShellInfo.kept] for the next message). */
    val shell: ShellInfo? = null,
)

@Serializable
data class ShellInfo(
    val command: String = "", val cwd: String = "", val exitCode: Int = 0, val seconds: Double = 0.0, val output: String = "",
    val totalLines: Int = 0, val truncated: Boolean = false, val timedOut: Boolean = false, val kept: Boolean = false,
)

@Serializable data class PlanItem(val content: String = "", val status: String = "")

@Serializable
data class Background(
    @Serializable(LString::class) val id: String = "",
    val title: String = "",
    val state: String = "",
    val canStop: Boolean = false,
)

@Serializable
data class Subagent(
    @Serializable(LString::class) val id: String = "",
    val label: String = "",
    val state: String = "",
)

@Serializable
data class Meta(
    val state: String = "",
    val title: String = "",
    val activity: String = "",
    val context: Double = 0.0,
    val cost: Double = 0.0,
    val mode: String? = null,
    val model: String? = null,
    val plan: List<PlanItem> = emptyList(),
    val background: List<Background> = emptyList(),
    val wakeups: List<Wakeup> = emptyList(),
    val subagents: List<Subagent> = emptyList(),
    val changedFiles: List<String> = emptyList(),
    val pendingRequests: List<Request> = emptyList(),
    val suggestedReplies: List<String> = emptyList(),
    val commands: List<SlashCommand> = emptyList(),
    val config: List<ConfigItem> = emptyList(),
    val links: List<LinkItem> = emptyList(),
    val paused: Boolean = false,
    val sessionId: String = "",
    /** How many versions the card has (rewinds, forks, summaries kept), 0 when it has only one. */
    val versionCount: Int = 0,
    /** What the versions in the background are doing, most urgent first: working, needs you, finished, error. */
    val versionsActivity: String = "",
    /** The latest failure was transient (overloaded, rate limit, network): its error row offers Retry. */
    val canRetry: Boolean = false,
    /** The "Adapter exited… interrupted" row that offers Continue. */
    val continueEntry: String? = null,
)

/** Which error row gets Retry: the newest one, while the Mac still has the failed message to resend. */
fun retryEntryId(entries: List<Entry>, meta: Meta): String? =
    if (!meta.canRetry) null else entries.lastOrNull { it.kind == "error" }?.id

@Serializable data class SlashCommand(val name: String = "", val description: String = "")

@Serializable data class ConfigOption(@Serializable(LString::class) val value: String = "", val name: String = "")

@Serializable
data class ConfigItem(
    @Serializable(LString::class) val id: String = "",
    val name: String = "",
    val category: String = "",
    @Serializable(LString::class) val current: String = "",
    val options: List<ConfigOption> = emptyList(),
) {
    val currentName get() = options.firstOrNull { it.value == current }?.name ?: current
}

@Serializable data class LinkItem(val url: String = "", val title: String? = null, val count: Int = 0)

@Serializable
data class Schedule(
    @Serializable(LString::class) val id: String = "",
    val name: String = "",
    val spec: String = "",
    val enabled: Boolean = true,
    val prompt: String = "",
    val project: String = "",
    val next: String? = null,
    val lastRun: String? = null,
    val lastResult: String? = null,
    val lastAgent: String? = null,
    val isolation: String = "sameDirectory",
    val catchUp: Boolean = false,
    val model: String? = null,
    val mode: String? = null,
    val effort: String? = null,
)

@Serializable data class ScheduleList(val schedules: List<Schedule> = emptyList())

@Serializable
data class FileChange(val path: String = "", val added: Int = 0, val removed: Int = 0, val isNew: Boolean = false)

@Serializable data class FileList(val files: List<FileChange> = emptyList())

@Serializable data class QuickReply(val id: String = "", val label: String = "", val prompt: String = "", val `when`: String = "")

@Serializable data class QuickReplyList(val replies: List<QuickReply> = emptyList())

@Serializable
data class OpenResult(
    val agent: AgentCard? = null,
    val entries: List<Entry> = emptyList(),
    val total: Int = 0,
    val hasMore: Boolean = false,
    val meta: Meta = Meta(),
    val widgets: List<AgentWidget> = emptyList(),
)

@Serializable
data class HistoryResult(val entries: List<Entry> = emptyList(), val hasMore: Boolean = false)

@Serializable
data class ThreadEvent(
    @Serializable(LString::class) val agent: String = "",
    val entries: List<Entry> = emptyList(),
    val total: Int = 0,
    val reset: Boolean = false,
    val meta: Meta? = null,
)

@Serializable data class Project(val path: String = "", val name: String = "")

@Serializable data class ProjectList(val projects: List<Project> = emptyList())

@Serializable data class AgentList(val agents: List<AgentCard> = emptyList())

@Serializable data class AgentResult(val agent: AgentCard? = null)

/** An attachment: a photo, or any picked file when [name] is set (the Mac keeps the name). */
@Serializable data class ImagePayload(val mime: String, val data: String, val name: String? = null)

inline fun <reified T> JsonElement.decode(): T = ProtoJson.decodeFromJsonElement(this)

fun parseAgents(obj: JsonObject): List<AgentCard> = obj.decode<AgentList>().agents

/** Risky shell commands get press-and-hold approval. */
val RiskyRegex = Regex("""\brm\b|sudo|\bdd\b|mkfs|curl[^|]*\|\s*(sh|bash)|git\s+push\s+.*(--force|-f\b)|chmod\s+-R|>\s*/dev/""")

fun isRisky(command: String?): Boolean = command != null && RiskyRegex.containsMatchIn(command)

val ACTIVE_STATES = setOf("working", "starting", "background")
