import Foundation

/// Commands behind the `dashy` MCP tools. They act on one agent (`agent` is its id) and are small on
/// purpose: an agent can show things and set its own status, nothing that grants permissions or deletes.
extension ControlHandler {
    func agentToolCommand(_ cmd: String, _ args: JSONValue) async throws -> JSONValue? {
        switch cmd {
        case "whoami":
            let s = try resolve(args)
            var o = summary(s).objectValue ?? [:]
            o["widgets"] = .int(s.record.liveWidgets.count)
            return .object(o)
        case "agent.options":
            // What `new_agent` accepts: the shared lists (`AgentOptions`) of the asked provider (the default one when not
            // named). Bypass permissions stays out, as `option` refuses it; a model list can be huge (opencode), so `query` filters.
            let st = store.settings
            let pid = try Self.provider(args, st) ?? st.defaultProviderID
            let opts = AgentOptions.shared
            func pairs(_ l: [AgentOption]) -> JSONValue { .array(l.map { ["value": .string($0.value), "name": .string($0.name)] }) }
            let q = args["query"]?.stringValue?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
            var models = opts.list(.model, for: pid)
            if !q.isEmpty { models = models.filter { $0.value.lowercased().contains(q) || $0.name.lowercased().contains(q) } }
            let cap = 100
            let d = st.defaults(for: pid)
            var out: [String: JSONValue] = [
                "provider": .string(pid.rawValue),
                "providers": .array(st.enabledProviders.map { ["id": .string($0.id.rawValue), "name": .string($0.name)] }),
                "models": pairs(Array(models.prefix(cap))),
                "modes": pairs(opts.list(.mode, for: pid).filter { PermissionLevel.resolve($0.value, on: pid).level != .fullAccess }),
                "efforts": pairs(opts.list(.effort, for: pid)),
                "isolations": .array(Isolation.allCases.map { ["value": .string($0.rawValue), "name": .string($0.label)] }),
                "defaults": ["model": .string(d.model ?? "default"), "mode": .string(d.mode ?? ""), "effort": .string(d.effort ?? "default")],
            ]
            if models.count > cap { out["modelsTruncated"] = .string("\(models.count) match; showing \(cap). Pass query to narrow.") }
            if !opts.hasReported(for: pid) { out["note"] = .string("\(pid.rawValue) hasn't reported its lists yet (no session opened), so any value is accepted.") }
            return .object(out)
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
        case "code.open":
            let s = try resolve(args)
            guard let raw = args["path"]?.stringValue, !raw.isEmpty else { throw ControlError("open_file needs a path") }
            let base = (args["repo"]?.stringValue).map { ($0 as NSString).expandingTildeInPath } ?? s.record.cwd
            let abs = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath, relativeTo: URL(fileURLWithPath: base)).standardized.path
            let root = VCSDetector.root(of: abs)?.root ?? base
            guard abs.hasPrefix(root + "/") else { throw ControlError("\(abs) is not inside \(root)") }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: abs, isDirectory: &isDir), !isDir.boolValue else {
                throw ControlError("No file at \(abs)")
            }
            let start = args["line"]?.intValue
            if let start, start < 1 { throw ControlError("line is 1-based") }
            let end = start.map { max($0, args["end_line"]?.intValue ?? $0) }
            if let end, let text = try? String(contentsOfFile: abs, encoding: .utf8) {
                let count = text.components(separatedBy: "\n").count
                guard end <= count else { throw ControlError("\(raw) has only \(count) lines") }
            }
            let rel = String(abs.dropFirst(root.count + 1))
            store.onOpenCode?(s, root, rel, start, end)
            return ["path": .string(rel), "repo": .string(root)]
        case "comment.show":
            let s = try resolve(args)
            let c = try resolveComment(args, for: s)
            let root = c.anchor.repoRoot ?? VCSDetector.root(of: s.record.cwd)?.root ?? s.record.cwd
            store.onOpenCode?(s, root, c.anchor.path, c.anchor.startLine, c.anchor.endLine)
            return ["id": .string(c.shortId), "path": .string(c.anchor.path), "lines": .string(c.anchor.lineLabel)]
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
            let w = try AgentWidget.parse(id: args["id"]?.stringValue ?? "", title: args["title"]?.stringValue, blocks: args["blocks"],
                                          summary: args["summary"], pin: args["pin"]?.boolValue, ttlMinutes: args["ttl_minutes"]?.intValue)
            try store.setWidget(s, w)
            return widgetResult(w)
        case "widget.show":
            // Inline widgets are not stored: the transcript draws the tool call's own input. Validate it the same way and warn.
            _ = try resolve(args)
            let w = try AgentWidget.parse(id: "inline", title: args["title"]?.stringValue, blocks: args["blocks"])
            var o: JSONValue = ["shown": .int(w.blocks.count)]
            let lint = w.lint
            if !lint.isEmpty { o = o.setting("warnings", .array(lint.map { .string($0) })) }
            return o
        case "widget.patch":
            let s = try resolve(args)
            guard let id = args["id"]?.stringValue else { throw ControlError("Missing widget id") }
            let edits = try (args["blocks"]?.arrayValue ?? []).map(WidgetEdit.parse)
            let title = args["title"]?.stringValue, pin = args["pin"]?.boolValue, ttl = args["ttl_minutes"]?.intValue
            let summary = try WidgetSummary.parse(args["summary"])
            guard !edits.isEmpty || title != nil || summary != nil || pin != nil || ttl != nil else {
                throw ControlError("Nothing to change: pass blocks, a title, a summary, pin or ttl_minutes")
            }
            let w = try store.patchWidget(s, id: id, title: title, summary: summary, pin: pin, ttlMinutes: ttl, edits: edits)
            return widgetResult(w)
        case "note.ls", "note.read", "note.add", "note.edit", "note.rm", "note.pin", "note.archive":
            return try noteCommand(cmd, args)
        case "widget.rm":
            let s = try resolve(args)
            guard let id = args["id"]?.stringValue else { throw ControlError("Missing widget id") }
            guard store.removeWidget(s, id: id) else { throw ControlError("No widget \"\(id)\"") }
            return ["removed": .string(id)]
        case "widget.ls":
            let s = try resolve(args)
            return .array(s.record.orderedWidgets.map { w in
                var o: JSONValue = ["id": .string(w.id), "title": .string(w.title ?? ""), "blocks": .int(w.blocks.count),
                                    "types": .array(w.blocks.map { .string($0.type) })]
                if let t = w.effectiveSummary?.text { o = o.setting("summary", .string(t)) }
                if w.isPinned { o = o.setting("pinned", .bool(true)) }
                let ids = w.blocks.map { $0.id.map(JSONValue.string) ?? .null }
                if ids.contains(where: { !$0.isNull }) { o = o.setting("block_ids", .array(ids)) }
                // Checklists the user may have ticked: what is still open.
                let lists = w.blocks.enumerated().filter { $0.element.type == "checklist" }.map { i, b -> JSONValue in
                    let items = b.items ?? []
                    return ["block": .int(i), "done": .int(items.filter { $0.done == true }.count), "total": .int(items.count),
                            "open": .array(items.filter { $0.done != true }.map { .string($0.text) })]
                }
                // Markdown blocks with "- [ ]" lines count as checklists too.
                let mdLists = w.blocks.enumerated().filter { $0.element.type == "markdown" }.compactMap { i, b -> JSONValue? in
                    let boxes = WidgetMarkdown.segments(b.text ?? "").compactMap { seg -> (Bool, String)? in
                        if case .check(_, let d, let t) = seg { return (d, t) } else { return nil }
                    }
                    guard !boxes.isEmpty else { return nil }
                    return ["block": .int(i), "done": .int(boxes.filter(\.0).count), "total": .int(boxes.count),
                            "open": .array(boxes.filter { !$0.0 }.map { .string($0.1) })]
                }
                if !lists.isEmpty || !mdLists.isEmpty { o = o.setting("checklists", .array(lists + mdLists)) }
                return o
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
            return try boardCommand(cmd, args)
        }
    }

    /// A review comment of this agent by the id the prompt gave it (8 characters, or any unique prefix of 4+).
    /// What widget_set and widget_patch answer: the id, the block count and anything that will read badly in the narrow pane.
    func widgetResult(_ w: AgentWidget) -> JSONValue {
        var o: JSONValue = ["id": .string(w.id), "blocks": .int(w.blocks.count)]
        let lint = w.lint
        if !lint.isEmpty { o = o.setting("warnings", .array(lint.map { .string($0) })) }
        return o
    }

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

/// The notes behind the `note_*` tools. Not tied to an agent. Deleting moves the file to the notes `.trash`,
/// so it can be undone by hand.
extension ControlHandler {
    static let noteLimit = 100_000

    func noteCommand(_ cmd: String, _ args: JSONValue) throws -> JSONValue {
        guard let notes = store.notes else { throw ControlError("Notes aren't available") }
        notes.reload()
        func find() throws -> NoteStore.Note {
            guard let ref = args["id"]?.stringValue, !ref.isEmpty else { throw ControlError("Missing note id") }
            if let n = notes.note(ref) { return n }
            let hits = ref.count >= 3 ? notes.notes.filter { $0.id.hasPrefix(ref) } : []
            guard hits.count == 1 else { throw ControlError(hits.isEmpty ? "No note \"\(ref)\"" : "\"\(ref)\" matches \(hits.count) notes, use more characters") }
            return hits[0]
        }
        func checked(_ text: String) throws -> String {
            guard text.count <= Self.noteLimit else { throw ControlError("A note is limited to \(Self.noteLimit) characters") }
            return text
        }
        /// The optional `language` argument: a file extension such as `html`, `json` or `py`; any type is accepted.
        func language() throws -> String? {
            guard let raw = args["language"]?.stringValue, !raw.isEmpty else { return nil }
            guard let ext = NoteStore.cleanExtension(raw) else { throw ControlError("language must be a file extension like md, html or json") }
            return ext
        }
        func line(_ n: NoteStore.Note) -> JSONValue {
            ["id": .string(n.id), "title": .string(n.title), "language": .string(n.ext), "preview": .string(String(n.preview.prefix(120))),
             "chars": .int(n.text.count), "modified": .string(ISO8601DateFormatter().string(from: n.modified)),
             "pinned": .bool(notes.isPinned(n.id)), "archived": .bool(notes.closed.contains(n.id))]
        }
        switch cmd {
        case "note.ls":
            let q = args["query"]?.stringValue?.lowercased() ?? ""
            let ext = try language()
            // `state` is "active" or "archived" (a note whose tab was closed); leave it out for both, as the MCP tool does.
            let state = args["state"]?.stringValue
            let list = notes.notes.filter {
                (q.isEmpty || $0.text.lowercased().contains(q)) && (ext == nil || $0.ext.lowercased() == ext)
                    && (state == nil || notes.closed.contains($0.id) == (state == "archived"))
            }
            return .array(list.prefix(100).map(line))
        case "note.read":
            let n = try find()
            var o = line(n).objectValue ?? [:]
            o["text"] = .string(n.text)
            return .object(o)
        case "note.add":
            guard let text = args["text"]?.stringValue, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ControlError("note_create needs text")
            }
            let id = notes.create(text: try checked(text), ext: try language() ?? "md")
            notes.flush()
            // A note made for the user shows in the tab bar, not only in search.
            notes.openTab(id)
            return ["id": .string(id), "title": .string(notes.note(id)?.title ?? ""), "language": .string(notes.note(id)?.ext ?? "md")]
        case "note.edit":
            let n = try find()
            var text = n.text
            let newLanguage = try language()
            if let newLanguage {
                notes.setExtension(n.id, newLanguage)
                if args["text"] == nil, args["find"] == nil, args["append"] == nil {
                    notes.flush()
                    return ["id": .string(n.id), "title": .string(notes.note(n.id)?.title ?? ""), "language": .string(newLanguage)]
                }
            }
            if let whole = args["text"]?.stringValue {
                text = whole
            } else if let old = args["find"]?.stringValue, !old.isEmpty {
                guard let new = args["replace"]?.stringValue else { throw ControlError("find needs replace") }
                let parts = text.components(separatedBy: old)
                guard parts.count == 2 else { throw ControlError(parts.count == 1 ? "find text isn't in the note" : "find text appears \(parts.count - 1) times, make it unique") }
                text = parts.joined(separator: new)
            } else if let extra = args["append"]?.stringValue {
                text += (text.isEmpty || text.hasSuffix("\n") ? "" : "\n") + extra
            } else {
                throw ControlError("Nothing to change: pass text, find and replace, or append")
            }
            notes.update(n.id, text: try checked(text))
            notes.flush()
            return ["id": .string(n.id), "title": .string(notes.note(n.id)?.title ?? "")]
        case "note.rm":
            let n = try find()
            notes.delete(n.id)
            return ["deleted": .string(n.id)]
        case "note.archive":
            // Archiving closes the note's tab (a pinned note stays until it is unpinned); unarchiving reopens it.
            let n = try find()
            if args["on"]?.boolValue ?? true {
                if notes.isPinned(n.id) { throw ControlError("Unpin the note before archiving it") }
                notes.closeTab(n.id)
            } else { notes.openTab(n.id) }
            return ["id": .string(n.id), "archived": .bool(notes.closed.contains(n.id))]
        case "note.pin":
            let n = try find()
            notes.setPinned(n.id, args["on"]?.boolValue ?? true)
            return ["id": .string(n.id), "pinned": .bool(notes.isPinned(n.id))]
        default: throw ControlError("Unknown command \(cmd)")
        }
    }
}
