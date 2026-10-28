package dev.meain.dashy

import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/** Typed wrappers over the remote commands added after the first protocol cut. */

suspend fun RemoteClient.archivedAgents(): List<AgentCard> =
    parseAgents(call("agents", buildJsonObject { put("archived", true) }))

suspend fun RemoteClient.schedules(): List<Schedule> = call("schedules").decode<ScheduleList>().schedules

/** [action] is "pause", "resume" or "run". */
suspend fun RemoteClient.scheduleAction(name: String, action: String) {
    call("schedule", buildJsonObject { put("name", name); put("action", action) })
}

suspend fun RemoteClient.files(agent: String): List<FileChange> =
    call("files", buildJsonObject { put("agent", agent) }).decode<FileList>().files

suspend fun RemoteClient.diff(agent: String, path: String): Diff =
    call("diff", buildJsonObject { put("agent", agent); put("path", path) }).decode()

suspend fun RemoteClient.stopProcess(agent: String, id: String) {
    call("stop-process", buildJsonObject { put("agent", agent); put("id", id) })
}

suspend fun RemoteClient.setOption(agent: String, option: String, value: String): AgentCard? =
    call("set", buildJsonObject { put("agent", agent); put("option", option); put("value", value) })
        .decode<AgentResult>().agent

suspend fun RemoteClient.quickReplies(): List<QuickReply> = call("quick-replies").decode<QuickReplyList>().replies
