package dev.meain.dashy.ui

import android.app.Application
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import dev.meain.dashy.DashyApp
import dev.meain.dashy.FsFile
import dev.meain.dashy.ReviewComment
import dev.meain.dashy.RvCommit
import dev.meain.dashy.RvCommitFiles
import dev.meain.dashy.RvDiff
import dev.meain.dashy.RvRepo
import dev.meain.dashy.fsAsset
import dev.meain.dashy.fsFile
import dev.meain.dashy.fsImage
import dev.meain.dashy.fsList
import dev.meain.dashy.fsRead
import dev.meain.dashy.fsSearch
import dev.meain.dashy.FsSearch
import dev.meain.dashy.fsWrite
import dev.meain.dashy.nextCommit
import dev.meain.dashy.nextUnreviewed
import dev.meain.dashy.reviewComment
import dev.meain.dashy.reviewCommentDelete
import dev.meain.dashy.reviewCommentEdit
import dev.meain.dashy.reviewComments
import dev.meain.dashy.reviewCommit
import dev.meain.dashy.reviewDiff
import dev.meain.dashy.reviewMark
import dev.meain.dashy.reviewRepos
import dev.meain.dashy.reviewSend
import dev.meain.dashy.withReviewed
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.launch

/** State and actions for the Review screen, the comments list and the repo browser of one agent. */
class ReviewViewModel(app: Application) : AndroidViewModel(app) {
    private val client = (app as DashyApp).client

    private val _messages = MutableSharedFlow<String>(extraBufferCapacity = 8)
    val messages: SharedFlow<String> = _messages
    private fun say(m: String?) { _messages.tryEmit(m ?: "Something went wrong") }

    var agent by mutableStateOf<String?>(null); private set

    fun toast(m: String) = say(m)

    // Comments (shared by every screen here)
    var comments by mutableStateOf<List<ReviewComment>>(emptyList()); private set
    var commentsLoaded by mutableStateOf(false); private set

    // Review
    var repos by mutableStateOf<List<RvRepo>>(emptyList()); private set
    var reposLoading by mutableStateOf(false); private set
    var repoRoot by mutableStateOf<String?>(null); private set
    var commit by mutableStateOf<RvCommit?>(null); private set
    var commitFiles by mutableStateOf<RvCommitFiles?>(null); private set
    var commitLoading by mutableStateOf(false); private set
    var diffPath by mutableStateOf<String?>(null); private set
    var diff by mutableStateOf<RvDiff?>(null); private set
    var diffLoading by mutableStateOf(false); private set
    var marking by mutableStateOf(false); private set
    /** The diff's ⋯ menu: leave out whitespace-only changes (the Mac re-diffs with `-w`); kept across files. */
    var ignoreWhitespace by mutableStateOf(false); private set

    fun changeIgnoreWhitespace(on: Boolean) {
        if (ignoreWhitespace == on) return
        ignoreWhitespace = on
        diffPath?.let { openFile(it) }
    }

    val repo: RvRepo? get() = repos.firstOrNull { it.root == repoRoot } ?: repos.firstOrNull()

    fun attach(id: String) {
        if (agent == id) return
        agent = id
        repos = emptyList(); repoRoot = null; commit = null; commitFiles = null; diffPath = null; diff = null
        comments = emptyList(); commentsLoaded = false
        tree = emptyList(); treeLoaded = false; openPath = null; openFile = null
        editing = false; draft = ""
        refreshComments()
    }

    fun refreshComments(done: (List<ReviewComment>) -> Unit = {}) {
        val id = agent ?: return
        viewModelScope.launch {
            try {
                comments = client.reviewComments(id)
                commentsLoaded = true
                done(comments)
            } catch (e: Exception) {
                say(e.message)
            }
        }
    }

    // Repositories and commits

    fun loadRepos() {
        val id = agent ?: return
        reposLoading = true
        viewModelScope.launch {
            try {
                repos = client.reviewRepos(id)
                if (repos.none { it.root == repoRoot }) repoRoot = repos.firstOrNull()?.root
            } catch (e: Exception) {
                say(e.message)
            }
            reposLoading = false
        }
    }

    fun selectRepo(root: String) {
        repoRoot = root
        closeCommit()
    }

    /** Reloads the commit list quietly, e.g. after a mark changed the counts. */
    private suspend fun reloadRepos() {
        val id = agent ?: return
        runCatching { client.reviewRepos(id) }.onSuccess { repos = it }
    }

    fun openCommit(c: RvCommit, thenFile: Boolean = false) {
        val id = agent ?: return
        val root = repo?.root ?: return
        commit = c
        commitFiles = null
        diffPath = null; diff = null
        commitLoading = true
        viewModelScope.launch {
            try {
                val files = client.reviewCommit(id, root, c.id)
                if (commit?.id == c.id) {
                    commitFiles = files
                    if (thenFile) (files.files.firstOrNull { !it.reviewed } ?: files.files.firstOrNull())?.let { openFile(it.path) }
                }
            } catch (e: Exception) {
                say(e.message)
            }
            commitLoading = false
        }
    }

    fun closeCommit() {
        commit = null; commitFiles = null; diffPath = null; diff = null
    }

    fun openFile(path: String) {
        val id = agent ?: return
        val root = repo?.root ?: return
        val c = commit ?: return
        diffPath = path
        diff = null
        diffLoading = true
        viewModelScope.launch {
            try {
                val d = client.reviewDiff(id, root, c.id, path, ignoreWhitespace)
                if (diffPath == path) diff = d
            } catch (e: Exception) {
                say(e.message)
            }
            if (diffPath == path) diffLoading = false
        }
    }

    fun closeDiff() {
        diffPath = null; diff = null
        refreshComments()
    }

    /** Marks the open file reviewed, then moves on: next unreviewed file, else the next commit's first file. */
    fun markAndAdvance() {
        if (marking || diffLoading) return
        val id = agent ?: return
        val root = repo?.root ?: return
        val c = commit ?: return
        val path = diffPath ?: return
        val files = commitFiles ?: return
        marking = true
        viewModelScope.launch {
            try {
                client.reviewMark(id, root, c.id, path, true)
            } catch (e: Exception) {
                return@launch say(e.message)
            }
            val updated = files.copy(files = withReviewed(files.files, path))
            commitFiles = updated
            val next = nextUnreviewed(updated.files, path)
            if (next != null) openFile(next.path)
            else {
                val nc = nextCommit(repo?.commits.orEmpty(), c.id)
                reloadRepos()
                if (nc != null) {
                    say("Commit done, next: ${nc.subject.ifBlank { nc.shortId }}")
                    openCommit(repo?.commits?.firstOrNull { it.id == nc.id } ?: nc, thenFile = true)
                } else {
                    say("Everything is reviewed")
                    closeDiff()
                }
            }
        }.invokeOnCompletion { marking = false }
    }

    fun unmarkFile(path: String) {
        val id = agent ?: return
        val root = repo?.root ?: return
        val c = commit ?: return
        val files = commitFiles ?: return
        viewModelScope.launch {
            try {
                client.reviewMark(id, root, c.id, path, false)
                commitFiles = files.copy(files = withReviewed(files.files, path, false))
                diff = diff?.copy(reviewed = false)
                reloadRepos()
            } catch (e: Exception) {
                say(e.message)
            }
        }
    }

    fun markCommit(reviewed: Boolean) {
        val id = agent ?: return
        val root = repo?.root ?: return
        val c = commit ?: return
        viewModelScope.launch {
            try {
                client.reviewMark(id, root, c.id, null, reviewed)
                commitFiles = commitFiles?.let { f -> f.copy(files = f.files.map { it.copy(reviewed = reviewed) }) }
                reloadRepos()
                commit = repo?.commits?.firstOrNull { it.id == c.id } ?: c
            } catch (e: Exception) {
                say(e.message)
            }
        }
    }

    // Comments

    /** [commitId] null anchors to the file as it is now. */
    fun addComment(
        path: String, commitId: String?, repoRoot: String?, start: Int, end: Int, oldSide: Boolean,
        quoted: List<String>, body: String, done: (Boolean) -> Unit,
    ) {
        val id = agent ?: return done(false)
        val root = repoRoot ?: repo?.root ?: return done(false)
        viewModelScope.launch {
            try {
                val c = client.reviewComment(id, root, commitId, path, start, end, oldSide, quoted, body)
                if (c != null) comments = comments + c
                done(true)
            } catch (e: Exception) {
                say(e.message)
                done(false)
            }
        }
    }

    fun editComment(id: String, body: String? = null, resolved: Boolean? = null, reply: String? = null) {
        viewModelScope.launch {
            try {
                client.reviewCommentEdit(id, body, resolved, reply)
                refreshComments()
            } catch (e: Exception) {
                say(e.message)
            }
        }
    }

    fun deleteComment(id: String) {
        viewModelScope.launch {
            try {
                client.reviewCommentDelete(id)
                comments = comments.filter { it.id != id }
            } catch (e: Exception) {
                say(e.message)
            }
        }
    }

    fun sendDrafts(ids: List<String>, done: (Int) -> Unit) {
        val id = agent ?: return
        viewModelScope.launch {
            try {
                val n = client.reviewSend(id, ids)
                say("Sent $n comment${if (n == 1) "" else "s"}")
                refreshComments()
                done(n)
            } catch (e: Exception) {
                say(e.message)
            }
        }
    }

    // Repo browser

    var tree by mutableStateOf<List<String>>(emptyList()); private set
    var treeTruncated by mutableStateOf(false); private set
    var treeLoaded by mutableStateOf(false); private set
    var treeRoot by mutableStateOf<String?>(null); private set
    var openPath by mutableStateOf<String?>(null); private set
    var openFile by mutableStateOf<FsFile?>(null); private set
    var fileLoading by mutableStateOf(false); private set

    /** The file browser's search box: file names, or with [contentMode] the text inside files (ripgrep on the Mac). */
    var query by mutableStateOf("")
    var contentMode by mutableStateOf(false)
    var searchCase by mutableStateOf(false)
    var searchRegex by mutableStateOf(false)
    var searchResult by mutableStateOf<FsSearch?>(null); private set
    var searching by mutableStateOf(false); private set
    /** The line to show when the open file came from a content hit. */
    var openLine by mutableStateOf<Int?>(null)
    private var searchJob: kotlinx.coroutines.Job? = null

    /** Runs (or, when the query is blank or the mode is off, clears) the content search; a newer call replaces an older one. */
    fun runSearch() {
        searchJob?.cancel()
        val id = agent
        val q = query.trim()
        if (!contentMode || q.isEmpty() || id == null) { searchResult = null; searching = false; return }
        searching = true
        searchJob = viewModelScope.launch {
            try {
                searchResult = client.fsSearch(id, treeRoot, q, searchCase, searchRegex)
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Exception) {
                searchResult = null
                say(e.message)
            }
            searching = false
        }
    }

    /** Opens a content hit's file at its line. */
    fun openHit(path: String, line: Int) { openLine = line; openBrowserFile(path) }

    /** Editor state lives here so rotation and navigation keep it. */
    var editing by mutableStateOf(false)
    var draft by mutableStateOf("")

    fun loadTree(root: String? = null) {
        val id = agent ?: return
        treeLoaded = false
        viewModelScope.launch {
            try {
                val r = client.fsList(id, root)
                tree = r.files
                treeTruncated = r.truncated
                treeRoot = r.repo.ifBlank { root }
            } catch (e: Exception) {
                say(e.message)
            }
            treeLoaded = true
        }
    }

    /**
     * Opens a file by its absolute path on the Mac without listing the folder (a big project's tree takes long).
     * The repository is the deepest one that holds the path; editing, saving and comments then work as in Browse.
     */
    fun openAbsoluteFile(abs: String) {
        val id = agent ?: return
        fileLoading = true
        viewModelScope.launch {
            val found = runCatching { client.reviewRepos(id) }.getOrNull().orEmpty()
                .filter { abs.startsWith(it.root.trimEnd('/') + "/") }.maxByOrNull { it.root.length }
            if (found == null) {
                fileLoading = false
                say("The file is outside the agent's repositories")
                return@launch
            }
            treeRoot = found.root
            openBrowserFile(abs.removePrefix(found.root.trimEnd('/') + "/"))
        }
    }

    /** True while the open file is one outside the agent's repositories (a chat link): read-only, no comments. */
    var outside by mutableStateOf(false); private set

    /** Opens [path] of [repo], which the Mac already resolved for a chat link. */
    fun openInRepo(repo: String, path: String) {
        outside = false
        treeRoot = repo
        openBrowserFile(path)
    }

    /** Opens a file outside the repositories read-only: an image through `fs.image`, anything else as text. */
    fun openOutsideFile(abs: String) {
        outside = true
        openPath = abs
        openFile = null
        fileLoading = true
        viewModelScope.launch {
            try {
                val f = if (isImagePath(abs)) client.fsImage(abs) else client.fsFile(abs)
                if (openPath == abs) openFile = f
            } catch (e: Exception) {
                say(e.message)
            }
            if (openPath == abs) fileLoading = false
        }
    }

    /** The report's absolute path on the Mac, which `fs.asset` resolves its relative files against; null if unknown. */
    fun reportBase(path: String): String? =
        if (outside) path.takeIf { it.startsWith("/") || it.startsWith("~/") } else treeRoot?.let { it.trimEnd('/') + "/" + path }

    suspend fun fetchAsset(base: String, ref: String) = client.fsAsset(base, ref)

    fun openBrowserFile(path: String) {
        val id = agent ?: return
        openPath = path
        openFile = null
        fileLoading = true
        viewModelScope.launch {
            try {
                val f = client.fsRead(id, treeRoot, path, raw = isImagePath(path))
                if (openPath == path) openFile = f
            } catch (e: Exception) {
                say(e.message)
            }
            if (openPath == path) fileLoading = false
        }
    }

    /** Fetches the bytes (any type, up to 8 MB) and passes them to [then] on the main thread. */
    fun fetchRaw(path: String, then: (ByteArray) -> Unit) {
        val id = agent ?: return
        toast("Fetching…")
        viewModelScope.launch {
            try {
                val f = client.fsRead(id, treeRoot, path, raw = true)
                val b = fileBytes(f)
                if (b == null) say(if (f.tooLarge) "Too large to open (limit 8 MB)." else "Could not read the file.") else then(b)
            } catch (e: Exception) {
                say(e.message)
            }
        }
    }

    fun closeBrowserFile() {
        outside = false
        openLine = null
        openPath = null; openFile = null
        editing = false; draft = ""
        refreshComments()
    }

    /** Re-reads the file for a fresh etag, then writes [text] over whatever is on the Mac now. */
    fun overwriteFile(text: String, done: (String?) -> Unit) {
        val id = agent ?: return
        val path = openPath ?: return
        viewModelScope.launch {
            try {
                val fresh = client.fsRead(id, treeRoot, path)
                if (openPath != path) return@launch
                openFile = fresh
            } catch (e: Exception) {
                return@launch done(e.message ?: "Could not re-read the file")
            }
            saveFile(text, done)
        }
    }

    /** [done] gets null on success or the error text (the "changed on the Mac" case needs a Reload). */
    fun saveFile(text: String, done: (String?) -> Unit) {
        val id = agent ?: return
        val path = openPath ?: return
        val f = openFile ?: return
        viewModelScope.launch {
            try {
                val etag = client.fsWrite(id, treeRoot, path, text, f.etag)
                openFile = f.copy(text = text, etag = etag, size = text.toByteArray().size.toLong())
                done(null)
            } catch (e: Exception) {
                done(e.message ?: "Could not save")
            }
        }
    }
}
