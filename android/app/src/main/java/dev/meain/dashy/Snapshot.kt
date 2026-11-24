package dev.meain.dashy

import java.io.File
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString

/** The last agent list seen from one instance, so Home has something to show while the Mac is unreachable. */
@Serializable data class AgentSnapshot(val savedAt: Long = 0, val agents: List<AgentCard> = emptyList())

fun encodeSnapshot(s: AgentSnapshot): String = ProtoJson.encodeToString(s)

fun decodeSnapshot(text: String?): AgentSnapshot? = text?.let { runCatching { ProtoJson.decodeFromString<AgentSnapshot>(it) }.getOrNull() }

/** "just now", "12 min ago", "3 h ago", "2 days ago". */
fun agoText(then: Long, now: Long): String {
    val s = ((now - then) / 1000).coerceAtLeast(0)
    return when {
        s < 60 -> "just now"
        s < 3600 -> "${s / 60} min ago"
        s < 86400 -> "${s / 3600} h ago"
        else -> (s / 86400).let { if (it == 1L) "1 day ago" else "$it days ago" }
    }
}

/** One small JSON file per instance in app-private storage. The id is ours (a UUID), so it is a safe file name. */
class SnapshotStore(private val dir: File) {
    private fun file(instance: String) = File(dir, instance.filter { it.isLetterOrDigit() || it == '-' } + ".json")

    fun load(instance: String): AgentSnapshot? = runCatching { decodeSnapshot(file(instance).takeIf { it.isFile }?.readText()) }.getOrNull()

    fun save(instance: String, s: AgentSnapshot) {
        runCatching {
            dir.mkdirs()
            val f = file(instance)
            val tmp = File(dir, f.name + ".tmp")
            tmp.writeText(encodeSnapshot(s))
            tmp.renameTo(f)
        }
    }

    fun delete(instance: String) {
        file(instance).delete()
    }
}
