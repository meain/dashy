package dev.meain.dashy

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/** The Mac's ⇧⌘N helper from the phone (`RemoteQuickAsks.json`): an inline answer, or a task that becomes an agent. */

@Serializable
data class QuickTask(
    val project: String = "",
    val name: String = "",
    val isolation: String = "",
    val summary: String = "",
    val model: String? = null,
    val mode: String? = null,
    val effort: String? = null,
    val context: String? = null,
)

@Serializable
data class QuickAsk(
    val id: String = "",
    val question: String = "",
    /** working, answered, task, starting, started or failed. */
    val state: String = "working",
    /** The answer: streamed while working, final once answered; empty for a task. */
    val text: String = "",
    val activity: String? = null,
    val sources: List<String> = emptyList(),
    val task: QuickTask? = null,
    /** The new agent's id, once started. */
    @Serializable(LString::class) val agent: String = "",
    val error: String? = null,
) {
    /** The Mac is still on it, so the phone keeps an eye out (events, or a poll if they stop). */
    val busy get() = state == "working" || state == "starting"
}

/** What the card offers in each state. */
enum class QuickAction { MakeAgent, FollowUp, Start, Cancel, Dismiss }

fun quickActions(q: QuickAsk): Set<QuickAction> = when (q.state) {
    "working" -> setOf(QuickAction.MakeAgent, QuickAction.Dismiss)
    "answered" -> setOf(QuickAction.MakeAgent, QuickAction.FollowUp, QuickAction.Dismiss)
    "task" -> setOf(QuickAction.Start, QuickAction.Cancel)
    "starting" -> setOf(QuickAction.Dismiss)
    "started" -> emptySet()
    // A failed ask can still be handed to a full agent, which retries with its own pick.
    "failed" -> setOf(QuickAction.MakeAgent, QuickAction.Dismiss)
    else -> setOf(QuickAction.Dismiss)
}

/** The agent to open: set once the ask has started one. */
fun quickStartedAgent(q: QuickAsk?): String? = q?.takeIf { it.state == "started" && it.agent.isNotBlank() }?.agent

/**
 * An event or a read for the ask on screen replaces it; one for any other ask (an older one, a follow-up's
 * predecessor) is dropped. A late `starting` reply never undoes `started`.
 */
fun mergeQuickAsk(current: QuickAsk?, incoming: QuickAsk): QuickAsk? = when {
    current == null || current.id != incoming.id -> current
    current.state == "started" && incoming.state != "started" -> current
    else -> incoming
}

fun quickAskArgs(text: String, previous: String? = null): JsonObject = buildJsonObject {
    put("text", text.trim())
    previous?.takeIf { it.isNotBlank() }?.let { put("previous", it) }
}

private fun idArgs(id: String) = buildJsonObject { put("id", id) }

suspend fun RemoteClient.quickAsk(text: String, previous: String? = null): QuickAsk = call("quickask", quickAskArgs(text, previous)).decode()

suspend fun RemoteClient.quickAskRead(id: String): QuickAsk = call("quickask.read", idArgs(id)).decode()

suspend fun RemoteClient.quickAskAgent(id: String): QuickAsk = call("quickask.agent", idArgs(id)).decode()

suspend fun RemoteClient.quickAskCancel(id: String) {
    call("quickask.cancel", idArgs(id))
}
