package dev.meain.dashy

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/** Review and repo browser commands (protocol sections "Review" and "Files"). */

@Serializable
data class RvCommit(
    val id: String = "",
    val commitId: String = "",
    val shortId: String = "",
    val subject: String = "",
    val author: String = "",
    val date: String = "",
    val isWorkingCopy: Boolean = false,
    val state: String = "new",
    val files: Int? = null,
    val done: Int? = null,
)

@Serializable
data class RvRepo(
    val root: String = "",
    val name: String = "",
    val kind: String = "none",
    val error: String? = null,
    val commits: List<RvCommit> = emptyList(),
)

@Serializable data class RvRepoList(val repos: List<RvRepo> = emptyList())

@Serializable
data class RvFile(
    val path: String = "",
    val status: String = "",
    val added: Int = 0,
    val removed: Int = 0,
    val isBinary: Boolean = false,
    val reviewed: Boolean = false,
)

@Serializable data class RvCommitFiles(val commit: String = "", val body: String = "", val files: List<RvFile> = emptyList())

@Serializable data class RvLine(val t: String = " ", val old: Int? = null, val new: Int? = null, val text: String = "")

@Serializable
data class RvDiff(
    val path: String = "",
    val status: String = "",
    val added: Int = 0,
    val removed: Int = 0,
    val isBinary: Boolean = false,
    val reviewed: Boolean = false,
    val truncated: Boolean = false,
    val lines: List<RvLine> = emptyList(),
    /** Asked with ignoreWhitespace: lines that only change whitespace are left out. */
    val ignoresWhitespace: Boolean = false,
    /** Every change in this file is whitespace, so nothing is shown. */
    val whitespaceOnly: Boolean = false,
)

@Serializable
data class CommentAnchor(
    val repo: String? = null,
    val path: String = "",
    val start: Int = 0,
    val end: Int = 0,
    val oldSide: Boolean = false,
    val change: String? = null,
    val commitId: String? = null,
    val subject: String? = null,
    val quoted: List<String> = emptyList(),
)

@Serializable
data class CommentReply(
    @Serializable(LString::class) val id: String = "",
    val author: String = "",
    val text: String = "",
    val date: String = "",
)

@Serializable
data class ReviewComment(
    @Serializable(LString::class) val id: String = "",
    val state: String = "draft",
    val hint: String = "",
    val body: String = "",
    val createdAt: String = "",
    val anchor: CommentAnchor = CommentAnchor(),
    val replies: List<CommentReply> = emptyList(),
)

@Serializable data class CommentList(val comments: List<ReviewComment> = emptyList())

@Serializable data class CommentResult(val comment: ReviewComment? = null)

@Serializable data class SentResult(val sent: Int = 0)

@Serializable data class FsList(val repo: String = "", val files: List<String> = emptyList(), val truncated: Boolean = false)

@Serializable
data class FsFile(
    val path: String = "",
    val size: Long = 0,
    val binary: Boolean = false,
    val tooLarge: Boolean = false,
    val text: String? = null,
    val etag: String? = null,
    val data: String? = null,
)

@Serializable data class SearchHit(val path: String = "", val line: Int = 0, val text: String = "", val ranges: List<List<Int>> = emptyList())

@Serializable
data class FsSearch(val repo: String = "", val hits: List<SearchHit> = emptyList(), val files: Int = 0, val truncated: Boolean = false)

@Serializable data class FsWritten(val etag: String = "")

suspend fun RemoteClient.reviewRepos(agent: String): List<RvRepo> =
    call("review.repos", buildJsonObject { put("agent", agent) }, 30_000).decode<RvRepoList>().repos

suspend fun RemoteClient.reviewCommit(agent: String, repo: String, commit: String): RvCommitFiles =
    call("review.commit", buildJsonObject { put("agent", agent); put("repo", repo); put("commit", commit) }, 30_000).decode()

suspend fun RemoteClient.reviewDiff(agent: String, repo: String, commit: String, path: String, ignoreWhitespace: Boolean = false): RvDiff =
    call("review.diff", buildJsonObject {
        put("agent", agent); put("repo", repo); put("commit", commit); put("path", path)
        if (ignoreWhitespace) put("ignoreWhitespace", true)
    }, 30_000).decode()

/** A file mark, or the whole commit when [path] is null. */
suspend fun RemoteClient.reviewMark(agent: String, repo: String, commit: String, path: String?, reviewed: Boolean) {
    call("review.mark", buildJsonObject {
        put("agent", agent); put("repo", repo); put("commit", commit)
        path?.let { put("path", it) }
        put("reviewed", reviewed)
    }, 30_000)
}

suspend fun RemoteClient.reviewComments(agent: String): List<ReviewComment> =
    call("review.comments", buildJsonObject { put("agent", agent) }).decode<CommentList>().comments

/** [commit] is null for files as they are now (working copy, Files tab). */
suspend fun RemoteClient.reviewComment(
    agent: String, repo: String, commit: String?, path: String, start: Int, end: Int,
    oldSide: Boolean, quoted: List<String>, body: String,
): ReviewComment? =
    call("review.comment", buildJsonObject {
        put("agent", agent); put("repo", repo)
        commit?.let { put("commit", it) }
        put("path", path); put("start", start); put("end", end)
        put("oldSide", oldSide)
        put("quoted", JsonArray(quoted.map { JsonPrimitive(it) }))
        put("body", body)
    }).decode<CommentResult>().comment

suspend fun RemoteClient.reviewCommentEdit(id: String, body: String? = null, resolved: Boolean? = null, reply: String? = null) {
    call("review.comment.edit", buildJsonObject {
        put("id", id)
        body?.let { put("body", it) }
        resolved?.let { put("resolved", it) }
        reply?.let { put("reply", it) }
    })
}

suspend fun RemoteClient.reviewCommentDelete(id: String) {
    call("review.comment.delete", buildJsonObject { put("id", id) })
}

/** Sends the drafts (all of the agent's, or [ids]) and returns how many went. */
suspend fun RemoteClient.reviewSend(agent: String, ids: List<String>? = null): Int =
    call("review.send", buildJsonObject {
        put("agent", agent)
        ids?.let { put("ids", JsonArray(it.map(::JsonPrimitive))) }
    }).decode<SentResult>().sent

suspend fun RemoteClient.fsList(agent: String, repo: String? = null): FsList =
    call("fs.list", buildJsonObject { put("agent", agent); repo?.let { put("repo", it) } }, 30_000).decode()

suspend fun RemoteClient.fsRead(agent: String, repo: String?, path: String, raw: Boolean = false): FsFile =
    call("fs.read", buildJsonObject { put("agent", agent); repo?.let { put("repo", it) }; put("path", path); if (raw) put("raw", true) }, if (raw) 120_000 else 30_000).decode()

suspend fun RemoteClient.fsSearch(agent: String, repo: String?, query: String, caseSensitive: Boolean, regex: Boolean): FsSearch =
    call("fs.search", buildJsonObject {
        put("agent", agent); repo?.let { put("repo", it) }; put("query", query)
        if (caseSensitive) put("case", true)
        if (regex) put("regex", true)
    }, 60_000).decode()

/** An image file anywhere on the Mac (absolute or `~/` path), for markdown images outside the agent's repositories. */
suspend fun RemoteClient.fsImage(path: String): FsFile =
    call("fs.image", buildJsonObject { put("path", path) }, 120_000).decode()

/** A chat code span that is a file: in a repository ([repo] and [path]) or elsewhere on the Mac ([outside], read-only). */
@Serializable
data class ResolvedPath(val repo: String? = null, val path: String = "", val abs: String = "", val line: Int? = null, val outside: Boolean = false)

@Serializable private data class ResolveResult(val resolved: Map<String, ResolvedPath> = emptyMap())

/** Which of [paths] (code spans from a reply) are files, decided by the Mac as its own chat links are. */
suspend fun RemoteClient.fsResolve(agent: String, paths: List<String>): Map<String, ResolvedPath> =
    call("fs.resolve", buildJsonObject { put("agent", agent); put("paths", JsonArray(paths.map(::JsonPrimitive))) }, 30_000).decode<ResolveResult>().resolved

/** A text file anywhere on the Mac, read-only (a chat link to a file outside the agent's repositories). */
suspend fun RemoteClient.fsFile(path: String): FsFile =
    call("fs.file", buildJsonObject { put("path", path) }, 30_000).decode()

suspend fun RemoteClient.fsWrite(agent: String, repo: String?, path: String, text: String, etag: String?): String =
    call("fs.write", buildJsonObject {
        put("agent", agent); repo?.let { put("repo", it) }
        put("path", path); put("text", text)
        etag?.let { put("etag", it) }
    }, 30_000).decode<FsWritten>().etag

/** One file a report refers to by a relative URL, as `fs.asset` returns it (base64 [data], at most 10 MB). */
@Serializable
data class FsAsset(val size: Long = 0, val mime: String = "application/octet-stream", val tooLarge: Boolean = false, val data: String? = null)

/** The file [ref] (a relative URL) names next to the report at [base] (its absolute path on the Mac). */
suspend fun RemoteClient.fsAsset(base: String, ref: String): FsAsset =
    call("fs.asset", buildJsonObject { put("base", base); put("ref", ref) }, 60_000).decode()
