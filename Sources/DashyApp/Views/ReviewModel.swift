import AppKit
import DashyCore
import Foundation
import Observation

enum ChangesBase: String, CaseIterable, Identifiable {
    case workspace = "Workspace base", lastTurn = "Last turn", uncommitted = "Uncommitted"
    var id: String { rawValue }
}

/// State behind the review screen for one agent.
@MainActor
@Observable
final class ReviewState {
    let agent: AgentSession
    let store: AgentStore
    let vcs: (any VCS)?

    // Changes
    var base: ChangesBase = .workspace
    var files: [FileDiff] = []
    var selectedPath: String?
    var loading = false
    var error: String?

    // History
    var revset: String
    var commits: [Commit] = []
    var selectedCommit: String?
    var rangeEnd: String?
    var commitFiles: [FileDiff] = []
    var sinceReview = true
    var showingInterdiff = false

    // Files
    var repoFiles: [String] = []
    var collapsedDirs: Set<String> = []
    var fileFilter = ""
    var selectedRepoFile: String?
    var fileText: String?          // the file as saved on disk; nil for binary or unreadable files
    var editText: String?          // the editor's buffer; differs from fileText while there are unsaved edits
    var saveError: String?
    /// The editor's selected lines, kept for the Comment button; the editor writes it on every caret move, so it isn't observed.
    @ObservationIgnored var caretLines = (start: 1, end: 1)
    /// Asks the editor to select and scroll to these lines; `token` makes repeated requests distinct.
    var reveal: (start: Int, end: Int, token: Int)?

    // Comment composition
    var selection: LineSelection?
    var draftText = ""

    /// Bumped on every load; results from an older load are dropped (fast clicks, slow jj).
    @ObservationIgnored private var generation = 0

    /// Range diffs mix several commits, so comments can't be anchored to one.
    var canComment: Bool { rangeEnd == nil || rangeEnd == selectedCommit }

    struct LineSelection: Equatable {
        var path: String
        var start: Int
        var end: Int
        var oldSide: Bool
        var quoted: [String]
    }

    /// `vcs` comes from `VCSDetector.detected`, so building the state never runs `jj` on the main actor.
    init(agent: AgentSession, store: AgentStore, vcs: (any VCS)?) {
        self.agent = agent
        self.store = store
        self.vcs = vcs
        revset = vcs?.defaultRevset ?? ""
    }

    var repoRoot: String { vcs?.root ?? agent.record.cwd }

    // MARK: Loading

    func loadChanges() async {
        guard let vcs else {
            files = agent.changedFiles.compactMap { cf in agentDiff(cf.path) }
            error = "Not a jj or git repository — showing the agent's edits only."
            return
        }
        loading = true
        error = nil
        generation += 1
        let gen = generation
        do {
            let b: DiffBase
            switch base {
            case .workspace: b = .workspaceBase
            case .uncommitted: b = .uncommitted
            case .lastTurn:
                if let snap = agent.record.turnSnapshots[agent.turn] ?? agent.record.turnSnapshots.max(by: { $0.key < $1.key })?.value {
                    b = .lastTurn(snap)
                } else {
                    b = .uncommitted
                    error = "No snapshot for the last turn yet — showing uncommitted changes."
                }
            }
            let result = try await vcs.diff(b)
            guard gen == generation else { return }
            files = result
            if selectedPath == nil || !files.contains(where: { $0.path == selectedPath }) { selectedPath = files.first?.path }
        } catch {
            guard gen == generation else { return }
            self.error = "\(error)"
            files = []
        }
        loading = false
    }

    func loadFiles() async {
        loading = true
        error = nil
        do {
            if let vcs {
                repoFiles = try await vcs.listFiles()
            } else {
                let root = repoRoot
                repoFiles = await Task.detached { Self.walkFiles(root) }.value
            }
        } catch {
            self.error = "\(error)"
            repoFiles = []
        }
        loading = false
        if selectedRepoFile == nil || !repoFiles.contains(selectedRepoFile!) { selectedRepoFile = nil; fileText = nil; editText = nil }
        else { await loadFileText() }
    }

    /// Non-repo fallback: every regular file under `root`, skipping hidden entries, capped so a huge tree stays cheap.
    nonisolated private static func walkFiles(_ root: String) -> [String] {
        let base = URL(fileURLWithPath: root)
        guard let en = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey],
                                                      options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var out: [String] = []
        let prefix = base.standardizedFileURL.path + "/"
        for case let url as URL in en {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            let p = url.standardizedFileURL.path
            if p.hasPrefix(prefix) { out.append(String(p.dropFirst(prefix.count))) }
            if out.count >= 20_000 { break }
        }
        return out.sorted()
    }

    func selectRepoFile(_ path: String) {
        selectedRepoFile = path
        editText = nil; saveError = nil; selection = nil; reveal = nil
        caretLines = (1, 1)
        Task { await loadFileText() }
    }

    /// Comments on the selected file (working-copy anchors, the same ones the Changes tab shows).
    var fileComments: [ReviewComment] {
        guard let path = selectedRepoFile else { return [] }
        return comments(path: path, change: nil).sorted { $0.anchor.startLine < $1.anchor.startLine }
    }

    /// Opens the composer on the editor's selected lines (the caret's line when nothing is selected).
    func beginFileComment() {
        guard let path = selectedRepoFile, let text = editText else { return }
        let lines = text.components(separatedBy: "\n")
        let start = min(max(caretLines.start, 1), lines.count)
        let end = min(max(caretLines.end, start), lines.count)
        selection = LineSelection(path: path, start: start, end: end, oldSide: false, quoted: Array(lines[(start - 1)..<end]))
        draftText = ""
    }

    var isDirtyEdit: Bool { editText != nil && editText != fileText }

    /// Writes the edited text to the selected file, then reloads it from disk.
    func saveEdit() async {
        guard let path = selectedRepoFile, let text = editText else { return }
        let full = (repoRoot as NSString).appendingPathComponent(path)
        let failure = await Task.detached { () -> String? in
            do { try text.write(toFile: full, atomically: false, encoding: .utf8); return nil } catch { return "\(error.localizedDescription)" }
        }.value
        guard path == selectedRepoFile else { return }
        saveError = failure
        if failure == nil { fileText = text }
    }

    /// Drops unsaved edits.
    func revertEdit() { editText = fileText; saveError = nil }

    /// Reads the file as it is on disk now; large or non-UTF-8 files show as binary.
    func loadFileText() async {
        guard let path = selectedRepoFile else { return }
        let full = (repoRoot as NSString).appendingPathComponent(path)
        let text = await Task.detached { () -> String? in
            guard let data = FileManager.default.contents(atPath: full), data.count <= 2_000_000 else { return nil }
            return String(data: data, encoding: .utf8)
        }.value
        guard path == selectedRepoFile else { return }
        guard let text else { fileText = nil; editText = nil; return }
        // A refresh must not overwrite unsaved edits.
        if !isDirtyEdit { editText = text }
        fileText = text
    }

    /// Fallback for non-repos: rebuild a diff from the agent's own edit tool calls.
    private func agentDiff(_ path: String) -> FileDiff? {
        let diffs = agent.orderedTools.flatMap(\.diffs).filter { $0.path == path }
        guard let first = diffs.first, let last = diffs.last else { return nil }
        return FileDiff.fromTexts(path: Format.relative(path, to: agent.record.cwd), old: first.oldText, new: last.newText)
    }

    func loadHistory() async {
        guard let vcs else { error = "Not a jj or git repository"; return }
        loading = true
        error = nil
        generation += 1
        let gen = generation
        do {
            let log = try await vcs.log(revset: revset.isEmpty ? nil : revset)
            guard gen == generation else { return }
            commits = log
            if selectedCommit == nil || !commits.contains(where: { $0.id == selectedCommit }) {
                selectedCommit = commits.first { !$0.isWorkingCopy || !$0.isEmpty }?.id ?? commits.first?.id
                rangeEnd = nil
            }
            await loadCommitDiff()
        } catch {
            self.error = "\(error)"
            commits = []
        }
        loading = false
    }

    func loadCommitDiff() async {
        guard let vcs, let sel = selectedCommit else { commitFiles = []; return }
        generation += 1
        let gen = generation
        selection = nil
        do {
            var interdiff = false
            let result: [FileDiff]
            if let end = rangeEnd, end != sel {
                // Range: oldest..newest in log order (log is newest first).
                let i = commits.firstIndex { $0.id == sel } ?? 0, j = commits.firstIndex { $0.id == end } ?? 0
                let newest = commits[min(i, j)].id, oldest = commits[max(i, j)].id
                result = try await vcs.diff(.range(from: oldest, to: newest))
            } else if sinceReview, let c = commits.first(where: { $0.id == sel }), let mark = store.mark(for: agent.id, change: c.id),
                      mark.commitId != c.commitId
            {
                result = try await vcs.interdiff(from: mark.commitId, to: c.id)
                interdiff = true
            } else {
                result = try await vcs.diff(.commit(sel))
            }
            guard gen == generation else { return }
            commitFiles = result
            showingInterdiff = interdiff
            if selectedPath == nil || !commitFiles.contains(where: { $0.path == selectedPath }) { selectedPath = commitFiles.first?.path }
        } catch {
            guard gen == generation else { return }
            self.error = "\(error)"
            commitFiles = []
        }
    }

    // MARK: Review marks

    enum MarkState { case none, reviewed, changed }

    func markState(_ c: Commit) -> MarkState {
        guard let m = store.mark(for: agent.id, change: c.id) else { return .none }
        return m.commitId == c.commitId ? .reviewed : .changed
    }

    func toggleReviewed(_ c: Commit) {
        let reviewed = markState(c) != .reviewed
        store.setReviewed(agent.id, change: c.id, commitId: c.commitId, reviewed: reviewed)
        if c.id == selectedCommit { Task { await loadCommitDiff() } }
    }

    /// `m`: toggle the commit that's selected right now (looked up at key time, so amends are seen).
    func toggleSelectedReviewed() {
        guard let c = commits.first(where: { $0.id == selectedCommit }), !c.isWorkingCopy else { return }
        toggleReviewed(c)
    }

    /// The turn that produced a commit: the last prompt sent before the commit's timestamp.
    func turn(for c: Commit) -> Int? {
        let starts = agent.entries.filter { $0.kind == .user }.map { ($0.turn, $0.date) }
        return starts.last { $0.1 <= c.date.addingTimeInterval(1) }?.0
    }

    // MARK: Comments

    var comments: [ReviewComment] { store.comments(for: agent.id) }
    var drafts: [ReviewComment] { comments.filter { $0.state == .draft } }
    var openCount: Int { comments.filter(\.isOpen).count }

    func comments(path: String, change: String?) -> [ReviewComment] {
        comments.filter { $0.anchor.path == path && $0.anchor.change == change }
    }

    func select(line: DiffLine, path: String, in file: FileDiff, extend: Bool) {
        guard let n = line.newLine ?? line.oldLine else { return }
        let old = line.newLine == nil
        if extend, var s = selection, s.path == path, s.oldSide == old {
            s.start = min(s.start, n)
            s.end = max(s.end, n)
            s.quoted = quoted(file, s.start, s.end, old)
            selection = s
        } else {
            selection = LineSelection(path: path, start: n, end: n, oldSide: old, quoted: [line.text])
            draftText = ""
        }
    }

    private func quoted(_ f: FileDiff, _ a: Int, _ b: Int, _ old: Bool) -> [String] {
        f.hunks.flatMap(\.lines).filter {
            guard let n = old ? $0.oldLine : $0.newLine else { return false }
            return n >= a && n <= b && (old ? $0.kind != .added : $0.kind != .removed)
        }.map(\.text)
    }

    func addComment(change: Commit?, sendNow: Bool) {
        guard let s = selection else { return }
        let body = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        let anchor = CommentAnchor(path: s.path, startLine: s.start, endLine: s.end, onOldSide: s.oldSide,
                                   change: change?.isWorkingCopy == true ? nil : change?.id,
                                   commitId: change?.isWorkingCopy == true ? nil : change?.commitId,
                                   changeSubject: change?.subject, quoted: s.quoted)
        let c = ReviewComment(agentId: agent.id, anchor: anchor, body: body)
        store.addComment(c)
        if sendNow { store.sendReview([c.id], to: agent) }
        selection = nil
        draftText = ""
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

    func reply(_ c: ReviewComment, text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        store.updateComment(c.id) {
            $0.replies.append(CommentReply(author: "You", text: t))
            $0.state = .draft // a reply starts a new round; the prompt carries the original as context
            $0.resolvedAt = nil
        }
    }
}
