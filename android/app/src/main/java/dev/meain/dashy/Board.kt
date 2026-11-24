package dev.meain.dashy

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/** The message board (`board`, `board.read`, `board.reply`, `board.mark`): what background agents posted for you. */
@Serializable
data class BoardLine(
    val id: String = "",
    val title: String = "",
    val summary: String = "",
    /** fyi, result, decision or alert. */
    val kind: String = "fyi",
    val source: String = "",
    /** unread, read or done. */
    val status: String = "read",
    val replies: Int = 0,
    val posted: String = "",
) {
    val unread get() = status == "unread"
    val done get() = status == "done"
}

@Serializable data class BoardList(val board: List<BoardLine> = emptyList(), val unread: Int = 0)

@Serializable data class BoardButton(val label: String = "", val text: String = "")

@Serializable data class BoardReply(val author: String = "agent", val text: String = "", val date: String = "")

@Serializable
data class BoardEntry(
    val id: String = "",
    val title: String = "",
    val summary: String = "",
    val kind: String = "fyi",
    val source: String = "",
    val status: String = "read",
    val replies: Int = 0,
    val posted: String = "",
    val body: String = "",
    val links: List<String> = emptyList(),
    val buttons: List<BoardButton> = emptyList(),
    /** live, archived or gone: who a reply wakes. */
    val poster: String = "live",
    val thread: List<BoardReply> = emptyList(),
) {
    val done get() = status == "done"
}

suspend fun RemoteClient.board(status: String? = null, limit: Int = 50): BoardList =
    call("board", buildJsonObject { status?.let { put("status", it) }; put("limit", limit) }).decode()

suspend fun RemoteClient.boardRead(id: String): BoardEntry = call("board.read", buildJsonObject { put("id", id) }).decode()

suspend fun RemoteClient.boardReply(id: String, text: String) {
    call("board.reply", buildJsonObject { put("id", id); put("text", text) })
}

suspend fun RemoteClient.boardMark(id: String, done: Boolean? = null, unread: Boolean? = null) {
    call("board.mark", buildJsonObject { put("id", id); done?.let { put("done", it) }; unread?.let { put("unread", it) } })
}

/** The reply box's hint: a reply wakes the agent, brings it back from the archive, or starts a new one. */
fun boardReplyHint(poster: String) = when (poster) {
    "gone" -> "Reply (starts a new agent from this entry)"
    "archived" -> "Reply, it wakes from the archive"
    else -> "Reply to the agent"
}

/**
 * Finds decision entries that just appeared unread, so they can raise one notification each. The first list only
 * sets the baseline, so opening the app on an old board does not buzz.
 */
class BoardTracker {
    private val seen = HashSet<String>()
    private var primed = false

    fun reset() {
        seen.clear(); primed = false
    }

    fun newDecisions(list: List<BoardLine>): List<BoardLine> {
        val fresh = list.filter { it.kind == "decision" && it.unread && it.id !in seen }
        list.forEach { seen += it.id }
        val out = if (primed) fresh else emptyList()
        primed = true
        return out
    }
}
