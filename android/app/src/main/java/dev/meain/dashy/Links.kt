package dev.meain.dashy

import java.net.URI
import java.net.URLDecoder

/**
 * The `dashy://` links the phone handles, as the Mac's LinkRouter defines them. Like on the Mac a link only
 * pre-fills: `pair` fills the pairing form, `send` puts the text in the agent's message box, `open` opens it.
 */
sealed interface DashyLink {
    data class Pair(val target: PairTarget) : DashyLink
    data class Send(val agent: String, val text: String) : DashyLink
    data class Open(val agent: String, val tab: String?) : DashyLink
    /** A link that can't be used here, with the reason to show. */
    data class Refused(val reason: String) : DashyLink
}

const val LINK_MAX_TEXT = 8000
const val LINK_MAX_FIELD = 500
private val LINK_TABS = setOf("thread", "widgets", "files")

fun parseDashyLink(url: String): DashyLink? {
    val t = url.trim()
    val scheme = t.substringBefore("://", "").lowercase()
    if (scheme != "dashy" && scheme != "dashy-debug") return null
    val action = t.substringAfter("://").substringBefore('?').substringBefore('#').trimEnd('/').lowercase()
    if (action == "pair") return parsePairTarget(if (scheme == "dashy") t else "dashy" + t.substring(scheme.length))
        ?.let { DashyLink.Pair(it) } ?: DashyLink.Refused("That pairing link is incomplete")
    val raw = runCatching { URI(t).rawQuery }.getOrNull() ?: t.substringAfter('?', "")
    val q = raw.split('&').filter { it.isNotEmpty() }.associate {
        val k = it.substringBefore('=')
        val v = if ('=' in it) it.substringAfter('=') else ""
        runCatching { URLDecoder.decode(k, "UTF-8") to URLDecoder.decode(v.replace("+", "%2B"), "UTF-8") }.getOrDefault(k to v)
    }
    fun field(name: String, limit: Int = LINK_MAX_FIELD): String? = q[name]?.takeIf { it.isNotBlank() }?.also {
        if (it.length > limit) return null
    }
    return when (action) {
        "send" -> {
            val agent = q["agent"]?.takeIf { it.isNotBlank() } ?: return DashyLink.Refused("This link has no agent")
            val text = q["text"]?.takeIf { it.isNotBlank() } ?: return DashyLink.Refused("This link has no text")
            if (agent.length > LINK_MAX_FIELD || text.length > LINK_MAX_TEXT) return DashyLink.Refused("This link is too long")
            DashyLink.Send(agent, text)
        }
        "open" -> {
            val agent = field("agent") ?: return DashyLink.Refused("This link has no agent")
            val tab = q["tab"]?.takeIf { it.isNotBlank() }
            if (tab != null && tab !in LINK_TABS) return DashyLink.Refused("Unknown tab \"$tab\"")
            DashyLink.Open(agent, tab)
        }
        "new", "quick" -> DashyLink.Refused("dashy://$action links open on the Mac")
        else -> DashyLink.Refused("Unknown Dashy link")
    }
}

/** The agent a link means, like the Mac's `LinkRouter.match`: an id, an id prefix of 4+, an exact title, then a unique part of one. */
fun matchAgent(ref: String, agents: List<AgentCard>): Result<AgentCard> {
    agents.firstOrNull { it.id.equals(ref, ignoreCase = true) }?.let { return Result.success(it) }
    val lower = ref.lowercase()
    var hits = if (lower.length >= 4) agents.filter { it.id.lowercase().startsWith(lower) } else emptyList()
    if (hits.isEmpty()) hits = agents.filter { it.title.lowercase() == lower }
    if (hits.isEmpty()) hits = agents.filter { it.title.lowercase().contains(lower) }
    return when (hits.size) {
        0 -> Result.failure(IllegalArgumentException("No agent matches \"$ref\""))
        1 -> Result.success(hits[0])
        else -> Result.failure(IllegalArgumentException("\"$ref\" matches ${hits.size} agents"))
    }
}

private val repoLinkRe = Regex("""(?:https?://)?(?:www\.)?github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)""")

/** The project a shared text is about: the repo of the first GitHub link that matches a project's name or folder. */
fun guessProject(text: String?, projects: List<Project>): Project? {
    if (text.isNullOrBlank()) return null
    for (m in repoLinkRe.findAll(text)) {
        val repo = m.groupValues[2].removeSuffix(".git").lowercase()
        projects.firstOrNull { it.name.lowercase() == repo }?.let { return it }
        projects.firstOrNull { it.path.trimEnd('/').substringAfterLast('/').lowercase() == repo }?.let { return it }
    }
    return null
}
