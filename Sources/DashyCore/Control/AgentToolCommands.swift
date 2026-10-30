import Foundation

/// Commands behind the `dashy` MCP tools. They act on one agent (`agent` is its id) and are small on
/// purpose: an agent can show things and set its own status, nothing that grants permissions or deletes.
extension ControlHandler {
    func agentToolCommand(_ cmd: String, _ args: JSONValue) async throws -> JSONValue? {
        switch cmd {
        case "whoami":
            let s = try resolve(args)
            var o = summary(s).objectValue ?? [:]
            o["widgets"] = .int(s.record.widgets?.count ?? 0)
            return .object(o)
        case "status":
            let s = try resolve(args)
            store.setStatus(s, text: args["text"]?.stringValue, progress: args["progress"]?.doubleValue, keep: args["keep"]?.boolValue ?? false)
            return ["ok": true]
        case "notify":
            let s = try resolve(args)
            guard let body = args["body"]?.stringValue, !body.isEmpty else { throw ControlError("notify needs a body") }
            let level = ["info", "warn", "error"].contains(args["level"]?.stringValue ?? "") ? args["level"]!.stringValue! : "info"
            store.onNotify?(s, String((args["title"]?.stringValue ?? s.title).prefix(120)), String(body.prefix(400)), level)
            return ["ok": true]
        case "open":
            let s = try resolve(args)
            let target = args["target"]?.stringValue ?? "agent"
            guard ["agent", "thread", "widgets", "files", "review"].contains(target) else {
                throw ControlError("target must be agent, thread, widgets, files or review")
            }
            store.onOpen?(s, target)
            return ["ok": true]
        case "review.show":
            let s = try resolve(args)
            guard let ref = args["commit"]?.stringValue?.trimmingCharacters(in: .whitespaces), !ref.isEmpty else { throw ControlError("Missing commit") }
            let base = (args["repo"]?.stringValue).map { ($0 as NSString).expandingTildeInPath } ?? s.record.cwd
            let root = VCSDetector.root(of: base)?.root ?? base
            guard let vcs = await VCSDetector.detected(root) else { throw ControlError("\(root) is not a jj or git repository") }
            let log = try await vcs.log(revset: nil)
            let want = ref.lowercased()
            let hits: [Commit]
            if ref == "@" || want == "working-copy" {
                hits = log.filter(\.isWorkingCopy)
            } else {
                // An exact id wins; otherwise a unique prefix of 4 or more characters.
                let exact = log.filter { $0.id.lowercased() == want || $0.commitId.lowercased() == want }
                hits = !exact.isEmpty || want.count < 4 ? exact : log.filter { $0.id.lowercased().hasPrefix(want) || $0.commitId.lowercased().hasPrefix(want) }
            }
            guard let c = hits.first, hits.count == 1 else {
                throw ControlError(hits.isEmpty ? "No commit \"\(ref)\" in \(root)'s review range" : "\"\(ref)\" matches \(hits.count) commits; use more characters")
            }
            store.onShowCommit?(s, root, c.id)
            return ["commit": .string(c.id), "subject": .string(c.subject), "repo": .string(root)]
        case "widget.set":
            let s = try resolve(args)
            let w = try AgentWidget.parse(id: args["id"]?.stringValue ?? "", title: args["title"]?.stringValue, blocks: args["blocks"])
            try store.setWidget(s, w)
            return ["id": .string(w.id), "blocks": .int(w.blocks.count)]
        case "widget.patch":
            let s = try resolve(args)
            guard let id = args["id"]?.stringValue else { throw ControlError("Missing widget id") }
            let edits = try (args["blocks"]?.arrayValue ?? []).map { e -> (Int, WidgetBlock) in
                guard let i = e["index"]?.intValue, let b = e["block"] else { throw ControlError("Each edit needs an index and a block") }
                return (i, try WidgetBlock.parse(b))
            }
            guard !edits.isEmpty || args["title"]?.stringValue != nil else { throw ControlError("Nothing to change: pass blocks or a title") }
            try store.patchWidget(s, id: id, title: args["title"]?.stringValue, blocks: edits)
            return ["id": .string(id)]
        case "widget.rm":
            let s = try resolve(args)
            guard let id = args["id"]?.stringValue else { throw ControlError("Missing widget id") }
            guard store.removeWidget(s, id: id) else { throw ControlError("No widget \"\(id)\"") }
            return ["removed": .string(id)]
        case "widget.ls":
            let s = try resolve(args)
            return .array((s.record.widgets ?? []).map { w in
                ["id": .string(w.id), "title": .string(w.title ?? ""), "blocks": .int(w.blocks.count),
                 "types": .array(w.blocks.map { .string($0.type) })]
            })
        case "file.show":
            let s = try resolve(args)
            guard let raw = args["path"]?.stringValue, !raw.isEmpty else { throw ControlError("Missing path") }
            let expanded = (raw as NSString).expandingTildeInPath
            let path = URL(fileURLWithPath: expanded, relativeTo: URL(fileURLWithPath: s.record.cwd)).standardized.path
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else {
                throw ControlError("No file at \(path)")
            }
            var block = WidgetBlock(type: "file")
            block.path = path
            block.label = args["title"]?.stringValue
            let w = AgentWidget(id: "file:\(path)", title: args["title"]?.stringValue ?? URL(fileURLWithPath: path).lastPathComponent,
                                blocks: [block], updatedAt: Date())
            try store.setWidget(s, w)
            if args["focus"]?.boolValue ?? true { store.onOpen?(s, "widgets") }
            return ["id": .string(w.id)]
        case "comment.ls":
            let s = try resolve(args)
            let all = args["all"]?.boolValue ?? false
            return .array(store.comments(for: s.id).filter { $0.state != .draft && (all || $0.isOpen) }.map(commentJSON))
        case "comment.reply":
            let s = try resolve(args)
            let c = try resolveComment(args, for: s)
            guard let text = args["text"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                throw ControlError("reply needs text")
            }
            guard text.count <= 4000 else { throw ControlError("Reply is too long (limit 4000 characters)") }
            store.updateComment(c.id) { $0.replies.append(CommentReply(author: "Claude", text: text)) }
            return ["id": .string(c.shortId), "replies": .int(c.replies.count + 1)]
        case "comment.add":
            let s = try resolve(args)
            guard let text = args["text"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                throw ControlError("comment needs text")
            }
            guard text.count <= 2000 else { throw ControlError("Comment is too long (limit 2000 characters)") }
            guard let raw = args["path"]?.stringValue, !raw.isEmpty, let start = args["line"]?.intValue, start >= 1 else {
                throw ControlError("comment needs a path and a line (1-based)")
            }
            let end = max(start, args["end_line"]?.intValue ?? start)
            let base = (args["repo"]?.stringValue).map { ($0 as NSString).expandingTildeInPath } ?? s.record.cwd
            let abs = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath, relativeTo: URL(fileURLWithPath: base)).standardized.path
            let root = VCSDetector.root(of: abs)?.root ?? base
            guard abs.hasPrefix(root + "/") else { throw ControlError("\(abs) is not inside \(root)") }
            guard let content = try? String(contentsOfFile: abs, encoding: .utf8) else { throw ControlError("No text file at \(abs)") }
            let lines = content.components(separatedBy: "\n")
            guard end <= lines.count else { throw ControlError("\(raw) has only \(lines.count) lines") }
            let rel = String(abs.dropFirst(root.count + 1))
            var c = ReviewComment(agentId: s.id, anchor: CommentAnchor(path: rel, startLine: start, endLine: end,
                                                                       quoted: Array(lines[(start - 1)..<end]), repoRoot: root),
                                  body: text)
            c.author = "Claude"
            c.state = .sent
            c.sentAt = Date()
            store.addComment(c)
            return ["id": .string(c.shortId)]
        default:
            return nil
        }
    }

    /// A review comment of this agent by the id the prompt gave it (8 characters, or any unique prefix of 4+).
    func resolveComment(_ args: JSONValue, for s: AgentSession) throws -> ReviewComment {
        let ref = (args["id"]?.stringValue ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "[] ")).lowercased()
        let mine = store.comments(for: s.id)
        let hits = ref.count >= 4 ? mine.filter { $0.id.uuidString.lowercased().hasPrefix(ref) } : []
        guard let c = hits.first, hits.count == 1 else {
            let open = mine.filter { $0.state == .sent }.map(\.shortId)
            throw ControlError("No review comment \"\(ref)\" for this agent. Open ids: \(open.isEmpty ? "none" : open.joined(separator: ", "))")
        }
        return c
    }

    func commentJSON(_ c: ReviewComment) -> JSONValue {
        var anchor: [String: JSONValue] = ["path": .string(c.anchor.path), "lines": .string(c.anchor.lineLabel)]
        if let r = c.anchor.repoRoot { anchor["repo"] = .string(r) }
        if let ch = c.anchor.change { anchor["commit"] = .string(ch) }
        return ["id": .string(c.shortId), "state": .string(c.state.rawValue), "anchor": .object(anchor), "body": .string(c.body),
                "replies": .array(c.replies.map { ["author": .string($0.author), "text": .string($0.text)] })]
    }
}
