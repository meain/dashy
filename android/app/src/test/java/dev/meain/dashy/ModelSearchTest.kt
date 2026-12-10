package dev.meain.dashy

import dev.meain.dashy.ui.modelMatches
import dev.meain.dashy.ui.modelSections
import dev.meain.dashy.ui.modelVendor
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ModelSearchTest {
    private val all = listOf(
        ValueName("default", "Default"),
        ValueName("openai/gpt-5.4", "OpenAI/GPT-5.4"), ValueName("openai/gpt-5.4-fast", "OpenAI/GPT-5.4 Fast"),
        ValueName("anthropic/claude-opus-4.5", "Anthropic/Claude Opus 4.5"),
        ValueName("openrouter/anthropic/claude-opus-4.5", "OpenRouter/Anthropic: Claude Opus 4.5"),
        ValueName("plain", "Plain"),
    )

    @Test fun vendorComesFromTheNameThenTheId() {
        assertEquals("OpenAI", modelVendor(all[1]))
        assertEquals("a", modelVendor(ValueName("a/b", "no slash")))
        assertEquals("Other", modelVendor(all[5]))
    }

    @Test fun searchMatchesWordsInAnyOrder() {
        assertTrue(modelMatches(all[2], "gpt 5 fast"))
        assertTrue(modelMatches(all[2], "fast openai"))
        assertTrue(modelMatches(all[3], "opus 4.5"))
        assertFalse(modelMatches(all[1], "opus"))
    }

    @Test fun emptyQueryShowsDefaultStarredRecentThenVendors() {
        val s = modelSections(all, "", listOf("openai/gpt-5.4-fast"), listOf("anthropic/claude-opus-4.5", "openai/gpt-5.4-fast"), "anthropic/claude-opus-4.5")
        assertEquals(listOf("default", "starred", "recent", "v:Anthropic", "v:OpenAI", "v:OpenRouter", "v:Other"), s.map { it.id })
        assertEquals(listOf("anthropic/claude-opus-4.5"), s.first { it.id == "recent" }.rows.map { it.value })
        assertEquals("Claude Opus 4.5", s.first { it.id == "v:Anthropic" }.rows.first().title)
    }

    @Test fun aQueryFiltersAndDropsRecents() {
        val s = modelSections(all, "opus", emptyList(), listOf("openai/gpt-5.4"), "")
        assertEquals(listOf("v:Anthropic", "v:OpenRouter"), s.map { it.id })
    }
}
