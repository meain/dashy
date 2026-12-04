package dev.meain.dashy

import java.util.TreeMap

/** Pure helpers for the Review screen, the diff, comments and the repo browser. */

// Advancing through the review

/** The next file still unreviewed after [current], wrapping to earlier ones; null when everything is done. */
fun nextUnreviewed(files: List<RvFile>, current: String?): RvFile? {
    val at = files.indexOfFirst { it.path == current }
    val after = if (at >= 0) files.drop(at + 1) else files
    val before = if (at >= 0) files.take(at) else emptyList()
    return (after + before).firstOrNull { !it.reviewed && it.path != current }
}

/** Marks [path] reviewed in a copy of [files]. */
fun withReviewed(files: List<RvFile>, path: String, reviewed: Boolean = true) =
    files.map { if (it.path == path) it.copy(reviewed = reviewed) else it }

/** The commit after [currentId] in the oldest-first list, or null at the end. */
fun nextCommit(commits: List<RvCommit>, currentId: String): RvCommit? {
    val i = commits.indexOfFirst { it.id == currentId }
    return if (i < 0) null else commits.getOrNull(i + 1)
}

// Finding in a diff

/** The lines whose text contains [query], ignoring case; hunk headers are skipped. Blank finds nothing. */
fun findLines(lines: List<RvLine>, query: String): List<Int> {
    val q = query.trim()
    if (q.isEmpty()) return emptyList()
    return lines.indices.filter { lines[it].t != "@" && lines[it].text.contains(q, ignoreCase = true) }
}

/** The match after (or before, [back]) [at] in [count] matches, wrapping round. */
fun stepMatch(at: Int, count: Int, back: Boolean): Int = when {
    count == 0 -> 0
    back -> (at - 1 + count) % count
    else -> (at + 1) % count
}

fun progressText(files: List<RvFile>): String = "${files.count { it.reviewed }} / ${files.size} files reviewed"

fun commitCounts(c: RvCommit): String? = if (c.files != null) "${c.done ?: 0}/${c.files}" else null

// Selecting lines

/** Tap to start, tap another to extend; a further tap starts over, tapping the lone line clears it. */
data class Selection(val anchor: Int, val end: Int) {
    val range get() = minOf(anchor, end)..maxOf(anchor, end)
}

fun tapLine(sel: Selection?, index: Int): Selection? = when {
    sel == null -> Selection(index, index)
    sel.anchor == sel.end -> if (index == sel.anchor) null else Selection(sel.anchor, index)
    else -> Selection(index, index)
}

data class LineAnchor(val start: Int, val end: Int, val oldSide: Boolean, val quoted: List<String>)

/**
 * What a comment on the selected [range] of [lines] is anchored to. Hunk headers are skipped. When every
 * selected line is a removed line the numbers are old-side, otherwise new-side numbers of the lines that have one.
 */
fun lineAnchor(lines: List<RvLine>, range: IntRange): LineAnchor? {
    val picked = range.mapNotNull { lines.getOrNull(it) }.filter { it.t != "@" }
    if (picked.isEmpty()) return null
    val oldSide = picked.all { it.t == "-" }
    val nums = picked.mapNotNull { if (oldSide) it.old else it.new }
    if (nums.isEmpty()) return null
    return LineAnchor(nums.min(), nums.max(), oldSide, picked.map { it.text })
}

/** Plain file text as diff-shaped lines, numbered from 1, so the same selection code serves the browser. */
fun textLines(text: String): List<RvLine> {
    val parts = text.split("\n").let { if (it.size > 1 && it.last().isEmpty()) it.dropLast(1) else it }
    return parts.mapIndexed { i, s -> RvLine(" ", i + 1, i + 1, s) }
}

// Comments

/** Comments for one file as shown in [commit]; null commit means the file as it is now. */
fun commentsForFile(all: List<ReviewComment>, repo: String?, path: String, commit: RvCommit?): List<ReviewComment> =
    all.filter { c ->
        c.anchor.path == path && (c.anchor.repo == null || repo == null || c.anchor.repo == repo) &&
            if (commit == null || commit.isWorkingCopy) c.anchor.change == null else c.anchor.change == commit.id
    }

/** Index of the line each comment hangs under: the line holding the comment's last line number on its side. */
fun commentsByLine(lines: List<RvLine>, comments: List<ReviewComment>): Map<Int, List<ReviewComment>> {
    val out = TreeMap<Int, MutableList<ReviewComment>>()
    for (c in comments) {
        val a = c.anchor
        val idx = lines.indexOfFirst {
            if (a.oldSide) it.old == a.end && it.t != "+" && it.t != "@" else it.new == a.end && it.t != "-" && it.t != "@"
        }
        if (idx >= 0) out.getOrPut(idx) { mutableListOf() }.add(c)
    }
    return out
}

fun commentRange(a: CommentAnchor): String = if (a.end > a.start) "${a.path}:${a.start}-${a.end}" else "${a.path}:${a.start}"

val COMMENT_STATES = listOf("draft", "sent", "resolved")

/** Drafts first, then sent, then resolved; empty groups dropped. */
fun groupComments(all: List<ReviewComment>): List<Pair<String, List<ReviewComment>>> =
    COMMENT_STATES.map { s -> s to all.filter { it.state == s } }.filter { it.second.isNotEmpty() }

fun draftCount(all: List<ReviewComment>) = all.count { it.state == "draft" }

const val MAX_LINE_CHARS = 500

/** Cuts a line longer than [max] to [max] chars ending in an ellipsis, so a minified file can't blow up layout constraints. */
fun clipLine(text: String, max: Int = MAX_LINE_CHARS): String {
    if (text.length <= max) return text
    var end = max - 1
    if (end > 0 && Character.isHighSurrogate(text[end - 1])) end--
    return text.substring(0, end) + "…"
}

fun draftIds(all: List<ReviewComment>) = all.filter { it.state == "draft" }.map { it.id }

// Repo browser

data class TreeRow(val name: String, val path: String, val depth: Int, val isDir: Boolean, val expanded: Boolean = false)

private class Node(val path: String) {
    val dirs = TreeMap<String, Node>()
    val files = TreeMap<String, String>()
}

/**
 * Flat rows for a collapsible tree of repo-relative [paths]: directories first, then files, each sorted.
 * A non-blank [filter] keeps paths containing it (case-insensitive) and opens every directory on the way.
 */
fun buildTreeRows(paths: List<String>, expanded: Set<String>, filter: String = ""): List<TreeRow> {
    val q = filter.trim()
    val root = Node("")
    for (p in paths) {
        if (q.isNotEmpty() && !p.contains(q, ignoreCase = true)) continue
        val parts = p.split('/')
        var n = root
        for (i in 0 until parts.size - 1) {
            val dirPath = parts.take(i + 1).joinToString("/")
            n = n.dirs.getOrPut(parts[i]) { Node(dirPath) }
        }
        n.files[parts.last()] = p
    }
    val out = mutableListOf<TreeRow>()
    fun walk(n: Node, depth: Int) {
        for ((name, d) in n.dirs) {
            val open = q.isNotEmpty() || d.path in expanded
            out += TreeRow(name, d.path, depth, true, open)
            if (open) walk(d, depth + 1)
        }
        for ((name, full) in n.files) out += TreeRow(name, full, depth, false)
    }
    walk(root, 0)
    return out
}

fun humanSize(bytes: Long): String = when {
    bytes < 1024 -> "$bytes B"
    bytes < 1024 * 1024 -> "${bytes / 1024} KB"
    else -> "${bytes / (1024 * 1024)} MB"
}
