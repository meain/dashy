import Foundation

/// The shapes in docs/agents/remote-protocol.md, built from a live session.
@MainActor
enum RemoteJSON {
    private static let iso = ISO8601DateFormatter()

    static func card(_ s: AgentSession, handler: ControlHandler) -> JSONValue {
        var o = handler.summary(s).objectValue ?? [:]
        o["activity"] = .string(s.activityLine)
        o["context"] = .double(s.usage?.fraction ?? 0)
        o["pendingRequests"] = requests(s)
        // The soonest pending wakeup, so the list can say an idle agent will wake itself.
        if let w = s.nextWakeup {
            o["nextWakeup"] = ["title": .string(w.title), "due": w.due.map { .string(iso.string(from: $0)) } ?? .null]
        }
        return .object(o)
    }

    static func wakeups(_ s: AgentSession) -> JSONValue {
        .array(s.wakeupsSorted.prefix(30).map { w in
            var o: [String: JSONValue] = [
                "id": .string(w.id), "kind": .string(w.kind.rawValue), "state": .string(w.state.rawValue),
                "title": .string(w.title), "recurring": .bool(w.recurring), "cancellable": .bool(w.cancellable && !w.cancelling),
                "cancelling": .bool(w.cancelling), "fired": .int(w.firedCount),
            ]
            if !w.promptIsSentinel { o["prompt"] = .string(w.prompt) }
            if let d = w.due { o["due"] = .string(iso.string(from: d)) }
            if let d = w.firedAt { o["firedAt"] = .string(iso.string(from: d)) }
            if let d = w.expiresAt { o["expires"] = .string(iso.string(from: d)) }
            if let t = w.scheduleText { o["schedule"] = .string(t) }
            if w.state == .fired, let r = s.wakeupReply(w) { o["reply"] = .string(r) }
            return .object(o)
        })
    }

    static func requests(_ s: AgentSession) -> JSONValue {
        .array(s.allPending.map { owner, p in
            var o: [String: JSONValue] = ["id": .string(p.id), "summary": .string(p.summary), "plan": .bool(p.isPlanApproval)]
            if owner !== s { o["subagent"] = .string(owner.subagentLabel) }
            switch p.kind {
            case .permission(let r):
                o["kind"] = "permission"
                o["options"] = .array(r.options.map {
                    ["id": .string($0.optionId), "name": .string($0.name), "kind": .string($0.kind.rawValue)]
                })
                if let c = r.toolCall.rawInput?["command"]?.stringValue { o["command"] = .string(c) }
                if let path = r.toolCall.rawInput?["file_path"]?.stringValue ?? r.toolCall.locations?.first?.path {
                    o["detail"] = .string(path)
                }
                if let plan = r.toolCall.rawInput?["plan"]?.stringValue { o["detail"] = .string(plan) }
            case .question(let f):
                o["kind"] = "question"
                o["questions"] = .array(f.questions.map { q in
                    ["question": .string(q.question), "options": .array(q.options.map { .string($0.label) })]
                })
            case .form: o["kind"] = "form"
            case .url(_, let url): o["kind"] = "url"; o["url"] = .string(url)
            }
            return .object(o)
        })
    }

    static func entry(_ i: Int, _ e: TranscriptEntry, in s: AgentSession) -> JSONValue {
        guard let id = e.toolCallId, let t = s.tools[id] else { return entry(i, e, tool: nil, child: nil) }
        return entry(i, e, tool: t, child: subagent(for: t, callId: id, in: s))
    }

    /// The subagent a tool row opens: `subagent-<sid>` for our own row, else the adapter's Agent/Task call
    /// matched by its prompt. The id from `meta.subagents`.
    static func subagent(for t: ToolCallState, callId id: String, in s: AgentSession) -> String? {
        guard !s.children.isEmpty else { return nil }
        let prompt = t.rawInput?["prompt"]?.stringValue
        let child = s.children.first { c in
            if id == "subagent-\(c.sessionId ?? "")" { return true }
            guard t.toolName == "Agent" || t.toolName == "Task", let p = prompt, let task = c.subagentTask, !task.isEmpty else { return false }
            return p == task || p.hasPrefix(task) || task.hasPrefix(p)
        }
        return child?.id.uuidString
    }

    /// An entry from its inputs: the entry, its tool call (if any) and the subagent that tool opens.
    static func entry(_ i: Int, _ e: TranscriptEntry, tool t: ToolCallState?, child: String?) -> JSONValue {
        let kind: String
        var text = e.text
        switch e.kind {
        case .user: kind = "user"
        case .agent: kind = "agent"
        case .thought: kind = "thought"
        case .tool: kind = "tool"
        case .notice: kind = "notice"
        case .compaction: kind = "compaction"
        case .summary: kind = "summary"
        case .turnEnd(let r): kind = "turnEnd"; text = r.rawValue
        case .error: kind = "error"
        }
        var o: [String: JSONValue] = [
            "i": .int(i), "id": .string(e.id), "kind": .string(kind), "text": .string(text),
            "turn": .int(e.turn), "date": .string(iso.string(from: e.date)),
        ]
        // The divider where a wakeup fired (see Wakeups.swift).
        if case .notice(let severity) = e.kind, severity == "wakeup" { o["wakeup"] = .bool(true) }
        if let t {
            var tj = tool(t)
            // The thread's row for a subagent opens it.
            if let child, case .object(var d) = tj { d["subagent"] = .string(child); tj = .object(d) }
            o["tool"] = tj
        }
        return .object(o)
    }

    static func tool(_ t: ToolCallState) -> JSONValue {
        var o: [String: JSONValue] = [
            "id": .string(t.id), "title": .string(t.title), "kind": .string(t.kind.rawValue), "status": .string(t.status.rawValue),
            "paths": .array(t.locations.map { .string($0.path) }),
        ]
        if let c = t.command { o["command"] = .string(c) }
        if let d = t.commandDescription { o["description"] = .string(d) }
        if let x = t.exitCode { o["exitCode"] = .int(x) }
        let out = t.terminalOutput ?? t.textContent
        if !out.isEmpty { o["output"] = .string(String(out.suffix(4000))) }
        o["diffs"] = .array(t.fileDiffs.prefix(6).map { d in
            var lines: [JSONValue] = []
            outer: for h in d.hunks {
                for l in h.lines {
                    if lines.count >= 80 { break outer }
                    let sign = l.kind == .added ? "+" : (l.kind == .removed ? "-" : " ")
                    lines.append(["t": .string(sign), "text": .string(l.text)])
                }
            }
            return ["path": .string(d.path), "added": .int(d.added), "removed": .int(d.removed), "lines": .array(lines)]
        })
        return .object(o)
    }

    static func meta(_ s: AgentSession, handler: ControlHandler) -> JSONValue {
        var o: [String: JSONValue] = [
            "state": .string(ControlHandler.stateName(s)), "title": .string(s.title), "activity": .string(s.activityLine),
            "context": .double(s.usage?.fraction ?? 0), "cost": .double(s.cost),
            "pendingRequests": requests(s),
            "plan": .array(s.plan.map { ["content": .string($0.content), "status": .string($0.status.rawValue)] }),
            "background": .array(s.backgroundProcesses.map {
                ["id": .string($0.id), "title": .string($0.title), "state": .string($0.state), "canStop": .bool($0.canStop)]
            }),
            "wakeups": wakeups(s),
            "subagents": .array(s.children.map {
                ["id": .string($0.id.uuidString), "label": .string($0.subagentLabel), "state": .string($0.subagentState ?? "")]
            }),
            "changedFiles": .array(s.changedFiles.map { .string($0.path) }),
            // Paused: no adapter session behind it (after a relaunch, say); sending a message or `resume` starts it again.
            "paused": .bool((s.status == .notStarted || s.status == .stopped) && s.record.plannedPrompt == nil),
            "sessionId": .string(s.sessionId ?? ""),
        ]
        if let m = s.record.mode { o["mode"] = .string(m) }
        if let m = s.record.model { o["model"] = .string(m) }
        o["suggestedReplies"] = .array(s.suggestedReplies.prefix(4).map { .string($0) })
        o["commands"] = .array(s.availableCommands.prefix(80).map { ["name": .string($0.name), "description": .string($0.description)] })
        // Mode, model and effort pickers: `set {agent, option, value}` changes one.
        let pickers = [s.modeOption, s.modelOption, s.effortOption].compactMap { $0 }
        o["config"] = .array(pickers.map { opt in
            ["id": .string(opt.id), "name": .string(opt.name), "category": .string(opt.category ?? opt.id),
             "current": .string(opt.currentString ?? ""),
             "options": .array(opt.options.map { ["value": .string($0.value), "name": .string($0.name)] })]
        })
        o["links"] = .array(s.linkItems.prefix(30).map { l in
            var d: [String: JSONValue] = ["url": .string(l.url), "count": .int(l.count)]
            if let t = l.title { d["title"] = .string(t) }
            return .object(d)
        })
        return .object(o)
    }

    /// Everything one agent changed in a file, newest edit last: the phone's diff view.
    static func fileDiff(_ s: AgentSession, path: String) -> JSONValue {
        var lines: [JSONValue] = []
        var added = 0, removed = 0
        for t in s.orderedTools {
            for d in t.fileDiffs where d.path == path {
                added += d.added; removed += d.removed
                for h in d.hunks {
                    if lines.count >= 600 { break }
                    lines.append(["t": "@", "text": .string(h.header)])
                    for l in h.lines where lines.count < 600 {
                        lines.append(["t": .string(l.kind == .added ? "+" : (l.kind == .removed ? "-" : " ")), "text": .string(l.text)])
                    }
                }
            }
        }
        return ["path": .string(path), "added": .int(added), "removed": .int(removed), "lines": .array(lines)]
    }

    static func archivedCard(_ r: AgentRecord) -> JSONValue {
        ["id": .string(r.id.uuidString), "title": .string(r.title), "state": "archived", "project": .string(r.projectPath),
         "cwd": .string(r.cwd), "cost": .double(r.cost ?? 0), "bookmarked": .bool(r.isBookmarked),
         "updated": .string(iso.string(from: r.archivedAt ?? r.lastActivityAt)),
         "activity": "", "context": .double(0), "pending": 0, "pendingRequests": []]
    }

    /// Entries `from..<to` of the transcript with their indexes.
    static func entries(_ s: AgentSession, from: Int, to: Int) -> [JSONValue] {
        let all = s.entries
        let lo = max(0, from), hi = min(all.count, to)
        guard lo < hi else { return [] }
        return (lo..<hi).map { entry($0, all[$0], in: s) }
    }
}
