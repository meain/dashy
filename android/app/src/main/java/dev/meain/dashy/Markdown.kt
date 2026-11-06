package dev.meain.dashy

/** Tiny markdown model: headings, paragraphs, bullets, fenced code; inline bold, italic, code, links. */
sealed interface Span {
    data class Text(val text: String) : Span
    data class Bold(val text: String) : Span
    data class Italic(val text: String) : Span
    data class Code(val text: String) : Span
    data class Link(val text: String, val url: String) : Span
}

sealed interface Block {
    data class Heading(val level: Int, val spans: List<Span>) : Block
    data class Para(val spans: List<Span>) : Block
    data class Bullet(val indent: Int, val marker: String, val spans: List<Span>) : Block
    data class CodeBlock(val lang: String, val text: String) : Block
    data class Table(val header: List<List<Span>>, val rows: List<List<List<Span>>>) : Block
}

private val headingRe = Regex("""^(#{1,6})\s+(.*)$""")
private val bulletRe = Regex("""^(\s*)([-*+]|\d+[.)])\s+(.*)$""")
private val fenceRe = Regex("""^\s*```\s*([\w+-]*)\s*$""")

fun parseMarkdown(src: String): List<Block> {
    val out = mutableListOf<Block>()
    val para = mutableListOf<String>()
    fun flush() {
        if (para.isNotEmpty()) out += Block.Para(parseInline(para.joinToString("\n")))
        para.clear()
    }
    val lines = src.replace("\r\n", "\n").split("\n")
    var i = 0
    while (i < lines.size) {
        val line = lines[i]
        val fence = fenceRe.matchEntire(line)
        if (fence != null) {
            flush()
            val body = mutableListOf<String>()
            i++
            while (i < lines.size && lines[i].trim() != "```") {
                body += lines[i]
                i++
            }
            out += Block.CodeBlock(fence.groupValues[1], body.joinToString("\n"))
            i++ // closing fence (or end of input while streaming)
            continue
        }
        if (isTableRow(line) && i + 1 < lines.size && isTableSep(lines[i + 1])) {
            flush()
            val header = splitRow(line).map { parseInline(it) }
            val rows = mutableListOf<List<List<Span>>>()
            i += 2
            while (i < lines.size && isTableRow(lines[i])) {
                val cells = splitRow(lines[i]).map { parseInline(it) }
                rows += List(header.size) { cells.getOrElse(it) { emptyList() } }
                i++
            }
            out += Block.Table(header, rows)
            continue
        }
        val h = headingRe.matchEntire(line)
        val b = bulletRe.matchEntire(line)
        when {
            line.isBlank() -> flush()
            h != null -> {
                flush()
                out += Block.Heading(h.groupValues[1].length, parseInline(h.groupValues[2].trim()))
            }
            b != null -> {
                flush()
                val marker = b.groupValues[2].let { if (it[0].isDigit()) it else "•" }
                out += Block.Bullet(b.groupValues[1].length / 2, marker, parseInline(b.groupValues[3]))
            }
            else -> para += line
        }
        i++
    }
    flush()
    return out
}

private fun isTableRow(l: String) = l.contains('|') && l.isNotBlank()
private fun isTableSep(l: String) = l.contains('-') && l.trim().trim('|').split('|').all { it.trim().matches(Regex(":?-{1,}:?")) }
private fun splitRow(l: String): List<String> = l.trim().removePrefix("|").removeSuffix("|").split(Regex("(?<!\\\\)\\|")).map { it.trim().replace("\\|", "|") }

private val urlRe = Regex("""https?://[^\s<>()\[\]]+[^\s<>()\[\].,;:!?'"]""")

fun parseInline(s: String): List<Span> {
    val out = mutableListOf<Span>()
    val buf = StringBuilder()
    fun text() {
        if (buf.isNotEmpty()) {
            addTextWithUrls(buf.toString(), out)
            buf.clear()
        }
    }
    var i = 0
    while (i < s.length) {
        val c = s[i]
        when {
            c == '`' -> {
                val end = s.indexOf('`', i + 1)
                if (end > i) {
                    text(); out += Span.Code(s.substring(i + 1, end)); i = end + 1; continue
                }
            }
            s.startsWith("**", i) -> {
                val end = s.indexOf("**", i + 2)
                if (end > i + 2) {
                    text(); out += Span.Bold(s.substring(i + 2, end)); i = end + 2; continue
                }
            }
            (c == '*' || c == '_') && i + 1 < s.length && !s[i + 1].isWhitespace() &&
                (i == 0 || !s[i - 1].isLetterOrDigit()) -> {
                val end = s.indexOf(c, i + 1)
                if (end > i + 1 && !s[end - 1].isWhitespace() && (end + 1 >= s.length || !s[end + 1].isLetterOrDigit())) {
                    text(); out += Span.Italic(s.substring(i + 1, end)); i = end + 1; continue
                }
            }
            c == 'h' && (i == 0 || !s[i - 1].isLetterOrDigit()) && urlRe.matchAt(s, i) != null -> {
                // A bare URL is taken whole, so `_` or `*` inside it can't start emphasis.
                val m = urlRe.matchAt(s, i)!!
                text(); out += Span.Link(m.value, m.value); i += m.value.length; continue
            }
            c == '[' -> {
                val close = s.indexOf("](", i + 1)
                val end = if (close > 0) closingParen(s, close + 2) else -1
                if (close > 0 && end > 0 && !s.substring(i + 1, close).contains('\n')) {
                    text()
                    out += Span.Link(s.substring(i + 1, close), s.substring(close + 2, end))
                    i = end + 1; continue
                }
            }
        }
        buf.append(c)
        i++
    }
    text()
    return out
}

/** Index of the `)` that closes a link target starting at [from], allowing balanced parentheses in the URL. */
private fun closingParen(s: String, from: Int): Int {
    var depth = 0
    for (j in from until s.length) when (s[j]) {
        '(' -> depth++
        ')' -> if (depth == 0) return j else depth--
        '\n' -> return -1
    }
    return -1
}

private fun addTextWithUrls(t: String, out: MutableList<Span>) {
    var last = 0
    for (m in urlRe.findAll(t)) {
        if (m.range.first > last) out += Span.Text(t.substring(last, m.range.first))
        out += Span.Link(m.value, m.value)
        last = m.range.last + 1
    }
    if (last < t.length) out += Span.Text(t.substring(last))
}
