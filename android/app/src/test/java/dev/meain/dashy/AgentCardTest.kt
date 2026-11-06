package dev.meain.dashy

import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class AgentCardTest {
    @Test fun readsTheLastExchangeFromTheMac() {
        val json = """{"agents":[{"id":"a","title":"T","state":"working","lastUser":"Fix the crash","lastMessage":"Done.","context":0.28,"cost":0.5}]}"""
        val card = parseAgents(Json.parseToJsonElement(json) as kotlinx.serialization.json.JsonObject).single()
        assertEquals("Fix the crash", card.lastUser)
        assertEquals("Done.", card.lastMessage)
    }

    @Test fun anOlderMacWithoutItStillWorks() {
        val json = """{"agents":[{"id":"a","title":"T"}]}"""
        val card = parseAgents(Json.parseToJsonElement(json) as kotlinx.serialization.json.JsonObject).single()
        assertNull(card.lastUser)
    }
}
