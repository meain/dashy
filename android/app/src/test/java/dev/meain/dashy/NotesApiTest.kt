package dev.meain.dashy

import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Test

class NotesApiTest {
    @Test fun decodesTheMacsNoteList() {
        val json = """{"notes":[{"id":"a1","title":"Groceries","language":"md","preview":"- milk","chars":6,"modified":"2026-11-06T10:00:00Z","pinned":true,"extra":1},{"id":"b2","title":"q.kql","language":"kql"}]}"""
        val list = Json.parseToJsonElement(json).decode<NoteList>().notes
        assertEquals(listOf("a1", "b2"), list.map { it.id })
        assertEquals(true, list[0].pinned)
        assertEquals("kql", list[1].language)
        assertEquals(false, list[1].pinned)
    }

    @Test fun pinnedNotesComeFirstAndKeepTheirOrder() {
        val a = NoteItem(id = "a")
        val b = NoteItem(id = "b", pinned = true)
        val c = NoteItem(id = "c")
        val d = NoteItem(id = "d", pinned = true)
        assertEquals(listOf("b", "d", "a", "c"), orderNotes(listOf(a, b, c, d)).map { it.id })
    }
}
