package dev.meain.dashy

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/** The Mac's scratch notes (`notes`, `note.read`, `note.add`, `note.edit`, `note.rm`, `note.pin`). */
@Serializable
data class NoteItem(
    val id: String = "",
    val title: String = "",
    val language: String = "md",
    val preview: String = "",
    val chars: Int = 0,
    val modified: String = "",
    val pinned: Boolean = false,
    /** The note's tab was closed on the Mac. */
    val archived: Boolean = false,
    val text: String = "",
)

@Serializable data class NoteList(val notes: List<NoteItem> = emptyList())

/** [archived] picks one list: the notes still open, or the ones whose tab was closed. */
suspend fun RemoteClient.notes(query: String = "", archived: Boolean = false): List<NoteItem> =
    call("notes", buildJsonObject { if (query.isNotBlank()) put("query", query); put("state", if (archived) "archived" else "active") }).decode<NoteList>().notes

suspend fun RemoteClient.archiveNote(id: String, on: Boolean) {
    call("note.archive", buildJsonObject { put("id", id); put("on", on) })
}

suspend fun RemoteClient.readNote(id: String): NoteItem = call("note.read", buildJsonObject { put("id", id) }).decode()

suspend fun RemoteClient.addNote(text: String, language: String = "md"): NoteItem =
    call("note.add", buildJsonObject { put("text", text); put("language", language) }).decode()

suspend fun RemoteClient.editNote(id: String, text: String) {
    call("note.edit", buildJsonObject { put("id", id); put("text", text) })
}

suspend fun RemoteClient.removeNote(id: String) {
    call("note.rm", buildJsonObject { put("id", id) })
}

suspend fun RemoteClient.pinNote(id: String, on: Boolean) {
    call("note.pin", buildJsonObject { put("id", id); put("on", on) })
}

/** Pinned notes first, the rest in the order the Mac sent them (newest edit first). */
fun orderNotes(list: List<NoteItem>): List<NoteItem> = list.filter { it.pinned } + list.filter { !it.pinned }
