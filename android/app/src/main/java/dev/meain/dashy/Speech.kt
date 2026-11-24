package dev.meain.dashy

import android.content.Context
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

/**
 * An agent message as something to read aloud: code blocks, tables and images are left out (named instead),
 * markdown markers and link targets are dropped, and bare URLs become their host.
 */
fun speechText(markdown: String): String {
    fun inline(spans: List<Span>): String = spans.joinToString("") { s ->
        when (s) {
            is Span.Text -> s.text
            is Span.Bold -> inline(parseInline(s.text))
            is Span.Italic -> inline(parseInline(s.text))
            is Span.Strike -> inline(parseInline(s.text))
            is Span.Code -> s.text
            is Span.Link -> if (s.text == s.url) runCatching { java.net.URI(s.url).host }.getOrNull() ?: "a link" else s.text
        }
    }
    fun blocks(list: List<Block>): List<String> = list.flatMap { b ->
        when (b) {
            is Block.Heading -> listOf(inline(b.spans) + ".")
            is Block.Para -> listOf(inline(b.spans))
            is Block.Bullet -> listOf(inline(b.spans))
            is Block.Task -> listOf((if (b.checked) "Done: " else "To do: ") + inline(b.spans))
            is Block.Quote -> blocks(b.blocks)
            is Block.CodeBlock -> listOf(if (b.lang.equals("mermaid", true)) "(A diagram.)" else "(A code block.)")
            is Block.Table -> listOf("(A table.)")
            is Block.Image -> listOf(if (b.alt.isNotBlank()) "(Image: ${b.alt}.)" else "(An image.)")
            Block.Rule -> emptyList()
        }
    }
    return blocks(parseMarkdown(markdown)).map { it.replace('\n', ' ').trim() }.filter { it.isNotEmpty() }.joinToString("\n")
}

/** Splits text for TextToSpeech, which takes at most [max] characters per utterance: at lines, then sentences, then spaces. */
fun speechChunks(text: String, max: Int): List<String> {
    val out = mutableListOf<String>()
    val cur = StringBuilder()
    fun flush() { if (cur.isNotBlank()) out += cur.toString().trim(); cur.clear() }
    fun add(piece: String, sep: String) {
        if (cur.length + sep.length + piece.length > max) flush()
        if (piece.length <= max) { if (cur.isNotEmpty()) cur.append(sep); cur.append(piece); return }
        // A single piece that is still too long: split it at sentence ends, then hard at spaces.
        val parts = piece.split(Regex("(?<=[.!?])\\s+"))
        if (parts.size > 1) { parts.forEach { add(it, " ") }; return }
        var rest = piece
        while (rest.length > max) {
            val cut = rest.lastIndexOf(' ', max).takeIf { it > 0 } ?: max
            out += rest.substring(0, cut).trim()
            rest = rest.substring(cut).trim()
        }
        if (rest.isNotEmpty()) cur.append(rest)
    }
    text.lines().filter { it.isNotBlank() }.forEach { add(it, "\n") }
    flush()
    return out
}

/** Reads agent messages aloud with the system TextToSpeech; one message at a time, [speaking] while it reads. */
class Speaker(private val ctx: Context) {
    private var tts: TextToSpeech? = null
    private var ready = false
    private var queued: String? = null
    private val _speaking = MutableStateFlow(false)
    val speaking: StateFlow<Boolean> = _speaking

    fun speak(markdown: String) {
        val text = speechText(markdown).ifBlank { return }
        _speaking.value = true
        val t = tts
        if (t == null) {
            queued = text
            tts = TextToSpeech(ctx.applicationContext) { status ->
                ready = status == TextToSpeech.SUCCESS
                if (!ready) { _speaking.value = false; return@TextToSpeech }
                tts?.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                    override fun onStart(id: String?) {}
                    override fun onDone(id: String?) { if (id == LAST) _speaking.value = false }
                    @Deprecated("Deprecated in Java") override fun onError(id: String?) { _speaking.value = false }
                    override fun onStop(id: String?, interrupted: Boolean) { _speaking.value = false }
                })
                queued?.let { q -> queued = null; say(q) }
            }
        } else if (ready) say(text) else queued = text
    }

    private fun say(text: String) {
        val t = tts ?: return
        val chunks = speechChunks(text, TextToSpeech.getMaxSpeechInputLength() - 1)
        chunks.forEachIndexed { i, c ->
            t.speak(c, if (i == 0) TextToSpeech.QUEUE_FLUSH else TextToSpeech.QUEUE_ADD, null, if (i == chunks.lastIndex) LAST else "part$i")
        }
        if (chunks.isEmpty()) _speaking.value = false
    }

    fun stop() {
        queued = null
        tts?.stop()
        _speaking.value = false
    }

    private companion object {
        const val LAST = "dashy-last"
    }
}
