import CryptoKit
import Foundation

/// The Review screen and the repo browser for the phone: the same repositories, commits, diffs, comments
/// and marks the Mac shows, read from the store and the VCS layer without any UI.
@MainActor
final class RemoteReview {
    final class Repo {
        let root: String
        let vcs: (any VCS)?
        var commits: [Commit] = []
        var diffs: [String: [FileDiff]] = [:]
        /// The same diffs with whitespace-only changes left out (`review.diff {ignoreWhitespace}`).
        var wsDiffs: [String: [FileDiff]] = [:]
        var error: String?
        init(root: String, vcs: (any VCS)?) { self.root = root; self.vcs = vcs }
        func key(_ c: Commit) -> String { c.id + "@" + c.commitId }
        var name: String { (root as NSString).lastPathComponent }
    }

    private let store: AgentStore
    private var cache: [UUID: [Repo]] = [:]
    private static let iso = ISO8601DateFormatter()
    static let toolEdits = "tool-edits"

    init(store: AgentStore) { self.store = store }

    // MARK: Repositories

    private func roots(_ s: AgentSession) -> [String] {
        let primary = VCSDetector.root(of: s.record.cwd)?.root ?? s.record.cwd
        var out: [String] = []
        for d in s.touchedDirectories where d.isActive || d.root == primary || d.root == s.record.cwd { out.append(d.root) }
        for p in s.record.reviewDirectories ?? [] where !out.contains(p) { out.append(p) }
        if out.isEmpty { out = [primary] }
        return out
    }

    /// Re-reads each repository's commits. Diffs already loaded are kept unless the commit was rewritten.
    func reload(_ s: AgentSession) async -> [Repo] {
        var next: [Repo] = []
        for root in roots(s) {
            let r: Repo
            // Built like the Mac's Review (`VCSDetector.detected(_:for:)`), so a git repo gets the session start as
            // its base and the agent's commits on a remote-less main show.
            if let known = cache[s.id]?.first(where: { $0.root == root }), VCSDetector.isCurrent(known.vcs, root: root, for: s.record) {
                r = known
            } else {
                r = Repo(root: root, vcs: await VCSDetector.detected(root, for: s.record))
            }
            await loadCommits(r, s)
            next.append(r)
        }
        cache[s.id] = next
        return next
    }

    private func loadCommits(_ r: Repo, _ s: AgentSession) async {
        guard let vcs = r.vcs else {
            let tools = toolDiffs(s, under: r.root)
            r.commits = tools.isEmpty ? [] : [Commit(id: Self.toolEdits, commitId: "tool-edits-\(tools.count)", shortId: "edits",
                                                    subject: "Edits from tool calls (partial)", author: "", date: s.record.lastActivityAt, parents: [])]
            r.diffs = r.commits.isEmpty ? [:] : [r.key(r.commits[0]): tools]
            return
        }
        do {
            let log = try await vcs.log(revset: nil)
            r.commits = log.reversed()
            r.error = nil
            let live = Set(r.commits.map { r.key($0) })
            r.diffs = r.diffs.filter { live.contains($0.key) }
        } catch {
            r.error = "\(error)"
            r.commits = []
        }
    }

    private func toolDiffs(_ s: AgentSession, under root: String) -> [FileDiff] {
        let all = s.orderedTools.filter { $0.status != .failed }.flatMap(\.diffs).filter { $0.path.hasPrefix(root + "/") }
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

    private func repo(_ s: AgentSession, _ root: String?) async throws -> Repo {
        let list: [Repo]
        if let known = cache[s.id] { list = known } else { list = await reload(s) }
        guard let r = list.first(where: { $0.root == root }) ?? (root == nil ? list.first : nil) else { throw ControlError("Unknown repository") }
        return r
    }

    private func files(_ r: Repo, _ c: Commit) async throws -> [FileDiff] {
        if let d = r.diffs[r.key(c)] { return d }
        guard let vcs = r.vcs else { return [] }
        let d = try await vcs.diff(.commit(c.id))
        r.diffs[r.key(c)] = d
        return d
    }

    private func whitespaceFiles(_ r: Repo, _ c: Commit) async throws -> [FileDiff]? {
        if let d = r.wsDiffs[r.key(c)] { return d }
        guard let vcs = r.vcs else { return nil }
        let d = try await DiffOptions.ignoringWhitespace(vcs, true).diff(.commit(c.id))
        r.wsDiffs[r.key(c)] = d
        return d
    }

    private func commit(_ r: Repo, _ id: String?) throws -> Commit {
        guard let c = r.commits.first(where: { $0.id == id }) else { throw ControlError("That commit is gone. Refresh.") }
        return c
    }

    // MARK: Marks

    private func change(_ c: Commit) -> String { c.isWorkingCopy ? FileMark.workingCopy : c.id }
    /// File marks use the Mac review's key: jj's working copy by its change id, so ticks follow the change once committed.
    private func fileChange(_ r: Repo, _ c: Commit) -> String { ReviewKeys.markChange(c, kind: r.vcs?.kind) }

    private func fileReviewed(_ s: AgentSession, _ r: Repo, _ c: Commit, _ f: FileDiff) -> Bool {
        store.fileMark(for: s.id, repoRoot: r.root, change: fileChange(r, c), path: f.path)?.fingerprint == FileMark.fingerprint(f)
    }

    private func commitState(_ s: AgentSession, _ r: Repo, _ c: Commit) -> (state: String, files: Int?, done: Int?) {
        let loaded = r.diffs[r.key(c)]
        let counts = loaded.map { fs in (fs.count, fs.filter { fileReviewed(s, r, c, $0) }.count) }
        if let m = store.mark(for: s.id, repoRoot: r.root, change: change(c)) {
            return (m.commitId == c.commitId ? "reviewed" : "changed", counts?.0, counts?.1)
        }
        if let (total, done) = counts {
            if total > 0, done == total { return ("reviewed", total, done) }
            return (done > 0 ? "partial" : "new", total, done)
        }
        return ("new", nil, nil)
    }

    // MARK: Review commands

    func repos(_ s: AgentSession) async -> JSONValue {
        let list = await reload(s)
        return ["repos": .array(list.map { r in
            var o: [String: JSONValue] = [
                "root": .string(r.root), "name": .string(r.name),
                "kind": .string(r.vcs.map { $0.kind.rawValue } ?? "none"),
                "commits": .array(r.commits.map { c in
                    let st = commitState(s, r, c)
                    var d: [String: JSONValue] = [
                        "id": .string(c.id), "commitId": .string(c.commitId), "shortId": .string(c.shortId),
                        "subject": .string(c.subject), "author": .string(c.author), "date": .string(Self.iso.string(from: c.date)),
                        "isWorkingCopy": .bool(c.isWorkingCopy), "state": .string(st.state),
                    ]
                    if let n = st.files { d["files"] = .int(n) }
                    if let n = st.done { d["done"] = .int(n) }
                    return .object(d)
                }),
            ]
            if let e = r.error { o["error"] = .string(e) }
            return .object(o)
        })]
    }

    func commitFiles(_ s: AgentSession, _ args: JSONValue) async throws -> JSONValue {
        let r = try await repo(s, args["repo"]?.stringValue)
        let c = try commit(r, args["commit"]?.stringValue)
        let fs = try await files(r, c)
        return ["commit": .string(c.id), "body": .string(c.body), "files": .array(fs.map {
            ["path": .string($0.path), "status": .string($0.status.rawValue), "added": .int($0.added), "removed": .int($0.removed),
             "isBinary": .bool($0.isBinary), "reviewed": .bool(fileReviewed(s, r, c, $0))]
        })]
    }

    func diff(_ s: AgentSession, _ args: JSONValue) async throws -> JSONValue {
        let r = try await repo(s, args["repo"]?.stringValue)
        let c = try commit(r, args["commit"]?.stringValue)
        guard let path = args["path"]?.stringValue, let f = try await files(r, c).first(where: { $0.path == path }) else {
            throw ControlError("No such file in that commit")
        }
        // Ignoring whitespace changes what is shown, never the review mark (it keeps the full diff's fingerprint),
        // as on the Mac. git drops a whitespace-only file from `-w` output, jj keeps it with no hunks.
        let ignoreWS = args["ignoreWhitespace"]?.boolValue == true && r.vcs != nil
        var shown = f
        if ignoreWS, let ws = try await whitespaceFiles(r, c) {
            if let w = ws.first(where: { $0.path == path }) { shown = w } else { shown.hunks = [] }
        }
        var lines: [JSONValue] = []
        var truncated = false
        outer: for h in shown.hunks {
            lines.append(["t": "@", "text": .string(h.header)])
            for l in h.lines {
                if lines.count >= 3000 { truncated = true; break outer }
                var d: [String: JSONValue] = ["t": .string(l.kind == .added ? "+" : (l.kind == .removed ? "-" : " ")), "text": .string(l.text)]
                if let o = l.oldLine { d["old"] = .int(o) }
                if let n = l.newLine { d["new"] = .int(n) }
                lines.append(.object(d))
            }
        }
        var o: [String: JSONValue] = [
            "path": .string(f.path), "status": .string(f.status.rawValue), "added": .int(shown.added), "removed": .int(shown.removed),
            "isBinary": .bool(f.isBinary), "reviewed": .bool(fileReviewed(s, r, c, f)), "truncated": .bool(truncated),
            "lines": .array(lines),
        ]
        if ignoreWS {
            o["ignoresWhitespace"] = true
            o["whitespaceOnly"] = .bool(shown.hunks.isEmpty && !f.hunks.isEmpty)
        }
        return .object(o)
    }

    func mark(_ s: AgentSession, _ args: JSONValue) async throws -> JSONValue {
        let r = try await repo(s, args["repo"]?.stringValue)
        let c = try commit(r, args["commit"]?.stringValue)
        let on = args["reviewed"]?.boolValue ?? true
        if let path = args["path"]?.stringValue {
            guard let f = try await files(r, c).first(where: { $0.path == path }) else { throw ControlError("No such file in that commit") }
            store.setFileReviewed(s.id, repoRoot: r.root, change: fileChange(r, c), commitId: c.commitId, path: path,
                                  fingerprint: FileMark.fingerprint(f), reviewed: on)
        } else {
            // A whole commit: every file too, like the Mac's commit tick.
            for f in try await files(r, c) {
                store.setFileReviewed(s.id, repoRoot: r.root, change: fileChange(r, c), commitId: c.commitId, path: f.path,
                                      fingerprint: FileMark.fingerprint(f), reviewed: on)
            }
            store.setReviewed(s.id, repoRoot: r.root, change: change(c), commitId: c.commitId, reviewed: on)
        }
        store.save()
        return [:]
    }

    // MARK: Comments

    static func commentJSON(_ c: ReviewComment) -> JSONValue {
        var a: [String: JSONValue] = [
            "path": .string(c.anchor.path), "start": .int(c.anchor.startLine), "end": .int(c.anchor.endLine),
            "oldSide": .bool(c.anchor.onOldSide), "quoted": .array(c.anchor.quoted.map { .string($0) }),
        ]
        if let v = c.anchor.repoRoot { a["repo"] = .string(v) }
        if let v = c.anchor.change { a["change"] = .string(v) }
        if let v = c.anchor.commitId { a["commitId"] = .string(v) }
        if let v = c.anchor.changeSubject { a["subject"] = .string(v) }
        return ["id": .string(c.id.uuidString), "state": .string(c.state.rawValue), "hint": .string("\(c.hint)"),
                "body": .string(c.body), "createdAt": .string(iso.string(from: c.createdAt)), "anchor": .object(a),
                "replies": .array(c.replies.map { ["id": .string($0.id.uuidString), "author": .string($0.author), "text": .string($0.text),
                                                   "date": .string(iso.string(from: $0.date))] })]
    }

    func comments(_ s: AgentSession) -> JSONValue {
        ["comments": .array(store.comments(for: s.id).sorted { $0.createdAt < $1.createdAt }.map(Self.commentJSON))]
    }

    func addComment(_ s: AgentSession, _ args: JSONValue) async throws -> JSONValue {
        guard let path = args["path"]?.stringValue, let start = args["start"]?.intValue,
              let body = args["body"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !body.isEmpty else {
            throw ControlError("Missing path, line or text")
        }
        let r = try await repo(s, args["repo"]?.stringValue)
        var change: String?, commitId: String?, subject: String?
        if let cid = args["commit"]?.stringValue {
            let c = try commit(r, cid)
            // The working copy is not a fixed commit: comments there point at the files as they are.
            if !c.isWorkingCopy { change = c.id; commitId = c.commitId; subject = c.subject }
        }
        let anchor = CommentAnchor(path: path, startLine: start, endLine: max(args["end"]?.intValue ?? start, start),
                                   onOldSide: args["oldSide"]?.boolValue ?? false, change: change, commitId: commitId,
                                   changeSubject: subject, quoted: (args["quoted"]?.arrayValue ?? []).compactMap(\.stringValue).prefix(40).map { $0 },
                                   repoRoot: r.root)
        let c = ReviewComment(agentId: s.id, anchor: anchor, body: body)
        store.addComment(c)
        store.save()
        return ["comment": Self.commentJSON(c)]
    }

    func editComment(_ args: JSONValue) throws -> JSONValue {
        guard let id = args["id"]?.stringValue.flatMap(UUID.init(uuidString:)) else { throw ControlError("Missing id") }
        guard store.comments.contains(where: { $0.id == id }) else { throw ControlError("No such comment") }
        store.updateComment(id) { c in
            if let b = args["body"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !b.isEmpty { c.body = b }
            if let on = args["resolved"]?.boolValue {
                c.state = on ? .resolved : (c.sentAt == nil ? .draft : .sent)
                c.resolvedAt = on ? Date() : nil
            }
            if let reply = args["reply"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !reply.isEmpty {
                c.replies.append(CommentReply(author: "You", text: reply))
            }
        }
        store.save()
        return ["comment": store.comments.first { $0.id == id }.map(Self.commentJSON) ?? .null]
    }

    func deleteComment(_ args: JSONValue) throws {
        guard let id = args["id"]?.stringValue.flatMap(UUID.init(uuidString:)) else { throw ControlError("Missing id") }
        store.deleteComment(id)
        store.save()
    }

    /// Sends the given comments, or every draft of the agent, as one prompt.
    func send(_ s: AgentSession, _ args: JSONValue) throws -> JSONValue {
        let wanted = (args["ids"]?.arrayValue ?? []).compactMap { $0.stringValue.flatMap(UUID.init(uuidString:)) }
        let drafts = store.comments(for: s.id).filter { $0.state == .draft && (wanted.isEmpty || wanted.contains($0.id)) }
        guard !drafts.isEmpty else { throw ControlError("No draft comments to send") }
        store.sendReview(drafts.map(\.id), to: s)
        return ["sent": .int(drafts.count)]
    }

    // MARK: Repo browser

    private func realRoot(_ s: AgentSession, _ root: String?) async throws -> (Repo, String) {
        let r = try await repo(s, root)
        return (r, URL(fileURLWithPath: r.root).resolvingSymlinksInPath().path)
    }

    /// A path inside the repository, never through `..` or a symlink out of it, and not inside VCS internals.
    private func safePath(_ root: String, _ rel: String, forWrite: Bool) throws -> String {
        guard !rel.isEmpty, !rel.hasPrefix("/"), !rel.split(separator: "/").contains("..") else { throw ControlError("Bad path") }
        let full = URL(fileURLWithPath: root).appendingPathComponent(rel).resolvingSymlinksInPath().path
        guard full.hasPrefix(root + "/") else { throw ControlError("Outside the repository") }
        // VCS internals hold hooks and config that run code later. Checked after resolving symlinks, and
        // case-insensitively, since APFS treats `.GIT` as `.git` and a symlinked folder can point into it.
        if forWrite {
            let parts = [rel, String(full.dropFirst(root.count + 1))].flatMap { $0.lowercased().split(separator: "/") }
            if parts.contains(where: { $0 == ".git" || $0 == ".jj" }) { throw ControlError("Not inside .git or .jj") }
        }
        return full
    }

    func list(_ s: AgentSession, _ args: JSONValue) async throws -> JSONValue {
        let (r, real) = try await realRoot(s, args["repo"]?.stringValue)
        // The folder as it is now, ignored and untracked files included (not just what the VCS lists).
        let found = await Task.detached { FolderFiles.list(real) }.value
        return ["repo": .string(r.root), "files": .array(found.paths.map { .string($0) }), "truncated": .bool(found.truncated)]
    }

    static let searchCap = 200

    /// `fs.search {agent, repo?, query, case?, regex?}`: the Files tab's content search (ripgrep, `grep` without it),
    /// run in the repository's real folder with the query as an argument, never through a shell. Read-only.
    func search(_ s: AgentSession, _ args: JSONValue) async throws -> JSONValue {
        let (r, real) = try await realRoot(s, args["repo"]?.stringValue)
        let query = args["query"]?.stringValue ?? ""
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { throw ControlError("Missing query") }
        let found = try await ContentSearch.search(root: real, query: query, caseSensitive: args["case"]?.boolValue == true, regex: args["regex"]?.boolValue == true)
        return Self.searchJSON(found, repo: r.root)
    }

    static func searchJSON(_ found: ContentSearchResult, repo: String) -> JSONValue {
        let hits = Array(found.hits.prefix(searchCap))
        let files = Set(hits.map(\.path)).count
        return [
            "repo": .string(repo),
            "hits": .array(hits.map { h in
                [
                    "path": .string(h.path), "line": .int(h.line), "text": .string(String(h.text.prefix(300))),
                    "ranges": .array(h.ranges.filter { $0.lowerBound < 300 }.map { .array([.int($0.lowerBound), .int(min($0.upperBound, 300))]) }),
                ]
            }),
            "files": .int(files),
            "truncated": .bool(found.truncated || found.hits.count > searchCap),
        ]
    }

    private static func etag(_ data: Data) -> String {
        SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static let rawLimit = 8 << 20

    func read(_ s: AgentSession, _ args: JSONValue) async throws -> JSONValue {
        let (_, real) = try await realRoot(s, args["repo"]?.stringValue)
        let full = try safePath(real, args["path"]?.stringValue ?? "", forWrite: false)
        // Look before reading: a FIFO would hang the app and a huge file would fill memory.
        let attrs = try Self.regularFile(full)
        // `raw` asks for the bytes (base64) of any file, for images, HTML and "open in another app".
        let raw = args["raw"]?.boolValue == true
        guard attrs.size <= (raw ? Self.rawLimit : 1 << 20) else { return ["path": args["path"] ?? "", "size": .int(attrs.size), "binary": false, "tooLarge": true] }
        guard let data = FileManager.default.contents(atPath: full) else { throw ControlError("Can't read that file") }
        if raw { return ["path": args["path"] ?? "", "size": .int(data.count), "binary": true, "data": .string(data.base64EncodedString())] }
        if data.prefix(8000).contains(0) || String(data: data, encoding: .utf8) == nil {
            return ["path": args["path"] ?? "", "size": .int(data.count), "binary": true]
        }
        return ["path": args["path"] ?? "", "size": .int(data.count), "binary": false,
                "text": .string(String(decoding: data, as: UTF8.self)), "etag": .string(Self.etag(data))]
    }

    /// True when [head] starts like a PNG, JPEG, GIF, WebP or BMP: the only files `image` serves.
    static func looksLikeImage(_ head: Data) -> Bool {
        let b = [UInt8](head.prefix(12))
        if b.starts(with: [0x89, 0x50, 0x4E, 0x47]) || b.starts(with: [0xFF, 0xD8, 0xFF]) || b.starts(with: Array("GIF8".utf8)) || b.starts(with: Array("BM".utf8)) { return true }
        return b.count >= 12 && b.starts(with: Array("RIFF".utf8)) && Array(b[8..<12]) == Array("WEBP".utf8)
    }

    /// An image anywhere on the Mac (a screenshot in `~/Documents`, a file in `/tmp`), for markdown images shown on the
    /// phone. Not tied to a repository, so it is narrow: an absolute or `~/` path, symlinks resolved, nothing inside a
    /// hidden folder, a regular file of at most `rawLimit`, and the bytes must be an image.
    func image(_ args: JSONValue) throws -> JSONValue {
        let path = args["path"]?.stringValue ?? ""
        let full = try Self.anywherePath(path)
        let attrs = try Self.regularFile(full)
        guard attrs.size <= Self.rawLimit else { return ["path": .string(path), "size": .int(attrs.size), "binary": true, "tooLarge": true] }
        guard let data = FileManager.default.contents(atPath: full), Self.looksLikeImage(data) else { throw ControlError("Not an image") }
        return ["path": .string(path), "size": .int(data.count), "binary": true, "data": .string(data.base64EncodedString())]
    }

    /// The real path of an absolute or `~/` path for the commands that read outside the repositories (`fs.image`,
    /// `fs.file`): no `..`, symlinks resolved, nothing inside a hidden folder. `allowHidden` (`fs.resolve`, `fs.file`:
    /// the same rule as the Mac's chat links) lets hidden folders through except credential ones (`.ssh`, `.aws`, ...).
    nonisolated static func anywherePath(_ given: String, allowHidden: Bool = false) throws -> String {
        var path = given
        if path.hasPrefix("~/") { path = NSHomeDirectory() + String(path.dropFirst(1)) }
        guard path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { throw ControlError("Bad path") }
        let full = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let parts = full.split(separator: "/")
        if allowHidden {
            guard !parts.contains(where: { PathRef.sensitiveFolders.contains(String($0)) }) else { throw ControlError("Not inside a credentials folder") }
        } else {
            guard !parts.contains(where: { $0.hasPrefix(".") }) else { throw ControlError("Not inside a hidden folder") }
        }
        return full
    }

    /// `fs.resolve {agent, paths}`: which of the code spans a reply wrote are files, as the Mac's chat links decide it
    /// (`PathRef`). A file in the agent's repository comes back as `{repo, path, abs, line?}`; an absolute or `~/` file
    /// elsewhere as `{abs, line?, outside: true}` (read-only, through `fs.file`). Spans that aren't files are left out.
    func resolve(_ s: AgentSession, _ args: JSONValue) async -> JSONValue {
        let texts = Array((args["paths"]?.arrayValue?.compactMap(\.stringValue) ?? []).prefix(200))
        let cwd = s.record.cwd
        let found: [String: JSONValue] = await Task.detached {
            var out: [String: JSONValue] = [:]
            for t in texts {
                guard let ref = PathRef.parse(t) else { continue }
                var o: [String: JSONValue]
                if let hit = PathRef.resolve(ref, cwd: cwd, allowOutside: false) {
                    o = ["repo": .string(hit.root), "path": .string(hit.path), "abs": .string(hit.root + "/" + hit.path)]
                } else if (ref.path.hasPrefix("/") || ref.path.hasPrefix("~/")), let full = try? Self.anywherePath(ref.path, allowHidden: true),
                          let a = try? FileManager.default.attributesOfItem(atPath: full), a[.type] as? FileAttributeType == .typeRegular {
                    o = ["abs": .string(full), "outside": true]
                } else { continue }
                if let l = ref.line { o["line"] = .int(l) }
                out[t] = .object(o)
            }
            return out
        }.value
        return ["resolved": .object(found)]
    }

    /// `fs.file {path}`: a text file anywhere on the Mac, read-only (the phone's chat link to a file outside the
    /// repositories). The same path rules as `fs.image`; at most 1 MB.
    func file(_ args: JSONValue) throws -> JSONValue {
        let path = args["path"]?.stringValue ?? ""
        let full = try Self.anywherePath(path, allowHidden: true)
        let attrs = try Self.regularFile(full)
        guard attrs.size <= 1 << 20 else { return ["path": .string(path), "size": .int(attrs.size), "binary": false, "tooLarge": true] }
        guard let data = FileManager.default.contents(atPath: full) else { throw ControlError("Can't read that file") }
        if data.prefix(8000).contains(0) || String(data: data, encoding: .utf8) == nil {
            return ["path": .string(path), "size": .int(data.count), "binary": true]
        }
        return ["path": .string(path), "size": .int(data.count), "binary": false, "text": .string(String(decoding: data, as: UTF8.self))]
    }

    static let assetLimit = 10 << 20

    /// The real path of [ref], a relative URL a report (`base`, an absolute path to the report file) points at. The
    /// asset must lie inside the report's own folder: no absolute path, no `..`, symlinks resolved (a link out of the
    /// folder is refused), nothing inside a credentials folder. Query and fragment are dropped, `%xx` decoded.
    nonisolated static func assetPath(base: String, ref: String) throws -> String {
        let file = try anywherePath(base, allowHidden: true)
        let dir = (file as NSString).deletingLastPathComponent
        var rel = ref
        if let i = rel.firstIndex(where: { $0 == "?" || $0 == "#" }) { rel = String(rel[..<i]) }
        rel = rel.removingPercentEncoding ?? rel
        let parts = rel.split(separator: "/", omittingEmptySubsequences: true).filter { $0 != "." }
        guard !rel.isEmpty, !rel.hasPrefix("/"), !rel.contains("\0"), !parts.contains(".."), !parts.isEmpty else { throw ControlError("Bad path") }
        let full = URL(fileURLWithPath: dir).appendingPathComponent(parts.joined(separator: "/")).resolvingSymlinksInPath().path
        guard full.hasPrefix((dir == "/" ? "" : dir) + "/") else { throw ControlError("Outside the report's folder") }
        guard !full.split(separator: "/").contains(where: { PathRef.sensitiveFolders.contains(String($0)) }) else { throw ControlError("Not inside a credentials folder") }
        return full
    }

    /// The content type a report's asset is served as (the WebView needs one to run a stylesheet or draw an SVG).
    nonisolated static func assetMime(_ path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "png": "image/png"
        case "jpg", "jpeg": "image/jpeg"
        case "gif": "image/gif"
        case "webp": "image/webp"
        case "bmp": "image/bmp"
        case "svg": "image/svg+xml"
        case "ico": "image/x-icon"
        case "css": "text/css"
        case "js", "mjs": "text/javascript"
        case "json", "map": "application/json"
        case "html", "htm": "text/html"
        case "txt", "md", "csv": "text/plain"
        case "woff": "font/woff"
        case "woff2": "font/woff2"
        case "ttf": "font/ttf"
        case "otf": "font/otf"
        case "mp4": "video/mp4"
        case "webm": "video/webm"
        case "pdf": "application/pdf"
        default: "application/octet-stream"
        }
    }

    /// `fs.asset {base, ref}`: one file a report refers to by a relative URL, for the phone's HTML viewer (which only
    /// fetched the HTML, so relative images and stylesheets broke). `base` is the report's absolute path; see
    /// `assetPath` for the rules. At most 10 MB; returns `{size, mime, data}` (base64) or `tooLarge`.
    func asset(_ args: JSONValue) throws -> JSONValue {
        let full = try Self.assetPath(base: args["base"]?.stringValue ?? "", ref: args["ref"]?.stringValue ?? "")
        let attrs = try Self.regularFile(full)
        let mime = Self.assetMime(full)
        guard attrs.size <= Self.assetLimit else { return ["size": .int(attrs.size), "mime": .string(mime), "tooLarge": true] }
        guard let data = FileManager.default.contents(atPath: full) else { throw ControlError("Can't read that file") }
        return ["size": .int(data.count), "mime": .string(mime), "data": .string(data.base64EncodedString())]
    }

    func write(_ s: AgentSession, _ args: JSONValue) async throws -> JSONValue {
        let (_, real) = try await realRoot(s, args["repo"]?.stringValue)
        let full = try safePath(real, args["path"]?.stringValue ?? "", forWrite: true)
        guard let text = args["text"]?.stringValue else { throw ControlError("Missing text") }
        let attrs = try Self.regularFile(full)
        guard attrs.size <= 1 << 20, let current = FileManager.default.contents(atPath: full) else { throw ControlError("The file is too large to edit here") }
        if let tag = args["etag"]?.stringValue, tag != Self.etag(current) {
            throw ControlError("The file changed on the Mac since you opened it. Reload it first.")
        }
        let data = Data(text.utf8)
        try data.write(to: URL(fileURLWithPath: full), options: .atomic)
        // An atomic write makes a new file: keep the mode, so a script stays executable.
        if let mode = attrs.mode { try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: full) }
        return ["etag": .string(Self.etag(data))]
    }

    /// Size and mode of a regular file; anything else (FIFO, device, directory) is refused.
    private static func regularFile(_ path: String) throws -> (size: Int, mode: Int?) {
        guard let a = try? FileManager.default.attributesOfItem(atPath: path), a[.type] as? FileAttributeType == .typeRegular else {
            throw ControlError("Not a regular file")
        }
        return ((a[.size] as? NSNumber)?.intValue ?? 0, (a[.posixPermissions] as? NSNumber)?.intValue)
    }
}
