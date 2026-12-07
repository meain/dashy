package dev.meain.dashy

/**
 * Chat code spans that might be files, for `fs.resolve`. Only a cheap filter lives here; whether the text is a path
 * and the file exists is decided by the Mac (`PathRef`), so the rules stay in one place.
 */
private val spanRe = Regex("`([^`\\n]{1,400})`")
private val extRe = Regex("""\.[A-Za-z][A-Za-z0-9_-]{0,11}(:\d+(:\d+)?|#L\d+(-L?\d+)?)?:?$""")

/** True when [t] is worth asking the Mac about: no spaces or URL, and a slash or a file extension. */
fun maybePath(t: String): Boolean {
    val s = t.trim()
    if (s.isEmpty() || s.length > 400 || s.any { it.isWhitespace() } || s.contains("://") || s.startsWith("-")) return false
    return s.contains('/') || extRe.containsMatchIn(s)
}

/** The inline code spans of [markdown] that [maybePath] lets through, in order and without repeats. */
fun pathSpans(markdown: String): List<String> {
    if (!markdown.contains('`')) return emptyList()
    return spanRe.findAll(markdown).map { it.groupValues[1].trim() }.filter(::maybePath).distinct().toList()
}
