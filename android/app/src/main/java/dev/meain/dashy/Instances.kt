package dev.meain.dashy

import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString

/**
 * One paired Dashy instance (a Mac's normal app or its debug instance). [name] is what the user called it;
 * [hostName] is what the Mac says it is, shown until the user picks a name.
 */
@Serializable
data class Instance(
    val id: String,
    val name: String = "",
    val hostName: String = "",
    val host: String? = null,
    val node: String? = null,
    val token: String? = null,
    val debug: Boolean = false,
) {
    val label: String get() = name.ifBlank { hostName }.ifBlank { "Mac" }
}

@Serializable
data class InstanceList(val items: List<Instance> = emptyList(), val activeId: String? = null) {
    val active: Instance? get() = items.firstOrNull { it.id == activeId }

    private fun mapActive(f: (Instance) -> Instance): InstanceList =
        copy(items = items.map { if (it.id == activeId) f(it) else it })

    fun withHost(v: String?) = mapActive { it.copy(host = v) }
    fun withNode(v: String?) = mapActive { it.copy(node = v) }
    fun withToken(v: String?) = mapActive { it.copy(token = v) }

    /** Records what the Mac calls itself and whether it is a debug instance (from hello or pair). */
    fun withHostInfo(hostName: String?, debug: Boolean) =
        mapActive { it.copy(hostName = hostName ?: it.hostName, debug = debug) }

    fun rename(id: String, name: String) = copy(items = items.map { if (it.id == id) it.copy(name = name.trim()) else it })

    fun activate(id: String) = if (items.any { it.id == id }) copy(activeId = id) else this

    /**
     * Pairing result: updates the instance that has the same iroh node (or LAN address) so re-pairing never
     * duplicates it, otherwise adds one. The user's own name is kept. The result is active.
     */
    fun paired(host: String?, node: String?, token: String, hostName: String?, debug: Boolean, newId: () -> String): InstanceList {
        val match = items.firstOrNull { (node != null && it.node == node) || (host != null && it.host == host) }
        if (match != null) {
            val upd = match.copy(
                host = host ?: match.host, node = node ?: match.node, token = token,
                hostName = hostName ?: match.hostName, debug = debug,
            )
            return copy(items = items.map { if (it.id == match.id) upd else it }, activeId = match.id)
        }
        val inst = Instance(newId(), hostName = hostName.orEmpty(), host = host, node = node, token = token, debug = debug)
        return copy(items = items + inst, activeId = inst.id)
    }

    /** Removes [id]; if it was the active one, the first remaining instance becomes active. */
    fun forget(id: String): InstanceList {
        val rest = items.filterNot { it.id == id }
        return InstanceList(rest, if (activeId == id) rest.firstOrNull()?.id else activeId)
    }

    fun toJson(): String = ProtoJson.encodeToString(this)

    companion object {
        fun fromJson(s: String?): InstanceList? = s?.let { runCatching { ProtoJson.decodeFromString<InstanceList>(it) }.getOrNull() }
    }
}
