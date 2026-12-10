package dev.meain.dashy.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import dev.meain.dashy.ValueName

/** More models than this and the Mac's picker is a searchable list, not a row of choices (same rule as the Mac). */
internal const val LONG_MODEL_LIST = 12

internal data class ModelRow(val section: String, val value: String, val title: String, val starred: Boolean, val current: Boolean) {
    val key get() = "$section|$value"
}

internal data class ModelSection(val id: String, val title: String, val rows: List<ModelRow>)

/** "OpenAI" for "OpenAI/GPT-5.4 Fast", else the id's first part, else "Other" (the Mac's `ModelPicker.vendor`). */
internal fun modelVendor(o: ValueName): String {
    o.name.indexOf('/').takeIf { it >= 0 }?.let { return o.name.substring(0, it) }
    o.value.indexOf('/').takeIf { it >= 0 }?.let { return o.value.substring(0, it) }
    return "Other"
}

private fun shortName(o: ValueName) = o.name.indexOf('/').takeIf { it >= 0 }?.let { o.name.substring(it + 1) } ?: o.name

private fun norm(s: String) = s.lowercase().map { if (it in "-./_") ' ' else it }.joinToString("")

/** Every word of the query is somewhere in the name or id, in any order; `-`, `.`, `/` and `_` count as spaces. */
internal fun modelMatches(o: ValueName, query: String): Boolean {
    val words = norm(query).split(' ').filter { it.isNotBlank() }
    if (words.isEmpty()) return true
    val hay = norm(o.name + " " + o.value)
    return words.all { hay.contains(it) }
}

/** Default, Starred, Recent, then every vendor; a query narrows it and drops Recent. Mirrors the Mac's `ModelPicker.sections`. */
internal fun modelSections(options: List<ValueName>, query: String, starred: List<String>, recent: List<String>, current: String): List<ModelSection> {
    val q = query.trim()
    val byValue = options.associateBy { it.value }
    fun row(o: ValueName, section: String, short: Boolean) =
        ModelRow(section, o.value, if (short) shortName(o) else o.name.ifBlank { o.value }, o.value in starred, o.value == current)
    val out = mutableListOf<ModelSection>()
    val pool = options.filter { it.value != "default" && modelMatches(it, q) }
    if (q.isEmpty()) options.firstOrNull { it.value == "default" }?.let { out += ModelSection("default", "", listOf(row(it, "default", false))) }
    val stars = starred.mapNotNull { byValue[it] }.filter { modelMatches(it, q) }
    if (stars.isNotEmpty()) out += ModelSection("starred", "Starred", stars.map { row(it, "starred", false) })
    if (q.isEmpty()) {
        val rec = recent.mapNotNull { byValue[it] }.filter { it.value !in starred }
        if (rec.isNotEmpty()) out += ModelSection("recent", "Recent", rec.map { row(it, "recent", false) })
    }
    val groups = pool.filter { q.isEmpty() || it.value !in starred }.groupBy { modelVendor(it) }
    for (v in groups.keys.sortedBy { it.lowercase() }) out += ModelSection("v:$v", v, groups.getValue(v).map { row(it, "v:$v", true) })
    return out
}

/** The full-screen search page for a long model list: search, starred and recent first, then the vendors. */
@Composable
internal fun ModelSearchDialog(
    options: List<ValueName>, current: String, starred: List<String>, recent: List<String>,
    onStar: ((String) -> Unit)?, onPick: (String) -> Unit, onDismiss: () -> Unit,
) {
    var query by remember { mutableStateOf("") }
    val sections = modelSections(options, query, starred, recent, current)
    Dialog(onDismiss, DialogProperties(usePlatformDefaultWidth = false)) {
        Column(Modifier.fillMaxSize().background(DC.card)) {
            Row(Modifier.padding(horizontal = 4.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                IconButton(onDismiss) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") }
                PlainField(query, { query = it }, Modifier.weight(1f).padding(end = 12.dp), placeholder = "Search ${options.size - 1} models", icon = Icons.Default.Search, clearable = true)
            }
            LazyColumn(Modifier.fillMaxWidth()) {
                if (sections.isEmpty()) item { Text("No model matches.", color = DC.muted, modifier = Modifier.padding(16.dp)) }
                sections.forEach { s ->
                    if (s.title.isNotEmpty()) item(key = "h:${s.id}") {
                        Text(s.title.uppercase(), fontSize = 11.sp, fontWeight = FontWeight.Bold, color = DC.faint, modifier = Modifier.padding(start = 16.dp, top = 14.dp, bottom = 2.dp))
                    }
                    items(s.rows, key = { it.key }) { r ->
                        Row(Modifier.fillMaxWidth().clickable { onPick(r.value) }.padding(start = 4.dp, end = 16.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                            if (onStar != null && r.value != "default") Text(
                                if (r.starred) "★" else "☆", fontSize = 20.sp, color = if (r.starred) DC.need else DC.faint,
                                modifier = Modifier.clickable { onStar(r.value) }.padding(horizontal = 12.dp, vertical = 12.dp),
                            ) else Row(Modifier.size(20.dp + 24.dp)) {}
                            Text(r.title, fontSize = 15.sp, fontWeight = if (r.current) FontWeight.Bold else FontWeight.Normal, color = if (r.current) DC.accent else DC.text, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                        }
                    }
                }
            }
        }
    }
}
