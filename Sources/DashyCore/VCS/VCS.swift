import Foundation

public struct Commit: Identifiable, Sendable, Hashable {
    /// Stable identity: jj change id, or git sha.
    public var id: String
    public var commitId: String
    public var shortId: String
    public var subject: String
    public var author: String
    public var date: Date
    public var parents: [String]
    public var isWorkingCopy: Bool
    public var isEmpty: Bool
    public var bookmarks: [String]
    public var isImmutable: Bool
    /// The rest of the message after the subject line, trimmed; empty when the message is one line.
    public var body: String

    public init(id: String, commitId: String, shortId: String, subject: String, author: String, date: Date,
                parents: [String], isWorkingCopy: Bool = false, isEmpty: Bool = false, bookmarks: [String] = [],
                isImmutable: Bool = false, body: String = "")
    {
        self.body = body
        self.id = id
        self.commitId = commitId
        self.shortId = shortId
        self.subject = subject
        self.author = author
        self.date = date
        self.parents = parents
        self.isWorkingCopy = isWorkingCopy
        self.isEmpty = isEmpty
        self.bookmarks = bookmarks
        self.isImmutable = isImmutable
    }
}

public enum VCSKind: String, Sendable, Codable { case jj, git }

/// What the review UI can compare.
public enum DiffBase: Sendable, Hashable {
    case workspaceBase          // everything since trunk / merge-base
    case lastTurn(String)       // snapshot recorded at the last prompt
    case uncommitted            // working copy only
    case commit(String)         // a single commit (change id / sha)
    case range(from: String, to: String)
}

/// How diffs are asked for, the same way for jj and git.
public enum DiffOptions {
    /// Leaves out lines whose only change is whitespace. jj (`diff`, `interdiff`) and git (`diff`, `show`) both
    /// spell it `--ignore-all-space` (`-w`). jj then keeps a whitespace-only file with no hunks; git drops it.
    public static func whitespaceFlags(_ ignore: Bool) -> [String] { ignore ? ["--ignore-all-space"] : [] }

    /// `vcs` with whitespace-only changes left out of its diffs (or kept, when `ignore` is false).
    public static func ignoringWhitespace(_ vcs: any VCS, _ ignore: Bool) -> any VCS {
        if let j = vcs as? JJ { return j.ignoringWhitespace(ignore) }
        if let g = vcs as? Git { return g.ignoringWhitespace(ignore) }
        return vcs
    }
}

public protocol VCS: Sendable {
    var kind: VCSKind { get }
    var root: String { get }
    func log(revset: String?) async throws -> [Commit]
    /// The last `limit` commits at and behind the workspace base (newest first), for context when the session made none.
    func history(limit: Int) async throws -> [Commit]
    func diff(_ base: DiffBase) async throws -> [FileDiff]
    /// Opaque marker of the current working state, used as a "last turn" base.
    func snapshot() async throws -> String
    /// Previous versions of a commit, newest first (commit ids).
    func evolution(of change: String) async throws -> [String]
    /// What changed in `change` since an older version of it.
    func interdiff(from oldCommit: String, to change: String) async throws -> [FileDiff]
    /// The current commit id for a change id (jj) or the sha itself (git).
    func resolve(_ change: String) async throws -> String?
    /// Every file in the working copy right now (tracked and untracked, minus ignored), repo-relative and sorted.
    func listFiles() async throws -> [String]
    /// A file's contents as of a commit (a change id for jj, a sha for git); throws when it doesn't exist there.
    func fileContent(_ path: String, at rev: String) async throws -> String
    var defaultRevset: String { get }
}

public enum VCSDetector {
    /// Find the enclosing repository, preferring jj (colocated repos have both). A jj repo seen for the
    /// first time runs `jj` to resolve its base, so call `detected` from the main actor instead.
    public static func detect(_ path: String) -> (any VCS)? {
        switch locate(path) {
        case let (.jj, root)?: return JJ(root: root)
        case let (.git, root)?: return Git(root: root)
        case nil: return nil
        }
    }

    /// `detect` off the calling actor.
    public static func detected(_ path: String) async -> (any VCS)? {
        await Task.detached { detect(path) }.value
    }

    /// Which kind of repository encloses `path`, from the filesystem only (no `jj` calls).
    public static func kind(_ path: String) -> VCSKind? { locate(path)?.0 }

    /// The repository enclosing `path` (a file or directory), from the filesystem only.
    public static func root(of path: String) -> (kind: VCSKind, root: String)? {
        locate(path).map { (kind: $0.0, root: $0.1) }
    }

    // MARK: An agent's repositories

    /// Where the agent's session started in `root`: the commit of its first turn snapshot. Only for the repo the
    /// agent runs in, and nil before its first turn.
    public static func sessionStart(of record: AgentRecord, in root: String) -> String? {
        guard Self.root(of: record.cwd)?.root == root,
              let first = record.turnSnapshots.min(by: { $0.key < $1.key })?.value else { return nil }
        return Git.commit(ofSnapshot: first)
    }

    /// The repository Review reads for one of an agent's directories. A git repo gets the session start as its
    /// base fallback, so on the default branch with no remote (merge base = HEAD) the agent's own commits still
    /// show. The Mac's Review and the phone's both build their repos here, so they list the same commits.
    public static func detected(_ root: String, for record: AgentRecord) async -> (any VCS)? {
        var vcs = await detected(root)
        if var git = vcs as? Git { git.sessionStart = sessionStart(of: record, in: root); vcs = git }
        return vcs
    }

    /// Whether a repository set up earlier by `detected(_:for:)` is still right: a git repo first seen before
    /// the agent's first snapshot existed has to be set up again with it.
    public static func isCurrent(_ vcs: (any VCS)?, root: String, for record: AgentRecord) -> Bool {
        guard let start = sessionStart(of: record, in: root) else { return true }
        return (vcs as? Git).map { $0.sessionStart == start } ?? true
    }

    private static func locate(_ path: String) -> (VCSKind, String)? {
        var url = URL(fileURLWithPath: path).standardizedFileURL
        let fm = FileManager.default
        while true {
            if fm.fileExists(atPath: url.appendingPathComponent(".jj").path) { return (.jj, url.path) }
            let git = url.appendingPathComponent(".git").path
            if fm.fileExists(atPath: git) { return (.git, url.path) }
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { return nil }
            url = parent
        }
    }
}

// MARK: - jj

public struct JJ: VCS {
    public let root: String
    /// What "workspace base" means: trunk(), or a local main/master when there's no remote trunk.
    public let base: String
    public var kind: VCSKind { .jj }
    public var defaultRevset: String { "\(base)..@" }
    /// Pass `--ignore-working-copy`: skip the snapshot of the working copy every jj command takes by default.
    public private(set) var ignoresWorkingCopy = false

    public init(root: String) {
        self.root = root
        base = JJ.resolveBase(root)
    }

    /// The same repo, with commands that don't snapshot the working copy first. For the commands after the
    /// first one in a reload: that one snapshotted already, and each snapshot walks the whole working copy.
    public func withoutSnapshot() -> JJ {
        var j = self
        j.ignoresWorkingCopy = true
        return j
    }

    /// Diffs and interdiffs leave out changes that are only whitespace (`--ignore-all-space`).
    public private(set) var ignoresWhitespace = false

    /// The same repo, with whitespace-only changes left out of diffs (`on`) or kept.
    public func ignoringWhitespace(_ on: Bool = true) -> JJ {
        var j = self
        j.ignoresWhitespace = on
        return j
    }

    /// `jj diff` / `jj interdiff` arguments: the subcommand, `--git`, the whitespace flag, then `rest`.
    static func diffArgs(_ sub: String, ignoreWhitespace: Bool, _ rest: [String]) -> [String] {
        [sub, "--git"] + DiffOptions.whitespaceFlags(ignoreWhitespace) + rest
    }

    /// Resolved bases per repo root. Resolving runs up to four `jj` processes, and it happens on every turn
    /// start (snapshots); a repo's trunk rarely changes, so keep the answer for a while.
    private static let baseCache = BaseCache()

    final class BaseCache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String: (base: String, at: Date)] = [:]
        func get(_ root: String) -> String? {
            lock.withLock { entries[root].flatMap { Date().timeIntervalSince($0.at) < 600 ? $0.base : nil } }
        }
        func set(_ root: String, _ base: String) { lock.withLock { entries[root] = (base, Date()) } }
    }

    static func resolveBase(_ root: String) -> String {
        if let b = baseCache.get(root) { return b }
        let b = resolveBaseUncached(root)
        baseCache.set(root, b)
        return b
    }

    static func resolveBaseUncached(_ root: String) -> String {
        func exists(_ rev: String) -> String? {
            let out = try? Shell.runSync("jj", ["--no-pager", "--ignore-working-copy", "log", "--no-graph", "-r", rev, "-T", "change_id ++ \"\\n\""],
                                         cwd: root, allowFailure: true)
            let ids = (out ?? "").split(separator: "\n")
            return ids.count == 1 ? String(ids[0]) : nil
        }
        // trunk() falls back to root() (all z's) when no remote bookmark matches.
        if let t = exists("trunk()"), !t.allSatisfy({ $0 == "z" }) { return "trunk()" }
        for b in ["main", "master", "trunk"] where exists("bookmarks(exact:\"\(b)\")") != nil { return b }
        return "trunk()"
    }

    static let template = [
        "change_id.short(12)", "commit_id", "description.first_line()", "author.name()",
        "author.timestamp().format(\"%s\")", "parents.map(|c| c.change_id().short(12)).join(\",\")",
        "current_working_copy", "empty", "bookmarks.map(|b| b.name()).join(\",\")", "immutable", "description",
    ].joined(separator: " ++ \"\\x1f\" ++ ") + " ++ \"\\x1e\""

    /// What follows the first line of a commit message.
    static func body(ofMessage m: String) -> String {
        guard let nl = m.firstIndex(of: "\n") else { return "" }
        return m[m.index(after: nl)...].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func jj(_ args: [String]) async throws -> String {
        try await Shell.run("jj", ["--no-pager", "--color=never"] + (ignoresWorkingCopy ? ["--ignore-working-copy"] : []) + args, cwd: root)
    }

    public func history(limit: Int) async throws -> [Commit] {
        try await log(revset: "latest(::\(base), \(limit))")
    }

    public func log(revset: String?) async throws -> [Commit] {
        let out = try await jj(["log", "--no-graph", "-r", revset ?? defaultRevset, "-T", JJ.template])
        return out.split(separator: "\u{1e}").compactMap { rec in
            let f = rec.trimmingCharacters(in: .newlines).components(separatedBy: "\u{1f}")
            guard f.count >= 10 else { return nil }
            return Commit(id: f[0], commitId: f[1], shortId: f[0], subject: f[2], author: f[3],
                          date: Date(timeIntervalSince1970: TimeInterval(f[4]) ?? 0),
                          parents: f[5].split(separator: ",").map(String.init),
                          isWorkingCopy: f[6] == "true", isEmpty: f[7] == "true",
                          bookmarks: f[8].split(separator: ",").map(String.init), isImmutable: f[9] == "true",
                          body: f.count > 10 ? JJ.body(ofMessage: f[10]) : "")
        }
    }

    public func diff(_ base: DiffBase) async throws -> [FileDiff] {
        let rest: [String]
        switch base {
        case .workspaceBase: rest = ["--from", self.base, "--to", "@"]
        case .lastTurn(let snap): rest = ["--from", snap, "--to", "@"]
        case .uncommitted: rest = ["-r", "@"]
        case .commit(let c): rest = ["-r", c]
        case .range(let from, let to): rest = ["--from", "\(from)-", "--to", to]
        }
        return DiffParser.parse(try await jj(JJ.diffArgs("diff", ignoreWhitespace: ignoresWhitespace, rest)))
    }

    /// The working-copy commit id; jj snapshots the working copy when the command runs.
    public func snapshot() async throws -> String {
        try await jj(["log", "--no-graph", "-r", "@", "-T", "commit_id"]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func listFiles() async throws -> [String] {
        try await jj(["file", "list", "-r", "@"]).split(separator: "\n").map(String.init).sorted()
    }

    public func fileContent(_ path: String, at rev: String) async throws -> String {
        let quoted = path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return try await jj(["file", "show", "-r", rev, "root-file:\"\(quoted)\""])
    }

    public func evolution(of change: String) async throws -> [String] {
        try await jj(["evolog", "--no-graph", "-r", change, "-T", "commit.commit_id() ++ \"\\n\""])
            .split(separator: "\n").map(String.init)
    }

    public func interdiff(from oldCommit: String, to change: String) async throws -> [FileDiff] {
        // jj reports a re-described commit as a change to a pseudo-file; it isn't code.
        DiffParser.parse(try await jj(JJ.diffArgs("interdiff", ignoreWhitespace: ignoresWhitespace, ["--from", oldCommit, "--to", change])))
            .filter { $0.path != "JJ-COMMIT-DESCRIPTION" }
    }

    public func resolve(_ change: String) async throws -> String? {
        let out = try await Shell.run("jj", ["--no-pager", "log", "--no-graph", "-r", change, "-T", "commit_id"],
                                      cwd: root, allowFailure: true)
        let s = out.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }

    public func addWorkspace(name: String, path: String) async throws {
        _ = try await jj(["workspace", "add", "--name", name, path])
    }

    public func forgetWorkspace(name: String) async throws {
        _ = try await jj(["workspace", "forget", name])
    }
}

// MARK: - git

public struct Git: VCS {
    public let root: String
    public var kind: VCSKind { .git }
    public var defaultRevset: String { "@base..HEAD" }

    /// Where the session started: the commit of its first turn's snapshot (`snapshot()`'s first line). Used as the
    /// base when the default branch gives none, i.e. the agent commits straight onto `main` in a repo without a remote.
    public var sessionStart: String?

    public init(root: String, sessionStart: String? = nil) {
        self.root = root
        self.sessionStart = sessionStart
    }

    /// Diffs and interdiffs leave out changes that are only whitespace (`--ignore-all-space`). Untracked files
    /// are new, so they show whole either way.
    public private(set) var ignoresWhitespace = false

    /// The same repo, with whitespace-only changes left out of diffs (`on`) or kept.
    public func ignoringWhitespace(_ on: Bool = true) -> Git {
        var g = self
        g.ignoresWhitespace = on
        return g
    }

    /// `git diff` / `git show` arguments: the subcommand, the whitespace flag, then `rest`.
    static func diffArgs(_ sub: String, ignoreWhitespace: Bool, _ rest: [String]) -> [String] {
        [sub] + DiffOptions.whitespaceFlags(ignoreWhitespace) + rest
    }

    private func diffText(_ rest: [String], show: Bool = false) async throws -> String {
        try await git(Git.diffArgs(show ? "show" : "diff", ignoreWhitespace: ignoresWhitespace, rest))
    }

    /// The commit part of a `snapshot()` value.
    public static func commit(ofSnapshot snap: String) -> String? {
        snap.split(separator: "\n").first.map(String.init)
    }

    func git(_ args: [String], allowFailure: Bool = false) async throws -> String {
        // Neutralise user diff settings that change the output format (mnemonic/no prefixes, external tools, color).
        let pinned = ["-c", "core.quotepath=off", "-c", "diff.mnemonicPrefix=false", "-c", "diff.noprefix=false",
                      "-c", "color.ui=never", "-c", "diff.external=", "--no-pager"]
        var a = args
        if let first = a.first, ["diff", "show", "log"].contains(first) {
            a.insert(contentsOf: ["--no-ext-diff", "--no-color", "--src-prefix=a/", "--dst-prefix=b/"], at: 1)
        }
        return try await Shell.run("git", pinned + a, cwd: root, allowFailure: allowFailure)
    }

    public func fileContent(_ path: String, at rev: String) async throws -> String {
        try await git(["show", "\(rev):\(path)"])
    }

    /// The default-branch refs `base()` tries, in order, with the full names `for-each-ref` reports.
    static let baseRefs = [("origin/HEAD", "refs/remotes/origin/HEAD"), ("origin/main", "refs/remotes/origin/main"),
                           ("main", "refs/heads/main"), ("origin/master", "refs/remotes/origin/master"),
                           ("master", "refs/heads/master")]

    /// Merge base with the default branch (origin/HEAD, main, master), or the root commit.
    public func base() async throws -> String {
        func mergeBase(_ a: String, _ b: String) async throws -> String {
            try await git(["merge-base", a, b], allowFailure: true).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // One call finds which of the refs exist, so missing ones don't each cost a merge-base.
        let existing = Set(try await git(["for-each-ref", "--format=%(refname)"] + Git.baseRefs.map(\.1), allowFailure: true)
            .split(separator: "\n").map(String.init))
        var base: String?
        for (ref, full) in Git.baseRefs where existing.contains(full) {
            let mb = try await mergeBase("HEAD", ref)
            if !mb.isEmpty { base = mb; break }
        }
        guard let base else {
            return try await git(["rev-list", "--max-parents=0", "HEAD"]).split(separator: "\n").last.map(String.init) ?? "HEAD"
        }
        // On the default branch itself the merge base is HEAD, so nothing would count as this session's work.
        // Fall back to where the session started when that is behind the base (a snapshot of a dirty tree is a
        // stash commit on top of the HEAD of that moment, so its merge base with HEAD is that HEAD).
        if let start = sessionStart, !start.isEmpty {
            let from = try await mergeBase("HEAD", start)
            if !from.isEmpty, from != base, try await mergeBase(from, base) == from { return from }
        }
        return base
    }

    public func history(limit: Int) async throws -> [Commit] {
        try await history(limit: limit, base: try await base())
    }

    /// `history(limit:)` with a base already worked out (a reload resolves it once for `log` and `history`).
    public func history(limit: Int, base: String) async throws -> [Commit] {
        try await commits(["-n", String(limit), base])
    }

    public func log(revset: String?) async throws -> [Commit] {
        try await log(revset: revset, base: nil)
    }

    /// `log(revset:)`, with `@base` replaced by `base` when given instead of resolving it again.
    public func log(revset: String?, base known: String?) async throws -> [Commit] {
        var range = revset ?? defaultRevset
        if range.contains("@base") {
            let b: String
            if let known { b = known } else { b = try await base() }
            range = range.replacingOccurrences(of: "@base", with: b)
        }
        var commits = try await self.commits([range])
        // Represent uncommitted changes as a pseudo working-copy node, like jj's @.
        let status = try await git(["status", "--porcelain"])
        if !status.isEmpty {
            var head = commits.first?.id
            if head == nil { head = try await git(["rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines) }
            commits.insert(Commit(id: "WORKTREE", commitId: "WORKTREE", shortId: "worktree", subject: "Working copy",
                                  author: "", date: Date(), parents: [head ?? ""], isWorkingCopy: true), at: 0)
        }
        return commits
    }

    private func commits(_ rangeArgs: [String]) async throws -> [Commit] {
        let fmt = "%H%x1f%h%x1f%s%x1f%an%x1f%at%x1f%P%x1f%D%x1f%b%x1e"
        let out = try await git(["log", "--format=\(fmt)"] + rangeArgs)
        return out.split(separator: "\u{1e}").compactMap { rec in
            let f = rec.trimmingCharacters(in: .newlines).components(separatedBy: "\u{1f}")
            guard f.count >= 6 else { return nil }
            return Commit(id: f[0], commitId: f[0], shortId: f[1], subject: f[2], author: f[3],
                          date: Date(timeIntervalSince1970: TimeInterval(f[4]) ?? 0),
                          parents: f[5].split(separator: " ").map(String.init),
                          bookmarks: f.count > 6 ? Git.branches(fromDecorations: f[6]) : [],
                          body: f.count > 7 ? f[7].trimmingCharacters(in: .whitespacesAndNewlines) : "")
        }
    }

    /// Branch names from `%D` ("HEAD -> main, origin/main, tag: v1, feature"). Remote branches that also exist locally,
    /// tags and a bare HEAD are dropped.
    static func branches(fromDecorations d: String) -> [String] {
        let refs = d.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .map { $0.hasPrefix("HEAD -> ") ? String($0.dropFirst("HEAD -> ".count)) : $0 }
            .filter { $0 != "HEAD" && !$0.hasPrefix("tag: ") }
        let names = Set(refs)
        return refs.filter { r in
            guard let slash = r.firstIndex(of: "/") else { return true }
            return !names.contains(String(r[r.index(after: slash)...]))  // "origin/main" next to "main"
        }
    }

    public func diff(_ base: DiffBase) async throws -> [FileDiff] {
        switch base {
        case .workspaceBase:
            return try await DiffParser.parse(diffText([try await self.base()])) + untracked()
        case .lastTurn(let snap):
            // Snapshot = "<commit>\n<untracked signatures…>"; untracked files unchanged since then aren't this turn's work.
            let lines = snap.split(separator: "\n").map(String.init)
            let commit = lines.first ?? snap
            let before = Set(lines.dropFirst())
            return try await DiffParser.parse(diffText([commit])) + untracked(excluding: before)
        case .uncommitted, .commit("WORKTREE"):
            return try await DiffParser.parse(diffText(["HEAD"])) + untracked()
        case .commit(let c):
            // A merge's default patch is a combined diff (`diff --cc`), which the parser doesn't read: show what the
            // merge brought into its first parent instead. Ordinary commits are unaffected.
            return DiffParser.parse(try await diffText(["--format=", "--patch", "--diff-merges=first-parent", c], show: true))
        case .range(let from, let to):
            let toRef = to == "WORKTREE" ? nil : to
            // A root commit has no parent; diff from the empty tree instead.
            let hasParent = try await resolve("\(from)^") != nil
            let start = hasParent ? "\(from)^" : Git.emptyTree
            return DiffParser.parse(try await diffText([start] + (toRef.map { [$0] } ?? [])))
        }
    }

    static let emptyTree = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"

    func untrackedPaths() async throws -> [String] {
        try await git(["ls-files", "--others", "--exclude-standard"]).split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    /// "path\tsize\tmtime" — cheap enough to take at every turn.
    func signature(_ p: String) -> String {
        let attrs = try? FileManager.default.attributesOfItem(atPath: (root as NSString).appendingPathComponent(p))
        let size = (attrs?[.size] as? NSNumber)?.intValue ?? -1
        let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(p)\t\(size)\t\(Int(mtime))"
    }

    /// Untracked files as new-file diffs (git diff ignores them).
    func untracked(excluding before: Set<String> = []) async throws -> [FileDiff] {
        var diffs: [FileDiff] = []
        for p in try await untrackedPaths() where !before.contains(signature(p)) {
            let full = (root as NSString).appendingPathComponent(p)
            guard let data = FileManager.default.contents(atPath: full), data.count < 1_000_000 else { continue }
            diffs.append(Git.untrackedDiff(path: p, data: data))
        }
        return diffs
    }

    /// A new-file diff for an untracked file's bytes. A NUL byte or invalid UTF-8 means binary (git's own test is
    /// the NUL byte), which shows as "Binary file" instead of the bytes decoded as text.
    static func untrackedDiff(path: String, data: Data) -> FileDiff {
        guard !data.contains(0), let text = String(data: data, encoding: .utf8) else {
            return FileDiff(path: path, status: .added, hunks: [], isBinary: true)
        }
        return FileDiff.fromTexts(path: path, old: nil, new: text)
    }

    /// `git stash create` captures tracked changes without touching the tree (HEAD when clean);
    /// untracked files are recorded by signature on the following lines.
    public func snapshot() async throws -> String {
        var commit = try await git(["stash", "create"], allowFailure: true).trimmingCharacters(in: .whitespacesAndNewlines)
        if commit.isEmpty { commit = try await git(["rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines) }
        let untracked = try await untrackedPaths().map(signature)
        return ([commit] + untracked).joined(separator: "\n")
    }

    /// git has no evolution log; reflog of the branch is the closest thing.
    public func evolution(of change: String) async throws -> [String] { [change] }

    public func interdiff(from oldCommit: String, to change: String) async throws -> [FileDiff] {
        DiffParser.parse(try await diffText([oldCommit, change]))
    }

    public func resolve(_ change: String) async throws -> String? {
        let s = try await git(["rev-parse", "--verify", "--quiet", "\(change)^{commit}"], allowFailure: true)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }

    public func listFiles() async throws -> [String] {
        async let listed = git(["ls-files", "--cached", "--others", "--exclude-standard"])
        // Tracked files deleted from disk are still in the index; they aren't in the working copy.
        async let deleted = git(["ls-files", "--deleted"])
        let gone = Set(try await deleted.split(separator: "\n").map(String.init))
        return Set(try await listed.split(separator: "\n").map(String.init)).subtracting(gone).sorted()
    }

    public func addWorktree(path: String, branch: String) async throws {
        _ = try await git(["worktree", "add", "-b", branch, path])
    }

    public func removeWorktree(path: String) async throws {
        _ = try await git(["worktree", "remove", "--force", path])
    }
}
