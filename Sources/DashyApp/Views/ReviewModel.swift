import AppKit
import DashyCore
import Foundation
import Observation

/// One directory under review: a repository (or a plain directory) the agent worked in.
@MainActor
@Observable
final class RepoReview: Identifiable {
    nonisolated let root: String
    let vcs: (any VCS)?
    /// Added by hand, so it can be removed again.
    let manual: Bool
    /// Oldest first, so reviewing goes down the list. Includes the working copy when it has changes.
    var commits: [Commit] = [] { didSet { version += 1 } }
    /// Diffs by `key(_:)`, loaded when a commit is shown (or in the background for the counters).
    var diffs: [String: [FileDiff]] = [:] {
        didSet {
            version += 1
            fingerprints.update(old: oldValue, new: diffs)
        }
    }
    /// The files' fingerprints, worked out once when a diff is stored (reads happen on every render).
    @ObservationIgnored private(set) var fingerprints = DiffFingerprints()
    /// The same diffs with whitespace-only changes left out, by `key(_:)`; loaded only while Review ignores
    /// whitespace. Marks and fingerprints always come from `diffs`.
    var wsDiffs: [String: [FileDiff]] = [:] { didSet { version += 1 } }
    /// `wsDiffs` lined up with `diffs` (one entry per file of the full diff), kept until either changes.
    @ObservationIgnored private var wsAligned: [String: (full: [FileDiff], ws: [FileDiff], files: [FileDiff?])] = [:]

    /// For each file of `files` (the full diff stored under `key`), its whitespace-ignoring version: nil when that
    /// isn't loaded yet; a copy with no hunks when only whitespace changed (git leaves such a file out, jj keeps
    /// it with no hunks).
    func wsFiles(_ key: String, full files: [FileDiff]) -> [FileDiff]? {
        guard let ws = wsDiffs[key] else { return nil }
        if let a = wsAligned[key], a.full == files, a.ws == ws { return a.files.map { $0! } }
        var byPath: [String: FileDiff] = [:]
        for f in ws where byPath[f.path] == nil { byPath[f.path] = f }
        let aligned: [FileDiff?] = files.map { f in
            if var w = byPath[f.path] {
                // The full diff's status and modes stay (a rename, a mode change), only the lines differ.
                w.status = f.status; w.oldPath = f.oldPath; w.oldMode = f.oldMode; w.newMode = f.newMode; w.isBinary = f.isBinary
                return w
            }
            var w = f
            w.hunks = []
            return w
        }
        wsAligned[key] = (files, ws, aligned)
        return aligned.map { $0! }
    }
    /// Recent commits at and behind the workspace base (oldest first), shown dimmed under the session's commits so the
    /// rail is never empty. Browsable like any commit but left out of the review counters.
    var history: [Commit] = [] { didSet { version += 1 } }
    var historyLimit = 6
    /// History first, then the session's commits: everything a scope can point at.
    var browsable: [Commit] { history + commits }
    /// Repo-relative paths of changed files that are generated (lockfiles, codegen), found as diffs load.
    var generated: Set<String> = [] { didSet { version += 1 } }
    /// The turn that produced each commit (by commit id), worked out when the commits load so rows don't read the
    /// transcript on every render.
    var turns: [String: Int] = [:]
    /// Bumped when anything the file tree is built from changes, so the tree can be kept between renders.
    @ObservationIgnored private(set) var version = 0

    /// Reads what the file tree is built from (so a view computing the tree observes it) and returns its version.
    func treeVersion() -> Int {
        _ = commits; _ = history; _ = diffs; _ = generated; _ = wsDiffs
        return version
    }
    var error: ReviewError?
    nonisolated var id: String { root }
    var name: String { (root as NSString).lastPathComponent }
    /// Rebuilt from the agent's tool calls because there's no repository.
    var isPartial: Bool { vcs == nil }

    init(root: String, vcs: (any VCS)?, manual: Bool) {
        self.root = root
        self.vcs = vcs
        self.manual = manual
    }

    /// The commit id changes on amend, so a rewritten commit is loaded again.
    func key(_ c: Commit) -> String { c.id + "@" + c.commitId }
    func files(_ c: Commit) -> [FileDiff]? { diffs[key(c)] }
}

/// A failure to show: one short line (the meaningful line of a command's stderr), with the full text for a tooltip.
struct ReviewError: Equatable {
    var text: String
    var detail: String

    init(_ text: String, detail: String? = nil) {
        self.text = text
        self.detail = detail ?? text
    }

    init(_ error: Error) {
        self.init(ShellError.brief(error), detail: "\(error)")
    }
}

/// One file in one commit: the unit that gets a reviewed mark and comments.
struct ReviewEntry: Identifiable {
    let repo: RepoReview
    let commit: Commit
    /// The diff as shown: with whitespace-only changes left out while Review ignores whitespace.
    let file: FileDiff
    /// Always of the full diff, whitespace included, so a mark means the same in both modes.
    let fingerprint: String
    /// `file` is the whitespace-ignoring version (the toggle is on and that diff has loaded).
    var ignoresWhitespace = false
    /// Whitespace is ignored and it was the only change in this file.
    var whitespaceOnly = false
    var id: String { "\(repo.root)|\(commit.id)|\(file.path)" }
    let kind: VCSKind?
    /// The `change` of a mark or a comment on this entry. jj's working copy has its change id, so both stay with
    /// the change once it is committed; git's working copy has none.
    var change: String { ReviewKeys.markChange(commit, kind: kind) }
    var commentChange: String? { ReviewKeys.commentChange(commit, kind: kind) }
    /// Whether a comment belongs on this entry's diff (anchors without a change show on the working copy).
    func shows(_ c: ReviewComment, primaryRoot: String) -> Bool {
        (c.anchor.repoRoot ?? primaryRoot) == repo.root && c.anchor.path == file.path && ReviewKeys.shows(c.anchor.change, on: commit, kind: kind)
    }
}

struct FileRef: Hashable {
    var repo: String
    var path: String
}

/// A file in the tree, with every commit in scope that touches it.
struct TreeFile: Identifiable {
    let ref: FileRef
    let entries: [ReviewEntry]
    var id: FileRef { ref }
}

enum ReviewScope: Equatable {
    case all
    /// Commits of one repo, oldest first.
    case commits(repo: String, ids: [String])
}

enum ReviewMarkState { case new, partial, reviewed, changed }

/// State behind the review screen for one agent: every directory it touched, the commits in each,
/// what has been reviewed, and the comments.
@MainActor
@Observable
final class ReviewState {
    let agent: AgentSession
    let store: AgentStore

    var repos: [RepoReview] = []
    var scope: ReviewScope = .all
    var currentFile: FileRef?
    var loading = false
    /// Stays until dismissed, retried or the next reload.
    var error: ReviewError?
    /// Single-file keyboard mode.
    var stepper = false
    var railCollapsed = false
    /// Pane widths the user dragged to, kept across openings and launches (shared by every agent).
    var railWidth: CGFloat = ReviewState.savedWidth("reviewRailWidth", 230) {
        didSet { UserDefaults.standard.set(Double(railWidth), forKey: "reviewRailWidth") }
    }
    /// Width of the Files tab's tree, and of the comments panel beside a file.
    var treeWidth: CGFloat = ReviewState.savedWidth("filesTreeWidth", 300) {
        didSet { UserDefaults.standard.set(Double(treeWidth), forKey: "filesTreeWidth") }
    }
    var commentsPanelWidth: CGFloat = ReviewState.savedWidth("filesCommentsWidth", 300) {
        didSet { UserDefaults.standard.set(Double(commentsPanelWidth), forKey: "filesCommentsWidth") }
    }
    /// Height of the file list under the commits in the rail.
    var filesHeight: CGFloat = ReviewState.savedWidth("reviewFilesHeight", 220) {
        didSet { UserDefaults.standard.set(Double(filesHeight), forKey: "reviewFilesHeight") }
    }

    /// Height of the comments list under the files in the rail.
    var commentsHeight: CGFloat = ReviewState.savedWidth("reviewCommentsHeight", 220) {
        didSet { UserDefaults.standard.set(Double(commentsHeight), forKey: "reviewCommentsHeight") }
    }
    var commentsCollapsed = false
    /// The comments list shows only the ones still open.
    var commentsOpenOnly = false
    /// The comment picked in the rail (kept highlighted there) and the request to scroll the diff to it.
    var focusedComment: UUID?
    var commentScroll: (id: UUID, token: Int)?
    /// The thread that flashes for a moment after a jump.
    var flashComment: UUID?

    /// Long code lines wrap (true) or scroll sideways (false); remembered like the widths.
    var wrapCode: Bool = UserDefaults.standard.object(forKey: "reviewWrapCode") as? Bool ?? true {
        didSet { UserDefaults.standard.set(wrapCode, forKey: "reviewWrapCode") }
    }

    /// Diffs leave out whitespace-only changes (jj and git `--ignore-all-space`); remembered like the wrap.
    /// Only what is drawn changes: marks and fingerprints always come from the full diff.
    private(set) var ignoreWhitespace: Bool = UserDefaults.standard.bool(forKey: "reviewIgnoreWhitespace")

    func setIgnoreWhitespace(_ on: Bool) {
        guard on != ignoreWhitespace else { return }
        ignoreWhitespace = on
        UserDefaults.standard.set(on, forKey: "reviewIgnoreWhitespace")
        // Gaps, "since review" diffs and the cursor's line belong to the other mode's hunks.
        gapReveal = [:]
        interdiffs = [:]
        sinceReview = []
        cursorAnchor = nil
        if !on { for r in repos { r.wsDiffs = [:] } }
        Task { await ensureScopeLoaded() }
    }

    /// The working diff comes from this (whitespace ignored or not), jj without a snapshot unless `snapshot`.
    private func differ(_ vcs: any VCS, snapshot: Bool = false) -> any VCS {
        DiffOptions.ignoringWhitespace(snapshot ? vcs : Self.withoutSnapshot(vcs), ignoreWhitespace)
    }

    // MARK: Refresh during a turn

    /// When the diffs were last read (any reload), for the header's "updated Ns ago".
    var lastReloadAt: Date?
    /// `fileToolMark()` as of the last reload: a periodic refresh runs only once it moved.
    @ObservationIgnored private var reloadToolMark = -1
    /// Threads with a reply or an edit box open (by comment id); a refresh waits while there are any.
    @ObservationIgnored var openEditors = Set<UUID>()

    /// The composer or a thread's reply or edit box is open: a refresh would only get in the way.
    var isTyping: Bool { selection != nil || !openEditors.isEmpty }

    /// How many of the agent's tool calls that could change files have finished (edits, deletes, moves, shell
    /// commands, subagents and other tools; not reads, searches or fetches).
    func fileToolMark() -> Int {
        var n = 0
        for id in agent.toolOrder {
            guard let t = agent.tools[id], t.finishedAt != nil else { continue }
            switch t.kind {
            case .read, .search, .fetch, .switchMode: continue
            default: n += 1
            }
        }
        return n
    }

    /// A refresh nobody asked for: when Dashy comes to the front, and every few seconds during a long turn.
    /// Skipped while a comment is being written, while a reload runs, within `minInterval` of the last one, and
    /// (with `needsToolCall`) when the agent has finished no tool call that could change files since.
    func autoReload(minInterval: TimeInterval, needsToolCall: Bool) async {
        guard !loading, !isTyping else { return }
        if let t = lastReloadAt, Date().timeIntervalSince(t) < minInterval { return }
        if needsToolCall, fileToolMark() == reloadToolMark { return }
        await reload(quiet: true)
    }

    // MARK: Keyboard cursor

    /// A line of one file's diff, moved with the keyboard (hunk and line steps) and set by a click.
    struct DiffCursor: Equatable {
        var entry: String
        var line: DiffLine
    }

    var cursor: DiffCursor?
    /// The other end of a `v` range; the range itself is drawn as the selection.
    var cursorAnchor: DiffCursor?
    /// The diff scrolls to `target` (a line's row id, or the file's header when it is the entry id); `center` for
    /// jumps, as little as needed for line steps; `hop` when it moved into another file. The token tells repeats apart.
    var cursorScroll: (target: String, entry: String, center: Bool, hop: Bool, token: Int)?
    /// The current file moved with the cursor: the list shouldn't jump to the file's top.
    @ObservationIgnored var skipFileScroll = false

    private static func savedWidth(_ key: String, _ fallback: CGFloat) -> CGFloat {
        let v = UserDefaults.standard.double(forKey: key)
        return v > 0 ? CGFloat(v) : fallback
    }
    /// Repos folded in the commit rail and in the file tree. They fold separately, so folding the commits
    /// leaves the files in view. Not remembered between openings.
    var railFolds = FoldSet()
    var treeFolds = FoldSet()
    /// Search boxes above the commit rail and the file tree (words, all must match).
    var commitFilter = ""
    var treeFilter = ""
    /// Ticking the file you're viewing moves on to the next unreviewed one.
    var autoAdvance = true
    /// Snapshot scenes start with these folded.
    nonisolated(unsafe) static var initialFolds: (rail: Set<String>, tree: Set<String>) = ([], [])
    /// A snapshot scene's Files tab opens on this file, optionally with a peek on `peekWord` used at `line`.
    nonisolated(unsafe) static var initialFile: (path: String, line: Int, peekWord: String?)?
    /// Ticking a commit's last file marks the commit too.
    var autoMarkCommit = false
    /// "Next commit" moves into the next repo when this one is done.
    var crossRepos = true
    /// Entries showing only what changed since they were reviewed, and what that is.
    var sinceReview: Set<String> = []
    /// Entries the user folded (true) or unfolded (false) by hand. Without an entry here, generated and reviewed files are folded.
    var foldOverride: [String: Bool] = [:]
    var interdiffs: [String: FileDiff] = [:]
    /// A one-line notice (crossed into another repo, nothing left to review).
    var notice: String?

    // Directories
    /// Detected directories the user chose to hide.
    var hidden: Set<String> = []
    private(set) var primaryRoot: String

    // Files tab
    var filesRepoRoot: String?
    /// The Files tab shows a plain folder that isn't one of this review's repositories (a file the agent named
    /// outside its repo): no VCS, and a reload must not swap it back.
    var filesFolderIsExternal = false
    var repoFiles: [String] = []
    /// The folder walk stopped at `FolderFiles.limit`, so `repoFiles` is not everything.
    var repoFilesTruncated = false
    /// The Files tree lists ignored files too (the folder as it is on disk) instead of what the repository lists.
    var filesIncludeIgnored: Bool = UserDefaults.standard.bool(forKey: "filesIncludeIgnored") {
        didSet { UserDefaults.standard.set(filesIncludeIgnored, forKey: "filesIncludeIgnored") }
    }
    /// Listings by folder and mode, kept until the next reload (switching tabs or files doesn't list again).
    @ObservationIgnored private var fileListings: [String: (paths: [String], truncated: Bool)] = [:]

    func setIncludeIgnored(_ on: Bool) {
        guard on != filesIncludeIgnored else { return }
        filesIncludeIgnored = on
        Task { await loadFiles() }
    }
    /// Folders opened in the Files tree; everything starts folded.
    var expandedDirs: Set<String> = []

    /// Opens the folders above [path] so a file chosen from outside the tree (a link, a comment) is visible.
    func expandAncestors(of path: String) {
        var dir = ""
        for part in path.split(separator: "/").dropLast() {
            dir = dir.isEmpty ? String(part) : dir + "/" + part
            expandedDirs.insert(dir)
        }
    }
    /// The Files tree is folded away to a thin strip.
    var filesCollapsed = false
    /// The folder a new file is being named in ("" for the root); nil when the name field is closed.
    var newFileDir: String?
    var newFileName = ""
    var newFileError: String?
    /// A file or folder waiting for the delete confirmation.
    var pendingDelete: (path: String, isDir: Bool)?
    var fileFilter = ""
    /// Search file contents (ripgrep) instead of filtering names.
    var searchContents = false
    var contentCaseSensitive = false
    var contentRegex = false
    var contentResult = ContentSearchResult()
    var contentSearching = false
    var contentError: String?
    var contentWholeWord = false
    /// The peek-definition box over the editor.
    var peek: DefinitionPeek?
    /// Where ⏎ in a peek left from (file and line), newest last, for ⌃-.
    var jumpBack: [(path: String, line: Int)] = []
    @ObservationIgnored private var peekTask: Task<Void, Never>?
    @ObservationIgnored private var contentTask: Task<Void, Never>?
    @ObservationIgnored private var revealSeq = 0
    var selectedRepoFile: String?
    /// Scroll offsets, so the lists and the file come back where they were after a tab switch or a visit to Overview.
    /// Written on every scroll, so not observed.
    @ObservationIgnored var reviewScrollY: CGFloat = 0
    @ObservationIgnored var treeScrollY: CGFloat = 0
    /// The open file's offset, with the file it belongs to (a different file starts at the top).
    @ObservationIgnored var fileScroll: (path: String, y: CGFloat)?
    var fileText: String?          // the file as saved on disk; nil for binary or unreadable files
    var editText: String?          // the editor's buffer; differs from fileText while there are unsaved edits
    var saveError: String?
    /// The open file changed on disk (or went away) while it had unsaved edits: Save asks before overwriting.
    var diskChanged = false
    /// Unsaved edits of files that aren't open right now, with the disk text they started from. They come back
    /// when the file is opened again, so switching files (or repos, or following a peek) doesn't lose them.
    var stashedEdits: [FileRef: (text: String, base: String?)] = [:]
    /// The editor's selected lines, kept for the Comment button; the editor writes it on every caret move, so it isn't observed.
    @ObservationIgnored var caretLines = (start: 1, end: 1)
    /// Asks the editor to select and scroll to these lines; `token` makes repeated requests distinct.
    var reveal: (start: Int, end: Int, token: Int)?

    // Comment composition
    var selection: LineSelection?
    /// True while a drag is picking lines; the comment box waits for the release.
    var selecting = false
    var draftText = ""
    @ObservationIgnored private var pendingPick: (repo: String, commit: String)?

    /// Bumped on every reload; results from an older reload are dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var prefetch: Task<Void, Never>?

    struct LineSelection: Equatable {
        var repoRoot: String
        var path: String
        /// The commit the lines belong to; nil for the working copy and for the Files tab.
        var change: String?
        var commitId: String?
        var subject: String?
        var start: Int
        var end: Int
        var oldSide: Bool
        var quoted: [String]
        /// Set for a selection in a rendered document: the text and context the page reported.
        var doc: DocQuote? = nil
    }

    init(agent: AgentSession, store: AgentStore, primaryRoot: String) {
        self.agent = agent
        self.store = store
        self.primaryRoot = primaryRoot
        railFolds = FoldSet(Self.initialFolds.rail)
        treeFolds = FoldSet(Self.initialFolds.tree)
        if let q = Self.initialFind {   // snapshot scenes: search once the diffs have loaded
            Self.initialFind = nil
            Task { @MainActor in try? await Task.sleep(nanoseconds: 2_000_000_000); self.setFind(q); self.stepFind(1) }
        }
        if let s = Self.initialCursorCommit {   // snapshot scenes
            Self.initialCursorCommit = nil
            Task { @MainActor in await self.applyInitialCursor(s) }
        }
    }

    /// A snapshot scene's Review tab searches the diff for this.
    nonisolated(unsafe) static var initialFind: String?
    /// A snapshot scene's Review tab opens the commit with this subject and puts the keyboard cursor on its first hunk.
    nonisolated(unsafe) static var initialCursorCommit: String?

    private func applyInitialCursor(_ subject: String) async {
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        guard let r = repos.first(where: { r in r.browsable.contains { $0.subject.hasPrefix(subject) } }),
              let c = r.browsable.first(where: { $0.subject.hasPrefix(subject) }) else { return }
        selectCommit(r, c)
        await ensureScopeLoaded()
        try? await Task.sleep(nanoseconds: 300_000_000)
        stepHunk(1)
    }

    // MARK: Directories

    /// The directories to review: where the agent works, what it edited or pointed commands at, and what was added by hand.
    private func directories() -> [(root: String, manual: Bool)] {
        var out: [(String, Bool)] = []
        for d in agent.touchedDirectories where (d.isActive || d.root == primaryRoot || d.root == agent.record.cwd) && !hidden.contains(d.root) {
            out.append((d.root, false))
        }
        for p in agent.record.reviewDirectories ?? [] where !out.contains(where: { $0.0 == p }) { out.append((p, true)) }
        return out
    }

    /// Directories the agent only read from, offered when adding one.
    var readOnlyDirectories: [TouchedDirectory] {
        agent.touchedDirectories.filter { d in !d.isActive && !repos.contains { $0.root == d.root } }
    }

    func addDirectory(_ path: String) {
        let root = VCSDetector.root(of: path)?.root ?? path
        guard !repos.contains(where: { $0.root == root }) else { notice = "\(Format.tildify(root)) is already in the review"; return }
        hidden.remove(root)
        var dirs = agent.record.reviewDirectories ?? []
        if !dirs.contains(root) { dirs.append(root) }
        agent.record.reviewDirectories = dirs
        store.save()
        Task {
            await reload()
            // Switch to what was just added, in the rail and in the Files tab.
            guard let r = repos.first(where: { $0.root == root }) else { return }
            selectRepoLatest(r)
            setFilesRepo(r)
        }
    }

    func removeDirectory(_ r: RepoReview) {
        if r.manual { agent.record.reviewDirectories?.removeAll { $0 == r.root }; store.save() } else { hidden.insert(r.root) }
        if case .commits(let repo, _) = scope, repo == r.root { scope = .all }
        Task { await reload() }
    }

    /// The repo whose commits the rail lists: the scope's, else the agent's own.
    var chipRepo: RepoReview? {
        if case .commits(let repo, _) = scope, let r = repos.first(where: { $0.root == repo }) { return r }
        return repos.first { $0.root == primaryRoot } ?? repos.first
    }

    /// Switching repo (a chip) starts at its newest commit.
    func selectRepoLatest(_ r: RepoReview) {
        scope = (r.commits.last ?? r.history.last).map { .commits(repo: r.root, ids: [$0.id]) } ?? .all
        stay()
    }

    /// Every commit of one repo, the "All of this repo" scope.
    func selectRepo(_ r: RepoReview) {
        scope = r.commits.isEmpty ? .all : .commits(repo: r.root, ids: r.commits.map(\.id))
        stay()
    }

    var scopeIsWholeRepo: Bool {
        if case .commits(let repo, let ids) = scope, let r = repos.first(where: { $0.root == repo }) { return ids.count == r.commits.count }
        return false
    }

    // MARK: Syntax colours

    typealias HunkSpans = DiffHunkSpans

    /// By `highlightKey`: the entry, the colour scheme and whether the "since review" diff is shown.
    var hunkSpans: [String: [HunkSpans]] = [:]
    /// Word-level changes per hunk, by `EntryDiff.wordKey` (like `highlightKey` without the scheme).
    var wordMarks: [String: [IntralineDiff.Marks]] = [:]
    @ObservationIgnored private var wordMarksPending = Set<String>()

    /// Works out a diff's word-level marks once, off the main thread.
    func computeWordMarks(key: String, hunks: [DiffHunk]) async {
        guard wordMarks[key] == nil, !wordMarksPending.contains(key), hunks.contains(where: { h in h.lines.contains { $0.kind == .removed } }) else { return }
        wordMarksPending.insert(key)
        let marks = await DiffColoring.wordMarks(hunks)
        wordMarksPending.remove(key)
        wordMarks[key] = marks
    }
    /// A whole file's colours, for the lines you expand into view; keyed by entry id and colour scheme.
    var fileSpans: [String: [[CodeSpan]]] = [:]

    /// Drops colours and expanded lines of diffs that are no longer loaded (a rewritten commit, a changed working
    /// copy, a commit gone from the rail). They're worked out again if the diff comes back.
    private func pruneCaches() {
        var liveEntries = Set<String>(), livePrints = Set<String>()
        for r in repos {
            for c in r.browsable where r.files(c) != nil {
                for e in entries(r, c) {
                    liveEntries.insert(e.id)
                    livePrints.insert("\(e.id)|\(e.fingerprint)")
                }
            }
        }
        // Keys are "<entry id>|<fingerprint>|<dark>|<since>|<interdiff>|<ws>" (see `EntryDiff.highlightKey`), and
        // the same without `<dark>` for word marks.
        func entryPart(_ key: String, dropping n: Int) -> String {
            key.split(separator: "|", omittingEmptySubsequences: false).dropLast(n).joined(separator: "|")
        }
        if hunkSpans.keys.contains(where: { !livePrints.contains(entryPart($0, dropping: 4)) }) {
            hunkSpans = hunkSpans.filter { livePrints.contains(entryPart($0.key, dropping: 4)) }
        }
        if wordMarks.keys.contains(where: { !livePrints.contains(entryPart($0, dropping: 3)) }) {
            wordMarks = wordMarks.filter { livePrints.contains(entryPart($0.key, dropping: 3)) }
        }
        if fileSpans.keys.contains(where: { !liveEntries.contains(entryPart($0, dropping: 1)) }) {
            fileSpans = fileSpans.filter { liveEntries.contains(entryPart($0.key, dropping: 1)) }
        }
        if fileLines.keys.contains(where: { !liveEntries.contains($0) }) {
            fileLines = fileLines.filter { liveEntries.contains($0.key) }
        }
    }

    /// Colour each hunk's two sides on their own, so removed code isn't read as a continuation of the added code.
    func highlightHunks(key: String, path: String, hunks: [DiffHunk], dark: Bool) async {
        guard hunkSpans[key] == nil, let out = await DiffColoring.hunkSpans(hunks, path: path, dark: dark) else { return }
        hunkSpans[key] = out
    }

    // MARK: Expanding diffs

    /// Each entry's file as of its commit, loaded the first time one of its gaps is expanded.
    var fileLines: [String: [String]] = [:]
    /// How much of each gap ("entry id#gap index") is shown.
    var gapReveal: [String: GapReveal] = [:]

    func reveal(_ e: ReviewEntry, gap: DiffGap, top: Int = 0, bottom: Int = 0, dark: Bool) async {
        await loadLines(e)
        guard let lines = fileLines[e.id] else { return }
        let spanKey = "\(e.id)|\(dark)"
        if fileSpans[spanKey] == nil {
            fileSpans[spanKey] = await CodeHighlighter.shared.lines(lines.joined(separator: "\n"), path: e.file.path, dark: dark)
        }
        let key = "\(e.id)#\(gap.index)"
        var r = gapReveal[key] ?? GapReveal()
        r.top += top
        r.bottom += bottom
        gapReveal[key] = r
    }

    private func loadLines(_ e: ReviewEntry) async {
        guard fileLines[e.id] == nil else { return }
        var text: String?
        if let vcs = e.repo.vcs, !(vcs.kind == .git && e.commit.isWorkingCopy) {
            text = try? await vcs.fileContent(e.file.path, at: vcs.kind == .jj ? e.commit.id : e.commit.commitId)
        } else {
            // A plain directory, or git's working copy: the file as it is on disk.
            let full = (e.repo.root as NSString).appendingPathComponent(e.file.path)
            text = await Task.detached { FileManager.default.contents(atPath: full).flatMap { String(data: $0, encoding: .utf8) } }.value
        }
        guard let text else { error = ReviewError("Couldn't read \(e.file.path) to expand the diff"); return }
        fileLines[e.id] = DiffExpansion.splitLines(text)
    }

    // MARK: Find in the diff

    /// A line of one file's diff that contains the find query (`line` is `EntryDiff.key` of the line).
    struct FindHit: Equatable, Sendable { let entry: String; let line: String }
    /// The text in the find field.
    var findQuery = ""
    /// The query the hits and highlights are for: `findQuery` once typing pauses.
    var findApplied = ""
    @ObservationIgnored private var findTask: Task<Void, Never>?
    var findHits: [FindHit] = []
    /// Index into `findHits` of the hit the arrows are on; -1 when there is none.
    var findCurrent = -1
    /// The toolbar's find field takes focus once it is on screen.
    var findWantsFocus = false
    var findFocusToken = 0
    /// The diff scrolls to this hit (the token tells repeats apart).
    var findScroll: (hit: FindHit, token: Int)?

    func openFind() {
        stepper = false
        findWantsFocus = true
        findFocusToken += 1
    }

    /// The field changed: the search runs once typing pauses for a moment, off the main thread.
    func setFind(_ query: String) {
        findQuery = query
        findTask?.cancel()
        guard !query.isEmpty else {
            findApplied = ""; findHits = []; findCurrent = -1
            return
        }
        findTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled, let self else { return }
            await self.runFind(fresh: true)
        }
    }

    /// The scope's files as find searches them (the "since review" diff where that is shown).
    private var findInputs: [(entry: String, file: FileDiff)] {
        scopeEntries.map { e in (e.id, sinceReview.contains(e.id) ? (interdiffs[e.id] ?? e.file) : e.file) }
    }

    /// Every line of `files` that contains `q` (case-insensitive unless `q` has a capital), removed lines and
    /// folded files too.
    nonisolated static func findHits(_ q: String, in files: [(entry: String, file: FileDiff)]) -> [FindHit] {
        let opts: String.CompareOptions = q.contains(where: \.isUppercase) ? [] : [.caseInsensitive]
        var out: [FindHit] = []
        for (entry, file) in files {
            for h in file.hunks {
                for l in h.lines where l.text.range(of: q, options: opts) != nil {
                    out.append(FindHit(entry: entry, line: "\(l.newLine ?? l.oldLine ?? -1)-\(l.newLine == nil)"))
                }
            }
        }
        return out
    }

    /// Searches for `findQuery` in the background and applies the hits, unless the query or the files changed
    /// meanwhile. `fresh` is a new query: start at its first hit and bring it into view.
    private func runFind(fresh: Bool) async {
        let q = findQuery
        guard !q.isEmpty else { return }
        let inputs = findInputs
        let hits = await Task.detached { Self.findHits(q, in: inputs) }.value
        guard q == findQuery, !Task.isCancelled else { return }
        apply(hits, query: q, fresh: fresh)
    }

    private func apply(_ hits: [FindHit], query: String, fresh: Bool) {
        let keep = !fresh && findCurrent >= 0 && findCurrent < findHits.count ? findHits[findCurrent] : nil
        findApplied = query
        findHits = hits
        findCurrent = keep.flatMap { hits.firstIndex(of: $0) } ?? (hits.isEmpty ? -1 : 0)
        if fresh { revealFindHit(unfold: false) }
    }

    /// The files in scope changed (a reload, another scope): search them again, keeping the hit the arrows are on.
    func refreshFind() {
        guard !findQuery.isEmpty else { return }
        findTask?.cancel()
        findTask = Task { [weak self] in await self?.runFind(fresh: false) }
    }

    /// Next (1) or previous (-1) hit, wrapping; opens the file if it was folded.
    func stepFind(_ delta: Int) {
        // ↩ right after typing: search now rather than step through the previous query's hits.
        if findApplied != findQuery, !findQuery.isEmpty {
            findTask?.cancel()
            apply(Self.findHits(findQuery, in: findInputs), query: findQuery, fresh: true)
        }
        let n = findHits.count
        guard n > 0 else { return }
        findCurrent = findCurrent < 0 ? (delta > 0 ? 0 : n - 1) : (findCurrent + delta + n) % n
        revealFindHit(unfold: true)
    }

    private func revealFindHit(unfold: Bool) {
        guard findCurrent >= 0, findCurrent < findHits.count else { return }
        let hit = findHits[findCurrent]
        if let e = scopeEntries.first(where: { $0.id == hit.entry }), isFolded(e) {
            guard unfold else { return }
            setFolded(e, false)
        }
        findScroll = (hit, (findScroll?.token ?? 0) + 1)
    }

    // MARK: Folding files

    func isFolded(_ e: ReviewEntry) -> Bool {
        foldOverride[e.id] ?? (e.repo.generated.contains(e.file.path) || ReviewFolding.isLarge(e.file) || status(of: [e]) == .reviewed)
    }

    /// Folded only because it is large (not generated, not reviewed, not folded by hand): shows the "Large diff" row.
    func isFoldedForSize(_ e: ReviewEntry) -> Bool {
        foldOverride[e.id] == nil && ReviewFolding.isLarge(e.file) && !e.repo.generated.contains(e.file.path) && status(of: [e]) != .reviewed
    }

    func setFolded(_ e: ReviewEntry, _ folded: Bool) { foldOverride[e.id] = folded }

    /// The entries of the scope, in list order (the filtered files, each with the commits that touch it).
    var scopeEntries: [ReviewEntry] { memo.scopeEntries }

    func foldAll(_ folded: Bool) {
        for e in scopeEntries { foldOverride[e.id] = folded }
    }

    // MARK: Loading

    /// Re-detect the directories and re-read each one's commits. Loaded diffs are kept unless the commit was rewritten.
    /// `force` (the refresh button) also drops every loaded diff, so the files inside commits are read again, not just the commit list.
    /// `quiet` (a refresh nobody asked for) shows no spinner and leaves an error banner alone.
    func reload(force: Bool = false, quiet: Bool = false) async {
        generation += 1
        let gen = generation
        let toolMark = fileToolMark()
        if !quiet {
            loading = true
            error = nil
        }
        var next: [RepoReview] = []
        for d in directories() {
            if let existing = repos.first(where: { $0.root == d.root && $0.manual == d.manual }),
               VCSDetector.isCurrent(existing.vcs, root: d.root, for: agent.record)
            {
                next.append(existing); continue
            }
            let vcs = await VCSDetector.detected(d.root, for: agent.record)
            next.append(RepoReview(root: d.root, vcs: vcs, manual: d.manual))
        }
        guard gen == generation else { return }
        repos = next
        if force {
            for r in repos { r.diffs = [:]; r.wsDiffs = [:] }
            fileLines = [:]
            fileSpans = [:]
            hunkSpans = [:]
            wordMarks = [:]
            gapReveal = [:]
        }
        if let primary = repos.first(where: { $0.root == primaryRoot }) ?? repos.first { primaryRoot = primary.root }
        store.adoptLegacyReview(of: agent.id, repoRoot: primaryRoot)
        // The Files tab lists each folder again after a reload.
        fileListings = [:]
        // Repos load side by side: each is a few jj/git processes, mostly waiting.
        let starts = turnStarts()
        let loads = repos.map { r in Task { await loadCommits(r, turnStarts: starts) } }
        for l in loads { await l.value }
        guard gen == generation else { return }
        pruneCaches()
        if !filesFolderIsExternal, filesRepoRoot == nil || !repos.contains(where: { $0.root == filesRepoRoot }) { filesRepoRoot = primaryRoot }
        if case .commits(let repo, let ids) = scope {
            let live = repos.first { $0.root == repo }?.browsable.map(\.id) ?? []
            let kept = ids.filter(live.contains)
            scope = kept.isEmpty ? .all : .commits(repo: repo, ids: kept)
        }
        applyPendingPick()
        // The rail shows one repo at a time, so there is always a repo in scope.
        if case .all = scope, let r = chipRepo, let last = r.commits.last ?? r.history.last { scope = .commits(repo: r.root, ids: [last.id]) }
        await ensureScopeLoaded()
        guard gen == generation else { return }
        loading = false
        lastReloadAt = Date()
        reloadToolMark = toolMark
        prefetchAll()
    }

    /// The commit the agent's own repository was at when its first turn started (from that turn's snapshot), which
    /// git uses as the base when the agent commits straight onto the default branch. Nil for other directories.
    /// The agent chose a commit to show. Reloads first, so a commit made a moment ago is in the rail.
    func pick(repo: String, commit: String) {
        pendingPick = (repo, commit)
        Task { await reload() }
    }

    private func applyPendingPick() {
        guard let p = pendingPick else { return }
        pendingPick = nil
        guard let r = repos.first(where: { $0.root == p.repo }), let c = r.browsable.first(where: { $0.id == p.commit }) else {
            notice = "The commit the agent picked isn't in the review"
            return
        }
        selectCommit(r, c)
    }

    /// When each turn started (turn, date of its prompt), oldest first, for `turn(for:)`.
    private func turnStarts() -> [(turn: Int, date: Date)] {
        agent.entries.filter { $0.kind == .user }.map { ($0.turn, $0.date) }
    }

    private static func turns(of commits: [Commit], starts: [(turn: Int, date: Date)]) -> [String: Int] {
        var out: [String: Int] = [:]
        for c in commits { if let t = turn(for: c, starts: starts) { out[c.id] = t } }
        return out
    }

    private func loadCommits(_ r: RepoReview, turnStarts starts: [(turn: Int, date: Date)]) async {
        guard let vcs = r.vcs else {
            let tools = toolDiffs(under: r.root)
            r.commits = tools.isEmpty ? [] : [Commit(id: "tool-edits", commitId: "tool-edits-\(tools.count)",
                                                    shortId: "edits", subject: "Edits from tool calls (partial)",
                                                    author: "", date: agent.record.lastActivityAt, parents: [])]
            r.diffs = r.commits.isEmpty ? [:] : [r.key(r.commits[0]): tools]
            r.turns = Self.turns(of: r.commits, starts: starts)
            return
        }
        do {
            // git: the base once for the log and the history (finding it is several processes).
            var gitBase: String?
            let log: [Commit]
            if let git = vcs as? Git {
                gitBase = try await git.base()
                log = try await git.log(revset: nil, base: gitBase)
            } else {
                // The log goes first and is the only jj command that snapshots the working copy; the rest reuse it.
                log = try await vcs.log(revset: nil)
            }
            let quiet = Self.withoutSnapshot(vcs)
            async let history = Self.history(quiet, limit: r.historyLimit, gitBase: gitBase)
            // The working copy changes without its id changing (git's has a fixed one), so its diff is always read again.
            // The old diff stays on screen until the new one is read, so the page doesn't blank (a comment landing
            // from the agent ends its turn, which reloads).
            var fresh: [(Commit, [FileDiff], [FileDiff]?)] = []
            let ws = ignoreWhitespace
            for c in r.commits where c.isWorkingCopy {
                if let files = try? await quiet.diff(.commit(c.id)) {
                    fresh.append((c, files, ws ? try? await DiffOptions.ignoringWhitespace(quiet, true).diff(.commit(c.id)) : nil))
                }
            }
            for (c, files, wsFiles) in fresh {
                if let wsFiles, r.wsDiffs[r.key(c)] != wsFiles { r.wsDiffs[r.key(c)] = wsFiles }
                if let old = r.diffs[r.key(c)], old == files { continue }
                r.diffs[r.key(c)] = files
                store.adoptWorkingCopyMarks(agent: agent.id, repoRoot: r.root, commit: c, kind: vcs.kind, files: files)
                let prefix = "\(r.root)|\(c.id)|"
                fileLines = fileLines.filter { !$0.key.hasPrefix(prefix) }
                fileSpans = fileSpans.filter { !$0.key.hasPrefix(prefix) }
                gapReveal = gapReveal.filter { !$0.key.hasPrefix(prefix) }
            }
            r.commits = log.reversed()
            r.error = nil
            setHistory(r, await history)
            r.turns = Self.turns(of: r.browsable, starts: starts)
            // Forget diffs of commits that no longer exist in this form.
            let live = Set(r.browsable.map { r.key($0) })
            if r.diffs.keys.contains(where: { !live.contains($0) }) { r.diffs = r.diffs.filter { live.contains($0.key) } }
            if r.wsDiffs.keys.contains(where: { !live.contains($0) }) { r.wsDiffs = r.wsDiffs.filter { live.contains($0.key) } }
        } catch {
            r.error = ReviewError(error)
            r.commits = []
            r.history = []
        }
    }

    /// jj without the working-copy snapshot (for commands after the reload's first); git as it is.
    private static func withoutSnapshot(_ vcs: any VCS) -> any VCS {
        (vcs as? JJ)?.withoutSnapshot() ?? vcs
    }

    /// The history behind the base; nil when it couldn't be read.
    private static func history(_ vcs: any VCS, limit: Int, gitBase: String?) async -> [Commit]? {
        if let git = vcs as? Git, let gitBase { return try? await git.history(limit: limit, base: gitBase) }
        return try? await vcs.history(limit: limit)
    }

    private func setHistory(_ r: RepoReview, _ history: [Commit]?) {
        let seen = Set(r.commits.map(\.id))
        r.history = (history ?? []).reversed().filter { !seen.contains($0.id) && !$0.isWorkingCopy }
    }

    private func loadHistory(_ r: RepoReview) async {
        guard let vcs = r.vcs else { r.history = []; return }
        setHistory(r, await Self.history(Self.withoutSnapshot(vcs), limit: r.historyLimit, gitBase: nil))
        let starts = turnStarts()
        for c in r.history where r.turns[c.id] == nil { if let t = Self.turn(for: c, starts: starts) { r.turns[c.id] = t } }
    }

    /// The rail's "Show more": ten more commits of history.
    func showMoreHistory(_ r: RepoReview) {
        r.historyLimit += 10
        Task { await loadHistory(r) }
    }

    /// Fallback for directories without a repository: rebuild diffs from the agent's own edit tool calls.
    private func toolDiffs(under root: String) -> [FileDiff] {
        let all = agent.orderedTools.filter { $0.status != .failed }.flatMap(\.diffs).filter { $0.path.hasPrefix(root + "/") }
        var order: [String] = []
        var byPath: [String: [(path: String, oldText: String?, newText: String)]] = [:]
        for d in all {
            if byPath[d.path] == nil { order.append(d.path) }
            byPath[d.path, default: []].append(d)
        }
        return order.compactMap { p in
            guard let first = byPath[p]?.first, let last = byPath[p]?.last else { return nil }
            return FileDiff.fromTexts(path: String(p.dropFirst(root.count + 1)), old: first.oldText, new: last.newText)
        }
    }

    func load(_ r: RepoReview, _ c: Commit) async {
        guard let vcs = r.vcs, r.files(c) == nil else { return }
        do {
            // A commit's diff doesn't depend on the working copy, so only the working copy's own snapshots it.
            let files = try await (c.isWorkingCopy ? vcs : Self.withoutSnapshot(vcs)).diff(.commit(c.id))
            let fresh = files.map(\.path).filter { !r.generated.contains($0) }
            if !fresh.isEmpty { r.generated.formUnion(await GeneratedFiles.detect(root: r.root, paths: fresh)) }
            r.diffs[r.key(c)] = files
            // Ticks made on the working copy belong to the commit it became.
            store.adoptWorkingCopyMarks(agent: agent.id, repoRoot: r.root, commit: c, kind: vcs.kind, files: files)
        } catch {
            r.error = ReviewError(error)
        }
    }

    /// The whitespace-ignoring diff of a commit, while Review ignores whitespace.
    func loadWS(_ r: RepoReview, _ c: Commit) async {
        guard ignoreWhitespace, let vcs = r.vcs, r.wsDiffs[r.key(c)] == nil else { return }
        do {
            let files = try await differ(vcs, snapshot: false).diff(.commit(c.id))
            guard ignoreWhitespace else { return }
            r.wsDiffs[r.key(c)] = files
        } catch {
            r.error = ReviewError(error)
        }
    }

    func ensureScopeLoaded() async {
        for (r, c) in selectedCommits where r.files(c) == nil { await load(r, c) }
        if ignoreWhitespace { for (r, c) in selectedCommits where r.wsDiffs[r.key(c)] == nil { await loadWS(r, c) } }
        if treeFile(currentFile) == nil { currentFile = tree.first?.files.first?.ref }
    }

    /// Loads every commit in the background so the counters in the rail are real.
    private func prefetchAll() {
        prefetch?.cancel()
        let gen = generation
        prefetch = Task { [weak self] in
            guard let self else { return }
            for r in repos {
                for c in r.commits.reversed() where r.files(c) == nil {
                    if Task.isCancelled || gen != generation { return }
                    await load(r, c)
                }
            }
        }
    }

    // MARK: Scope

    var selectedCommits: [(RepoReview, Commit)] {
        switch scope {
        case .all: return repos.flatMap { r in r.commits.map { (r, $0) } }
        case .commits(let repo, let ids):
            guard let r = repos.first(where: { $0.root == repo }) else { return [] }
            return r.browsable.filter { ids.contains($0.id) }.map { (r, $0) }
        }
    }

    func entries(_ r: RepoReview, _ c: Commit) -> [ReviewEntry] {
        let kind = r.vcs?.kind
        guard let files = r.files(c) else { return [] }
        let prints = r.fingerprints.prints(r.key(c)).flatMap { $0.count == files.count ? $0 : nil } ?? files.map(FileMark.fingerprint)
        // Ignoring whitespace changes what is shown, never the fingerprint (see `ignoreWhitespace`).
        if ignoreWhitespace, let ws = r.wsFiles(r.key(c), full: files) {
            return files.indices.map {
                ReviewEntry(repo: r, commit: c, file: ws[$0], fingerprint: prints[$0], ignoresWhitespace: true,
                            whitespaceOnly: ws[$0].hunks.isEmpty && !files[$0].hunks.isEmpty, kind: kind)
            }
        }
        return files.indices.map { ReviewEntry(repo: r, commit: c, file: files[$0], fingerprint: prints[$0], kind: kind) }
    }

    /// Whether `text` contains every whitespace-separated word of `query`, ignoring case. An empty query matches.
    static func matches(_ query: String, _ text: String) -> Bool {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return true }
        let t = text.lowercased()
        return words.allSatisfy { t.contains($0) }
    }

    func matchesCommit(_ c: Commit) -> Bool {
        Self.matches(commitFilter, ([c.subject, c.body, c.author, c.shortId, c.id, c.commitId] + c.bookmarks).joined(separator: "\n"))
    }

    typealias TreeGroups = [(repo: RepoReview, files: [TreeFile])]

    /// What the tree was built from: the scope, the filter and each repo's version.
    private struct TreeKey: Equatable {
        var scope: ReviewScope
        var repos: [ObjectIdentifier]
        var versions: [Int]
        var ignoreWhitespace: Bool
    }

    /// The tree and the lists derived from it, kept until what they're built from changes. The rail, the diff list
    /// and every j/k, tick and find step read them, often several times per render.
    private struct TreeMemo {
        var key: TreeKey
        var full: TreeGroups
        var byRef: [FileRef: TreeFile]
        var filter: String
        var filtered: TreeGroups
        var flat: [TreeFile]
        var scopeEntries: [ReviewEntry]
    }

    @ObservationIgnored private var treeMemo: TreeMemo?

    /// The memo for the current state, rebuilt when it is stale. Reading the inputs here keeps a view that asks
    /// for the tree observing them, even when the memo answers.
    private var memo: TreeMemo {
        let key = TreeKey(scope: scope, repos: repos.map(ObjectIdentifier.init), versions: repos.map { $0.treeVersion() },
                          ignoreWhitespace: ignoreWhitespace)
        let filter = treeFilter
        if var m = treeMemo, m.key == key {
            if m.filter != filter {
                m.filter = filter
                m.filtered = Self.filtered(m.full, filter)
                m.flat = m.filtered.flatMap(\.files)
                m.scopeEntries = m.flat.flatMap(\.entries)
                treeMemo = m
            }
            return m
        }
        let full = buildFullTree()
        var byRef: [FileRef: TreeFile] = [:]
        for g in full { for f in g.files { byRef[f.ref] = f } }
        let filtered = Self.filtered(full, filter)
        let flat = filtered.flatMap(\.files)
        let m = TreeMemo(key: key, full: full, byRef: byRef, filter: filter, filtered: filtered, flat: flat,
                         scopeEntries: flat.flatMap(\.entries))
        treeMemo = m
        return m
    }

    private static func filtered(_ full: TreeGroups, _ filter: String) -> TreeGroups {
        guard !filter.isEmpty else { return full }
        return full.compactMap { g in
            let files = g.files.filter { matches(filter, $0.ref.path) }
            return files.isEmpty ? nil : (g.repo, files)
        }
    }

    /// The files of the scope that match the file filter (all of them when it is empty).
    var tree: TreeGroups { memo.filtered }

    /// Files of the scope grouped by repo, each with the commits that touch it.
    private func buildFullTree() -> TreeGroups {
        var out: [(repo: RepoReview, files: [TreeFile])] = []
        for r in repos {
            var order: [String] = []
            var byPath: [String: [ReviewEntry]] = [:]
            for (rr, c) in selectedCommits where rr.root == r.root {
                for e in entries(rr, c) {
                    if byPath[e.file.path] == nil { order.append(e.file.path) }
                    byPath[e.file.path, default: []].append(e)
                }
            }
            // Generated files go last; the sort is stable, so the rest keeps its order.
            let sorted = order.filter { !r.generated.contains($0) } + order.filter { r.generated.contains($0) }
            if !sorted.isEmpty { out.append((r, sorted.map { TreeFile(ref: FileRef(repo: r.root, path: $0), entries: byPath[$0]!) })) }
        }
        return out
    }

    var flatFiles: [TreeFile] { memo.flat }
    /// Looks in the whole scope, so the file on screen stays put when the filter hides it from the tree.
    func treeFile(_ ref: FileRef?) -> TreeFile? { ref.flatMap { memo.byRef[$0] } }
    var currentTreeFile: TreeFile? { treeFile(currentFile) }

    func selectAll() {
        scope = .all
        stay()
    }

    func selectCommit(_ r: RepoReview, _ c: Commit, extend: Bool = false) {
        if extend, case .commits(let repo, let ids) = scope, repo == r.root, let anchor = ids.first.flatMap({ id in r.browsable.firstIndex { $0.id == id } }),
           let to = r.browsable.firstIndex(where: { $0.id == c.id })
        {
            scope = .commits(repo: r.root, ids: r.browsable[min(anchor, to)...max(anchor, to)].map(\.id))
        } else {
            scope = .commits(repo: r.root, ids: [c.id])
        }
        stay()
    }

    /// The segmented control: one commit, two (shift-click for more), or everything.
    func setMode(range: Bool) {
        guard case .commits(let repo, let ids) = scope, let r = repos.first(where: { $0.root == repo }),
              let last = ids.last.flatMap({ id in r.browsable.firstIndex { $0.id == id } })
        else {
            if let (r, c) = firstPending ?? repos.first.flatMap({ r in r.commits.first.map { (r, $0) } }) { selectCommit(r, c) }
            return
        }
        scope = range && last > 0 ? .commits(repo: repo, ids: [r.browsable[last - 1].id, r.browsable[last].id])
            : .commits(repo: repo, ids: [r.browsable[last].id])
        stay()
    }

    private func stay() {
        selection = nil
        Task {
            await ensureScopeLoaded()
            if treeFile(currentFile) == nil { currentFile = flatFiles.first?.ref }
        }
        currentFile = flatFiles.first?.ref
    }

    var scopeIsSingleCommit: Bool { if case .commits(_, let ids) = scope { return ids.count == 1 }; return false }
    var scopeIsRange: Bool { if case .commits(_, let ids) = scope { return ids.count > 1 }; return false }

    func isSelected(_ r: RepoReview, _ c: Commit) -> Bool {
        if case .commits(let repo, let ids) = scope { return repo == r.root && ids.contains(c.id) }
        return false
    }

    // MARK: Marks

    func status(of entries: [ReviewEntry]) -> ReviewMarkState {
        guard !entries.isEmpty else { return .new }
        var fresh = 0, stale = false
        for e in entries {
            guard let m = store.fileMark(for: agent.id, repoRoot: e.repo.root, change: e.change, path: e.file.path) else { continue }
            if m.fingerprint == e.fingerprint { fresh += 1 } else { stale = true }
        }
        if stale { return .changed }
        return fresh == entries.count ? .reviewed : fresh > 0 ? .partial : .new
    }

    func commitState(_ r: RepoReview, _ c: Commit) -> ReviewMarkState {
        if c.isWorkingCopy { return r.files(c) == nil ? .new : status(of: entries(r, c)) }
        guard let m = store.mark(for: agent.id, repoRoot: r.root, change: c.id) else { return .new }
        return m.commitId == c.commitId ? .reviewed : .changed
    }

    func fileCounts(_ r: RepoReview, _ c: Commit) -> (done: Int, total: Int)? {
        guard r.files(c) != nil else { return nil }
        let es = entries(r, c)
        return (es.filter { status(of: [$0]) == .reviewed }.count, es.count)
    }

    func setFile(_ entries: [ReviewEntry], reviewed: Bool) {
        for e in entries {
            store.setFileReviewed(agent.id, repoRoot: e.repo.root, change: e.change, commitId: e.commit.commitId, path: e.file.path,
                                  fingerprint: e.fingerprint, reviewed: reviewed)
            if reviewed { sinceReview.remove(e.id) }
            // Reviewing a file folds it; unticking opens it again.
            foldOverride[e.id] = reviewed
        }
        guard autoMarkCommit, reviewed else { return }
        for e in entries where !e.commit.isWorkingCopy {
            let all = self.entries(e.repo, e.commit)
            if all.allSatisfy({ status(of: [$0]) == .reviewed }) {
                store.setReviewed(agent.id, repoRoot: e.repo.root, change: e.commit.id, commitId: e.commit.commitId, reviewed: true)
            }
        }
    }

    /// Tick or untick a file. Ticking the one being viewed moves on; unticking, or ticking another file, never moves.
    func toggleFile(_ file: TreeFile?) {
        guard let file else { return }
        let reviewed = status(of: file.entries) != .reviewed
        setFile(file.entries, reviewed: reviewed)
        if reviewed, file.ref == currentFile { advanceAfterTick() }
    }

    func toggleCurrentFile() { toggleFile(currentTreeFile) }

    /// The box on a diff's header: one commit's version of a file. The viewer moves on once every version is ticked.
    func toggleEntry(_ e: ReviewEntry) {
        let reviewed = status(of: [e]) != .reviewed
        setFile([e], reviewed: reviewed)
        if reviewed, let f = currentTreeFile, f.ref == FileRef(repo: e.repo.root, path: e.file.path),
           status(of: f.entries) == .reviewed { advanceAfterTick() }
    }

    /// Show the next unreviewed file after the current one, in the next repo if need be (unfolding it). When nothing
    /// is left the selection stays and a notice says so.
    private func advanceAfterTick(force: Bool = false) {
        guard autoAdvance || force else { return }
        let list = flatFiles
        guard let i = list.firstIndex(where: { $0.ref == currentFile }) else { return }
        guard let next = ReviewOrder.nextPending(after: i, reviewed: list.map { status(of: $0.entries) == .reviewed }) else {
            notice = "Every file in this scope is reviewed"
            return
        }
        show(list[next])
    }

    /// Make a file current, unfolding its repo in the tree.
    func show(_ file: TreeFile) {
        if file.ref.repo != currentFile?.repo, let r = repos.first(where: { $0.root == file.ref.repo }) { notice = "Moved on to \(r.name)" }
        treeFolds.unfold(file.ref.repo)
        currentFile = file.ref
        selection = nil
    }

    /// Marks the commit and every file in it reviewed, or clears both.
    func setCommit(_ r: RepoReview, _ c: Commit, reviewed: Bool) async {
        await load(r, c)
        setFile(entries(r, c), reviewed: reviewed)
        if !c.isWorkingCopy {
            store.setReviewed(agent.id, repoRoot: r.root, change: c.id, commitId: c.commitId, reviewed: reviewed)
        }
        if reviewed { sinceReview = sinceReview.filter { !$0.hasPrefix("\(r.root)|\(c.id)|") } }
    }

    func toggleCommit(_ r: RepoReview, _ c: Commit) {
        let reviewed = commitState(r, c) != .reviewed
        Task { await setCommit(r, c, reviewed: reviewed) }
    }

    var progress: (commitsDone: Int, commits: Int, filesDone: Int, files: Int) {
        var cd = 0, ct = 0, fd = 0, ft = 0
        for r in repos {
            for c in r.commits {
                ct += 1
                if commitState(r, c) == .reviewed { cd += 1 }
                if let n = fileCounts(r, c) { fd += n.done; ft += n.total }
            }
        }
        return (cd, ct, fd, ft)
    }

    // MARK: Navigation

    private var order: [(RepoReview, Commit)] { repos.flatMap { r in r.commits.map { (r, $0) } } }

    var currentCommit: (RepoReview, Commit)? {
        guard case .commits(let repo, let ids) = scope, let r = repos.first(where: { $0.root == repo }),
              let id = ids.last, let c = r.browsable.first(where: { $0.id == id }) else { return nil }
        return (r, c)
    }

    var firstPending: (RepoReview, Commit)? { order.first { commitState($0.0, $0.1) != .reviewed } }

    private func neighbour(_ dir: Int, pendingOnly: Bool) -> (RepoReview, Commit)? {
        let list = order
        var i = currentCommit.flatMap { cur in list.firstIndex { $0.0.root == cur.0.root && $0.1.id == cur.1.id } } ?? (dir > 0 ? -1 : list.count)
        while true {
            i += dir
            guard i >= 0, i < list.count else { return nil }
            let x = list[i]
            if !crossRepos, let cur = currentCommit, x.0.root != cur.0.root { continue }
            if !pendingOnly || commitState(x.0, x.1) != .reviewed { return x }
        }
    }

    func nextCommit(pendingOnly: Bool = true) {
        guard let (r, c) = neighbour(1, pendingOnly: pendingOnly) else { notice = "Nothing left to review"; return }
        if let cur = currentCommit, cur.0.root != r.root { notice = "Moved on to \(r.name)" }
        selectCommit(r, c)
    }

    func previousCommit(pendingOnly: Bool = false) {
        if let (r, c) = neighbour(-1, pendingOnly: pendingOnly) { selectCommit(r, c) }
    }

    /// Mark everything in scope reviewed and move on to the next commit that isn't.
    func markScopeAndAdvance() {
        let commits = selectedCommits
        guard case .commits = scope, !commits.isEmpty else { notice = "Pick a commit first, or press n"; return }
        Task {
            for (r, c) in commits { await setCommit(r, c, reviewed: true) }
            nextCommit()
        }
    }

    func moveFile(_ dir: Int, pendingOnly: Bool = false) {
        let list = flatFiles
        guard !list.isEmpty else { return }
        var i = list.firstIndex { $0.ref == currentFile } ?? (dir > 0 ? -1 : 0)
        for _ in 0..<list.count {
            i = (i + dir + list.count) % list.count
            if !pendingOnly || status(of: list[i].entries) != .reviewed {
                show(list[i])
                return
            }
        }
        notice = "Every file in this scope is reviewed"
    }

    /// Stepper: mark this file reviewed and show the next unreviewed one, whatever the auto-advance setting.
    func markAndStep() {
        guard let f = currentTreeFile else { return }
        setFile(f.entries, reviewed: true)
        advanceAfterTick(force: true)
    }

    func jumpToChanged() {
        for (r, c) in order where commitState(r, c) == .changed { selectCommit(r, c); return }
        notice = "Nothing was amended since you reviewed it"
    }

    // MARK: Keyboard: hunks, lines and threads

    /// What a file's diff shows: the "since review" diff where that is on, else the entry's own.
    func displayFile(_ e: ReviewEntry) -> FileDiff { sinceReview.contains(e.id) ? (interdiffs[e.id] ?? e.file) : e.file }

    /// Hunk steps skip files folded for being generated or reviewed (unless folded or unfolded by hand); any
    /// other folded file opens when a step lands in it.
    private func stepsInto(_ e: ReviewEntry) -> Bool {
        guard foldOverride[e.id] == nil else { return true }
        return !e.repo.generated.contains(e.file.path) && status(of: [e]) != .reviewed
    }

    private func entry(_ id: String, in entries: [ReviewEntry]) -> ReviewEntry? { entries.first { $0.id == id } }

    private func currentEntryIndex(_ entries: [ReviewEntry]) -> Int? {
        guard let f = currentFile else { return nil }
        return entries.firstIndex { $0.repo.root == f.repo && $0.file.path == f.path }
    }

    /// Where the keys start from: the cursor, else just before the current file.
    private func cursorPosition(_ entries: [ReviewEntry]) -> DiffNavigation.Position? {
        if let c = cursor, let i = entries.firstIndex(where: { $0.id == c.entry }) {
            return .init(file: i, offset: DiffNavigation.offset(of: c.line, in: displayFile(entries[i]).hunks) ?? -1)
        }
        return currentEntryIndex(entries).map { .init(file: $0, offset: -1) }
    }

    /// The next (1) or previous (-1) hunk, across files; the cursor lands on its first changed line.
    func stepHunk(_ dir: Int) {
        let entries = scopeEntries
        var stops: [DiffNavigation.Position] = []
        for (i, e) in entries.enumerated() where stepsInto(e) && !e.file.isBinary {
            for o in DiffNavigation.hunkStops(displayFile(e).hunks) { stops.append(.init(file: i, offset: o)) }
        }
        guard let t = DiffNavigation.step(stops, from: cursorPosition(entries), dir: dir).map({ stops[$0] }),
              let line = DiffNavigation.line(at: t.offset, in: displayFile(entries[t.file]).hunks)
        else {
            notice = stops.isEmpty ? "No hunks to step through" : dir > 0 ? "No more hunks below" : "No more hunks above"
            return
        }
        moveCursor(to: entries[t.file], line: line, center: true)
    }

    /// The cursor one line down (1) or up (-1) within its file; with a `v` range open the range follows.
    func moveCursorLine(_ delta: Int) {
        guard let c = cursor, let e = entry(c.entry, in: scopeEntries) else { stepHunk(delta); return }
        guard let line = DiffNavigation.move(c.line, by: delta, in: displayFile(e).hunks) else { return }
        moveCursor(to: e, line: line, center: false)
    }

    private func moveCursor(to e: ReviewEntry, line: DiffLine, center: Bool) {
        let hop = cursor?.entry != e.id
        // A range stays within one file.
        if hop, cursorAnchor != nil { cancelRange() }
        if isFolded(e) { setFolded(e, false) }
        cursor = DiffCursor(entry: e.id, line: line)
        let ref = FileRef(repo: e.repo.root, path: e.file.path)
        if currentFile != ref {
            treeFolds.unfold(ref.repo)
            skipFileScroll = true
            currentFile = ref
        }
        if let a = cursorAnchor, a.entry == e.id {
            select(line: a.line, entry: e)
            select(line: line, entry: e, extend: true)
        }
        scrollToCursor(target: "find|\(e.id)|\(EntryDiff.key(line))", entry: e.id, center: center, hop: hop)
    }

    private func scrollToCursor(target: String, entry: String, center: Bool, hop: Bool) {
        cursorScroll = (target, entry, center, hop, (cursorScroll?.token ?? 0) + 1)
    }

    private func cancelRange() {
        cursorAnchor = nil
        selecting = false
        selection = nil
    }

    /// `v`: start a range at the cursor (the cursor's moves then grow it), or drop the one that is open.
    func toggleRange() {
        if cursorAnchor != nil { cancelRange(); return }
        guard let c = cursor, let e = entry(c.entry, in: scopeEntries) else {
            notice = "Move to a line first (\(ReviewKeymap.label(ReviewKeymap.nextHunk)) steps to the next hunk)"
            return
        }
        cursorAnchor = c
        selecting = true   // keeps the composer closed while the range grows
        select(line: c.line, entry: e)
    }

    /// Opens the comment composer on the cursor's line, or on the `v` range. Without a cursor it starts at the
    /// current file's first hunk.
    func commentAtCursor() {
        if cursor == nil { stepHunk(1) }
        guard let c = cursor, let e = entry(c.entry, in: scopeEntries) else { return }
        if cursorAnchor == nil || selection == nil { select(line: c.line, entry: e) }
        cursorAnchor = nil
        selecting = false
    }

    /// Folds or unfolds the cursor's file (the current file when there is no cursor).
    func toggleCurrentFold() {
        let entries = scopeEntries
        guard let e = cursor.flatMap({ entry($0.entry, in: entries) }) ?? currentEntryIndex(entries).map({ entries[$0] }) else { return }
        let fold = !isFolded(e)
        if fold, cursorAnchor != nil { cancelRange() }
        setFolded(e, fold)
        // Folding a long file from its middle would leave the list somewhere further down: back to its header.
        if fold { scrollToCursor(target: e.id, entry: e.id, center: false, hop: false) }
    }

    /// The next (1) or previous (-1) comment thread in the scope, in list order and then by line; the diff opens
    /// at it and the cursor moves to its line.
    func stepComment(_ dir: Int) {
        let entries = scopeEntries
        var stops: [(pos: DiffNavigation.Position, comment: ReviewComment)] = []
        var seen = Set<UUID>()
        for (i, e) in entries.enumerated() {
            let hunks = displayFile(e).hunks
            for c in comments(on: e) where seen.insert(c.id).inserted {
                let o = DiffNavigation.offset(number: c.anchor.endLine, oldSide: c.anchor.onOldSide, in: hunks) ?? DiffNavigation.endOfFile
                stops.append((.init(file: i, offset: o), c))
            }
        }
        stops.sort { ($0.pos, $0.comment.createdAt) < ($1.pos, $1.comment.createdAt) }
        let from = cursorPosition(entries)
        // On a thread already (the last one stepped to or picked in the rail, with the cursor still there): its
        // neighbour, so threads on the same line are each visited.
        let current = focusedComment.flatMap { id in stops.firstIndex { $0.comment.id == id } }
            .flatMap { i in cursor == nil || from == stops[i].pos ? i : nil }
        guard let t = DiffNavigation.step(stops.map(\.pos), current: current, from: from, dir: dir) else {
            notice = stops.isEmpty ? "No comments in this scope" : dir > 0 ? "No more comments below" : "No more comments above"
            return
        }
        let s = stops[t]
        let e = entries[s.pos.file]
        if cursorAnchor != nil { cancelRange() }
        cursor = DiffNavigation.line(at: s.pos.offset, in: displayFile(e).hunks).map { DiffCursor(entry: e.id, line: $0) }
        revealComment(s.comment)
    }

    /// The turn that produced a commit: the last prompt sent before the commit's timestamp.
    /// Worked out when the repo's commits load, so rail rows don't read the transcript (which changes on every
    /// streamed chunk) in their body.
    func turn(for c: Commit, in r: RepoReview) -> Int? { r.turns[c.id] }

    private static func turn(for c: Commit, starts: [(turn: Int, date: Date)]) -> Int? {
        starts.last { $0.date <= c.date.addingTimeInterval(1) }?.turn
    }

    // MARK: Since review

    /// What changed in this file since it was reviewed (jj only: git has no record of earlier versions of a commit).
    func canShowSinceReview(_ e: ReviewEntry) -> Bool {
        guard e.repo.vcs?.kind == .jj, !e.commit.isWorkingCopy,
              let m = store.fileMark(for: agent.id, repoRoot: e.repo.root, change: e.change, path: e.file.path),
              m.fingerprint != e.fingerprint, let was = m.commitId, was != e.commit.commitId else { return false }
        return true
    }

    func toggleSinceReview(_ e: ReviewEntry) {
        if sinceReview.contains(e.id) { sinceReview.remove(e.id); return }
        guard let vcs = e.repo.vcs, let was = store.fileMark(for: agent.id, repoRoot: e.repo.root, change: e.change, path: e.file.path)?.commitId else { return }
        Task {
            do {
                let diffs = try await differ(vcs).interdiff(from: was, to: e.commit.id)
                interdiffs[e.id] = diffs.first { $0.path == e.file.path } ?? FileDiff(path: e.file.path, status: .modified, hunks: [])
                sinceReview.insert(e.id)
            } catch {
                self.error = ReviewError(error)
            }
        }
    }

    // MARK: Files tab

    var filesRepo: RepoReview? { filesFolderIsExternal ? nil : repos.first { $0.root == filesRepoRoot } ?? repos.first }
    var vcs: (any VCS)? { filesRepo?.vcs }
    var repoRoot: String { filesFolderIsExternal ? (filesRepoRoot ?? agent.record.cwd) : filesRepo?.root ?? agent.record.cwd }

    /// Puts the open file's unsaved edits aside before it is closed or swapped for another, and closes the editor.
    private func closeOpenFile() {
        if let path = selectedRepoFile, let text = editText, isDirtyEdit {
            // The base is what the edit started from: once the disk is known to have moved, not what it holds now.
            stashedEdits[FileRef(repo: repoRoot, path: path)] = (text, diskChanged ? nil : fileText)
        }
        fileText = nil; editText = nil; diskChanged = false; saveError = nil
    }

    /// A file whose unsaved edits were put aside when another was opened (the open file shows Save in its header;
    /// leaving it out keeps the tree from re-rendering on every keystroke).
    func hasStashedEdit(_ path: String) -> Bool {
        stashedEdits[FileRef(repo: repoRoot, path: path)] != nil
    }

    func setFilesRepo(_ r: RepoReview) {
        guard r.root != repoRoot else { return }
        closeOpenFile()
        filesFolderIsExternal = false
        filesRepoRoot = r.root
        selectedRepoFile = nil; selection = nil
        expandedDirs = []
        Task { await loadFiles() }
    }

    /// Open a file from the review in the Files tab (the working copy's version of it).
    func showFullFile(repo: String, path: String, line: Int? = nil, endLine: Int? = nil) {
        // Already open: keep the editor (and any unsaved edits) and only move to the line.
        let same = repo == repoRoot && path == selectedRepoFile && editText != nil
        if !same { closeOpenFile() }
        // A folder that is none of the repositories (a file outside the agent's repo): list it as a plain folder.
        // `repos` may not be read yet, so ask the filesystem whether the folder is itself a repository root.
        filesFolderIsExternal = !repos.contains { $0.root == repo } && VCSDetector.root(of: repo)?.root != repo
        filesRepoRoot = repo
        selectedRepoFile = path
        expandAncestors(of: path)
        selection = nil; reveal = nil
        if let line { requestReveal(line, max(line, endLine ?? line)) }
        Task { await loadFiles() }
    }

    /// Lists the Files tab's folder (from the cache unless `refresh`), then re-reads the open file.
    func loadFiles(refresh: Bool = false) async {
        let root = repoRoot
        let ignored = filesIncludeIgnored
        let key = "\(root)|\(ignored)"
        let listing: (paths: [String], truncated: Bool)
        if !refresh, let cached = fileListings[key] {
            listing = cached
        } else {
            loading = true
            error = nil
            // What the repository lists (tracked and untracked, not ignored), or with `ignored` the folder as it is.
            listing = await FolderFiles.listing(root, vcs: filesRepo?.vcs, includeIgnored: ignored)
            loading = false
            fileListings[key] = listing
            // Switched folders or modes while listing: the newer call shows its own.
            guard root == repoRoot, ignored == filesIncludeIgnored else { return }
        }
        if repoFiles != listing.paths { repoFiles = listing.paths }
        if repoFilesTruncated != listing.truncated { repoFilesTruncated = listing.truncated }
        if let s = Self.initialFile, repoFiles.contains(s.path) {   // snapshot scenes
            Self.initialFile = nil
            expandAncestors(of: s.path)
            selectRepoFile(s.path)
            if let word = s.peekWord { peekDefinition(word: word, path: s.path, line: s.line) }
        }
        guard let sel = selectedRepoFile else { fileText = nil; editText = nil; return }
        // A file that is gone closes, unless it has unsaved edits: those stay open (flagged as changed on disk).
        // A file the listing leaves out but that exists (ignored, like .artifacts/ output) stays open too.
        let onDisk = FileManager.default.fileExists(atPath: (repoRoot as NSString).appendingPathComponent(sel))
        if !repoFiles.contains(sel), !onDisk, !isDirtyEdit { selectedRepoFile = nil; fileText = nil; editText = nil; diskChanged = false; return }
        await loadFileText()
    }

    /// Selects a file, optionally scrolling to a line once its text has loaded.
    func selectRepoFile(_ path: String, line: Int? = nil) {
        selection = nil
        if let line { requestReveal(line, line) } else { reveal = nil }
        if path == selectedRepoFile, editText != nil {
            // Already open: the editor stays. Picking it again re-reads the disk, which keeps unsaved edits.
            if line == nil { Task { await loadFileText() } }
            return
        }
        closeOpenFile()
        selectedRepoFile = path
        caretLines = (1, 1)
        Task { await loadFileText() }
    }

    // MARK: Go to definition and usages

    /// Looks for the definition of `word` (used at `line` of `path`) and opens the peek box on the best candidate.
    func peekDefinition(word: String, path: String, line: Int) {
        peekTask?.cancel()
        guard DefinitionSearch.supports(path: path) else {
            let ext = (path as NSString).pathExtension
            peek = DefinitionPeek(word: word, searching: false,
                                  note: ext.isEmpty ? "Go to definition doesn't know this file type." : "Go to definition doesn't know .\(ext) files.")
            return
        }
        peek = DefinitionPeek(word: word, searching: true)
        let root = repoRoot
        peekTask = Task { [weak self] in
            let hits = (try? await DefinitionSearch.search(root: root, word: word, currentPath: path, currentLine: line)) ?? []
            if Task.isCancelled { return }
            guard let self, peek?.word == word else { return }
            peek = DefinitionPeek(word: word, hits: hits, searching: false)
            await loadPeekSnippet()
        }
    }

    /// Reads the lines at the peeked definition.
    private func loadPeekSnippet() async {
        guard let p = peek, p.index < p.hits.count else { return }
        let hit = p.hits[p.index]
        let full = (repoRoot as NSString).appendingPathComponent(hit.path)
        let lines = await Task.detached { () -> [String] in
            guard let data = FileManager.default.contents(atPath: full), data.count <= 2_000_000 else { return [] }
            let all = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
            let from = max(hit.line - 1, 0)
            return Array(all[min(from, all.count)..<min(from + DefinitionPeek.height, all.count)])
        }.value
        guard peek?.hits.indices.contains(p.index) == true, peek?.index == p.index, peek?.hits[p.index].id == hit.id else { return }
        peek?.snippet = lines
    }

    func movePeek(_ step: Int) {
        guard var p = peek, p.hits.count > 1 else { return }
        p.index = (p.index + step + p.hits.count) % p.hits.count
        p.snippet = []
        peek = p
        Task { await loadPeekSnippet() }
    }

    func closePeek() { peekTask?.cancel(); peek = nil }

    /// Opens the peeked definition in the editor, remembering where we came from.
    func openPeek() {
        guard let p = peek, p.hits.indices.contains(p.index), let current = selectedRepoFile else { return }
        let hit = p.hits[p.index]
        jumpBack.append((current, caretLines.start))
        if jumpBack.count > 50 { jumpBack.removeFirst() }
        closePeek()
        expandAncestors(of: hit.path)
        selectRepoFile(hit.path, line: hit.line)
    }

    func goBack() {
        guard let last = jumpBack.popLast() else { return }
        closePeek()
        expandAncestors(of: last.path)
        selectRepoFile(last.path, line: last.line)
    }

    /// Whole-word search for `word` in the file list's content search.
    func findUsages(of word: String) {
        closePeek()
        searchContents = true
        contentCaseSensitive = true
        contentRegex = false
        contentWholeWord = true
        fileFilter = word
        scheduleContentSearch()
    }

    /// A fresh reveal request; the sequence keeps repeated requests for the same lines distinct.
    func requestReveal(_ start: Int, _ end: Int) {
        revealSeq += 1
        fileScroll = nil   // an explicit jump wins over the remembered position
        reveal = (start, end, revealSeq)
    }

    /// Re-runs the content search for the current query after a short pause; a newer call replaces this one.
    func scheduleContentSearch() {
        contentTask?.cancel()
        let q = fileFilter
        guard searchContents, !q.trimmingCharacters(in: .whitespaces).isEmpty else {
            contentResult = ContentSearchResult(); contentSearching = false; contentError = nil
            return
        }
        contentSearching = true
        let root = repoRoot, cs = contentCaseSensitive, re = contentRegex, word = contentWholeWord
        contentTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            if Task.isCancelled { return }
            var result = ContentSearchResult(), failure: String?
            do { result = try await ContentSearch.search(root: root, query: q, caseSensitive: cs, regex: re, wholeWord: word) } catch { failure = "\(error)" }
            if Task.isCancelled { return }
            guard let self else { return }
            contentResult = result
            contentError = failure
            contentSearching = false
        }
    }

    /// Comments on the selected file (working-copy anchors, the same ones the diff shows for the working copy).
    var fileComments: [ReviewComment] {
        guard let path = selectedRepoFile else { return [] }
        let root = repoRoot
        // jj's working copy is a change: comments made on its diff are anchored to it and belong here as well.
        let wc = filesRepo.flatMap { r in r.vcs?.kind == .jj ? r.commits.first(where: \.isWorkingCopy)?.id : nil }
        return comments.filter {
            ($0.anchor.repoRoot ?? primaryRoot) == root && $0.anchor.path == path && ($0.anchor.change == nil || $0.anchor.change == wc)
        }.sorted { $0.anchor.startLine < $1.anchor.startLine }
    }

    /// Opens the composer on the editor's selected lines (the caret's line when nothing is selected).
    func beginFileComment() {
        guard let path = selectedRepoFile, let text = editText else { return }
        let lines = text.components(separatedBy: "\n")
        let start = min(max(caretLines.start, 1), lines.count)
        let end = min(max(caretLines.end, start), lines.count)
        selection = LineSelection(repoRoot: repoRoot, path: path, change: nil, commitId: nil, subject: nil, start: start, end: end,
                                  oldSide: false, quoted: Array(lines[(start - 1)..<end]))
        draftText = ""
    }

    /// Opens the composer on text selected in the rendered page. The source lines it most likely came from
    /// are kept as the line range and the quoted lines, so line hints and "Go to" still work.
    func beginDocComment(_ q: DocQuote) {
        guard let path = selectedRepoFile, let text = editText else { return }
        let lines = text.components(separatedBy: "\n")
        let range = DocAnchoring.sourceLines(of: q, in: text) ?? (start: 1, end: 1)
        let start = min(max(range.start, 1), lines.count)
        let end = min(max(range.end, start), lines.count)
        selection = LineSelection(repoRoot: repoRoot, path: path, change: nil, commitId: nil, subject: nil, start: start, end: end,
                                  oldSide: false, quoted: Array(lines[(start - 1)..<end].prefix(20)), doc: q)
        draftText = ""
    }

    var isDirtyEdit: Bool { editText != nil && editText != fileText }

    static let changedOnDiskMessage = "Changed on disk since you started editing"

    /// Writes the edited text to the selected file. When the file on disk is no longer what the edit started from
    /// (the agent wrote to it meanwhile), nothing is written and the header offers to overwrite or reload;
    /// `force` is that overwrite.
    func saveEdit(force: Bool = false) async {
        guard let path = selectedRepoFile, let text = editText else { return }
        let root = repoRoot
        let full = (root as NSString).appendingPathComponent(path)
        // A change already seen by a reload moved `fileText` on, so it no longer tells: go by the flag.
        guard force || !diskChanged else { saveError = Self.changedOnDiskMessage; return }
        let base = fileText
        let result = await Task.detached { FileEdits.save(text, to: full, base: base, force: force) }.value
        guard path == selectedRepoFile, root == repoRoot else { return }
        switch result {
        case .saved:
            saveError = nil
            diskChanged = false
            // Typing may have gone on while the write ran; what was written is the new base either way.
            fileText = text
        case .changedOnDisk(let disk):
            fileText = disk
            diskChanged = true
            saveError = Self.changedOnDiskMessage
        case .failed(let message):
            saveError = message
        }
    }

    /// Opens the name field for a new file in `dir` (repo-relative, "" for the root).
    func beginNewFile(in dir: String) {
        filesCollapsed = false
        newFileDir = dir
        newFileName = ""
        newFileError = nil
        if !dir.isEmpty { expandedDirs.insert(dir) }
    }

    func cancelNewFile() { newFileDir = nil; newFileName = ""; newFileError = nil }

    /// Creates the file named in the field (a name with slashes makes the folders too), then opens it.
    func createNewFile() async {
        guard let dir = newFileDir else { return }
        let name = newFileName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { cancelNewFile(); return }
        let rel = dir.isEmpty ? name : dir + "/" + name
        let root = repoRoot
        let full = (root as NSString).appendingPathComponent(rel)
        let comps = rel.split(separator: "/", omittingEmptySubsequences: false)
        guard !name.hasPrefix("/"), !name.hasSuffix("/"), !comps.contains(".."), !comps.contains(".") else {
            newFileError = "Not a valid file name"; return
        }
        let failure = await Task.detached { () -> String? in
            let fm = FileManager.default
            if fm.fileExists(atPath: full) { return "\(name) already exists" }
            do {
                try fm.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                guard fm.createFile(atPath: full, contents: Data()) else { return "Couldn't create \(name)" }
                return nil
            } catch { return error.localizedDescription }
        }.value
        if let failure { newFileError = failure; return }
        cancelNewFile()
        expandAncestors(of: rel)
        await loadFiles(refresh: true)
        selectRepoFile(rel)
    }

    /// Moves a file or folder to the Trash (so it can be put back), then refreshes the tree.
    func deleteRepoPath(_ path: String) async {
        let full = (repoRoot as NSString).appendingPathComponent(path)
        let failure = await Task.detached { () -> String? in
            do { try FileManager.default.trashItem(at: URL(fileURLWithPath: full), resultingItemURL: nil); return nil }
            catch { return error.localizedDescription }
        }.value
        saveError = failure
        if failure == nil {
            let root = repoRoot
            stashedEdits = stashedEdits.filter { !($0.key.repo == root && ($0.key.path == path || $0.key.path.hasPrefix(path + "/"))) }
            if let sel = selectedRepoFile, sel == path || sel.hasPrefix(path + "/") {
                selectedRepoFile = nil; fileText = nil; editText = nil; selection = nil; diskChanged = false
            }
        }
        await loadFiles(refresh: true)
    }

    /// Drops unsaved edits: back to the file as it is on disk (as last read).
    func revertEdit() {
        editText = fileText; saveError = nil; diskChanged = false
        // Nothing left to show when the file is gone; a reload closes it.
        if fileText == nil { Task { await loadFiles(refresh: true) } }
    }

    /// Reads the file as it is on disk now; large or non-UTF-8 files show as binary. Unsaved edits are kept
    /// (the open file's, or the ones put aside when it was closed), and flagged when the disk moved under them.
    func loadFileText() async {
        guard let path = selectedRepoFile else { return }
        let root = repoRoot
        let full = (root as NSString).appendingPathComponent(path)
        let text = await Task.detached { () -> String? in
            guard let data = FileManager.default.contents(atPath: full), data.count <= 2_000_000 else { return nil }
            return String(data: data, encoding: .utf8)
        }.value
        guard path == selectedRepoFile, root == repoRoot else { return }
        let ref = FileRef(repo: root, path: path)
        if editText == nil, let stash = stashedEdits[ref] {
            stashedEdits[ref] = nil
            editText = stash.text
            fileText = text
            diskChanged = isDirtyEdit && stash.base != text
            return
        }
        if isDirtyEdit {
            // A refresh must not overwrite unsaved edits; remember that the file moved under them.
            if text != fileText { diskChanged = true }
            fileText = text
            if !isDirtyEdit { diskChanged = false }
            return
        }
        fileText = text
        editText = text
        diskChanged = false
    }

    // MARK: Comments

    var comments: [ReviewComment] { store.comments(for: agent.id) }
    var drafts: [ReviewComment] { comments.filter { $0.state == .draft } }
    var openCount: Int { comments.filter(\.isOpen).count }

    /// The comments on one file of one commit. The working copy also shows the ones that point at the file as it
    /// is (made in the Files tab, by the agent, or before jj's working copy was anchored by change id).
    func comments(on e: ReviewEntry) -> [ReviewComment] {
        comments.filter { e.shows($0, primaryRoot: primaryRoot) }
    }

    /// Open comments on a commit, for the rail's pill. The working copy counts the ones without a commit too.
    func openComments(_ r: RepoReview, _ c: Commit) -> Int {
        let kind = r.vcs?.kind
        // Comments without a commit are about files as they are; only those on files the working copy changes
        // show in its diff, so only those count (all of them until the diff is read).
        let paths = r.files(c).map { Set($0.map(\.path)) }
        return comments.filter {
            $0.isOpen && ($0.anchor.repoRoot ?? primaryRoot) == r.root && ReviewKeys.shows($0.anchor.change, on: c, kind: kind)
                && ($0.anchor.change != nil || paths?.contains($0.anchor.path) != false)
        }.count
    }

    /// Drops what hasn't been sent: never-sent comments are deleted, a thread that was sent keeps everything but
    /// the follow-ups you wrote since and goes back to "sent".
    func discardDrafts() {
        for d in drafts { discardDraft(d) }
    }

    func discardDraft(_ c: ReviewComment) {
        var delete = false
        store.updateComment(c.id) { delete = $0.discardPending() }
        if delete { store.deleteComment(c.id) }
    }

    func openComments(_ repo: String, path: String) -> Int {
        comments.filter { ($0.anchor.repoRoot ?? primaryRoot) == repo && $0.anchor.path == path && $0.isOpen }.count
    }

    /// The commit a comment was made on, as it is now (to spot a rewrite).
    func commit(change: String, repoRoot: String?) -> Commit? {
        repos.first { $0.root == (repoRoot ?? primaryRoot) }?.browsable.first { $0.id == change }
    }

    func select(line: DiffLine, entry e: ReviewEntry, extend: Bool = false) {
        guard let n = line.newLine ?? line.oldLine else { return }
        let old = line.newLine == nil
        if extend, var s = selection, s.repoRoot == e.repo.root, s.path == e.file.path, s.change == e.commentChange, s.oldSide == old {
            s.start = min(s.start, n)
            s.end = max(s.end, n)
            s.quoted = quoted(e.file, s.start, s.end, old)
            selection = s
        } else {
            selection = LineSelection(repoRoot: e.repo.root, path: e.file.path, change: e.commentChange,
                                      commitId: e.commit.isWorkingCopy ? nil : e.commit.commitId,
                                      subject: e.commit.subject, start: n, end: n, oldSide: old, quoted: [line.text])
            draftText = ""
            // A click moves the keyboard cursor too, so the keys carry on from there.
            let c = DiffCursor(entry: e.id, line: line)
            if cursor != c, cursorAnchor == nil { cursor = c }
        }
    }

    private func quoted(_ f: FileDiff, _ a: Int, _ b: Int, _ old: Bool) -> [String] {
        f.hunks.flatMap(\.lines).filter {
            guard let n = old ? $0.oldLine : $0.newLine else { return false }
            return n >= a && n <= b && (old ? $0.kind != .added : $0.kind != .removed)
        }.map(\.text)
    }

    func addComment(sendNow: Bool) {
        guard let s = selection else { return }
        let body = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        let anchor = CommentAnchor(path: s.path, startLine: s.start, endLine: s.end, onOldSide: s.oldSide, change: s.change,
                                   commitId: s.commitId, changeSubject: s.change == nil ? nil : s.subject, quoted: s.quoted,
                                   repoRoot: s.repoRoot, doc: s.doc)
        let c = ReviewComment(agentId: agent.id, anchor: anchor, body: body)
        store.addComment(c)
        if sendNow { store.sendReview([c.id], to: agent) }
        selection = nil
        draftText = ""
    }

    /// The comments on the commits in scope, in the order of the files list and then by line (resolved ones included).
    var scopeComments: [ReviewComment] {
        var seen = Set<UUID>()
        var out: [ReviewComment] = []
        for g in tree {
            for f in g.files {
                let mine = f.entries.flatMap { comments(on: $0) }
                    .filter { seen.insert($0.id).inserted }
                    .sorted { ($0.anchor.startLine, $0.createdAt) < ($1.anchor.startLine, $1.createdAt) }
                out += mine
            }
        }
        return out
    }

    /// Take the diff to a comment: open its file (unfolded), scroll to the thread and flash it.
    func revealComment(_ c: ReviewComment) {
        focusedComment = c.id
        let repo = c.anchor.repoRoot ?? primaryRoot
        if let e = scopeEntries.first(where: { $0.shows(c, primaryRoot: primaryRoot) }) {
            if isFolded(e) { setFolded(e, false) }
            if let f = treeFile(FileRef(repo: repo, path: c.anchor.path)) { show(f) }
        }
        flashComment = c.id
        commentScroll = (c.id, (commentScroll?.token ?? 0) + 1)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if flashComment == c.id { flashComment = nil }
        }
    }

    func sendDrafts() {
        store.sendReview(drafts.map(\.id), to: agent)
    }

    func resolve(_ c: ReviewComment, _ resolved: Bool) {
        store.updateComment(c.id) {
            $0.state = resolved ? .resolved : .sent
            $0.resolvedAt = resolved ? Date() : nil
        }
    }

    /// Reply and send the thread to the agent at once.
    func reply(_ c: ReviewComment, text: String, sendNow: Bool) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        reply(c, text: t)
        if sendNow { store.sendReview([c.id], to: agent) }
    }

    func reply(_ c: ReviewComment, text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        // A reply starts a new round: the thread is a draft until sent, and Discard drops only the reply.
        store.updateComment(c.id) { $0.addFollowUp(t) }
    }
}
