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
        // Which agent runs it, once there is more than one to tell apart (the Mac's rule for its card line).
        let st = handler.store.settings
        if st.hasMultipleProviders || s.record.providerID != .claude {
            o["providerName"] = .string(st.provider(s.record.providerID)?.name ?? s.record.providerID.rawValue)
        }
        // The soonest pending wakeup, so the list can say an idle agent will wake itself.
        if let w = s.nextWakeup {
            o["nextWakeup"] = ["title": .string(w.title), "due": w.due.map { .string(iso.string(from: $0)) } ?? .null]
        }
        if let h = widgetSummary(s.record) { o["widgetSummary"] = h }
        if let c = compaction(s) { o["compaction"] = c }
        return .object(o)
    }

    /// The card's compaction chip (`CompactionChipState`): `compacting`, `soon` with the time (the phone counts
    /// down on its own clock and shows it in the last 10 minutes), `undo` or `redo` with the mark's id.
    static func compaction(_ s: AgentSession) -> JSONValue? {
        switch s.compactionChip(window: nil) {
        case nil: return nil
        case .compacting: return ["kind": "compacting"]
        case .soon(let at): return ["kind": "soon", "at": .string(iso.string(from: at))]
        case .undo(let id): return ["kind": "undo", "id": .string(id)]
        case .redo(let id): return ["kind": "redo", "id": .string(id)]
        }
    }

    /// `context.breakdown`: the Context row's sheet. Everything but `used` and `size` is the Mac's estimate (shown
    /// with "≈"). `suggestion` is "Summarize from before <label>" and is only there when the Mac would offer it now.
    static func contextBreakdown(_ s: AgentSession) -> JSONValue {
        guard let b = s.contextBreakdown else { return ["canCompact": .bool(s.canCompactNow)] }
        return contextBreakdown(b, canSummarize: { s.canSummarize(from: $0) }, canCompact: s.canCompactNow)
    }

    static func contextBreakdown(_ b: ContextBreakdown, canSummarize: (String) -> Bool, canCompact: Bool) -> JSONValue {
        var o: [String: JSONValue] = [
            "used": .int(b.used), "size": .int(b.size), "canCompact": .bool(canCompact),
            "rows": .array(b.rows.map { r in
                var ro: [String: JSONValue] = ["kind": .string(r.kind.rawValue), "title": .string(r.kind.title), "tokens": .int(r.tokens), "count": .int(r.count)]
                if let t = r.top { ro["top"] = ["label": .string(t.label), "tokens": .int(t.tokens), "count": .int(t.count)] }
                return .object(ro)
            }),
        ]
        if let g = b.suggestion, canSummarize(g.entryId) {
            o["suggestion"] = ["entry": .string(g.entryId), "label": .string(g.label)]
        }
        return .object(o)
    }

    // MARK: Widgets

    /// The Overview card's widget line (`AgentRecord.widgetHighlight`): the first callout, else a pinned widget's
    /// summary, with that widget's first progress block as `progress`.
    static func widgetSummary(_ r: AgentRecord) -> JSONValue? {
        guard let h = r.widgetHighlight else { return nil }
        var o: [String: JSONValue] = ["text": .string(h.text), "callout": .bool(h.callout)]
        if let t = h.tone { o["tone"] = .string(t) }
        if !h.callout, let w = r.orderedWidgets.first(where: \.isPinned), let f = w.blocks.first(where: { $0.type == "progress" })?.fraction {
            o["progress"] = .double(f)
        }
        return .object(o)
    }

    /// Live widgets in the Mac's order: pinned first, then newest first.
    static func widgets(_ r: AgentRecord) -> JSONValue {
        .array(r.orderedWidgets.map { widget($0, open: r.isWidgetOpen($0)) })
    }

    static func widget(_ w: AgentWidget, open: Bool) -> JSONValue {
        var o: [String: JSONValue] = [
            "id": .string(w.id), "pinned": .bool(w.isPinned), "open": .bool(open),
            "updated": .string(iso.string(from: w.updatedAt)),
            "blocks": .array(w.blocks.enumerated().map { widgetBlock($1, index: $0) }),
        ]
        if let t = w.title { o["title"] = .string(t) }
        if let s = w.effectiveSummary {
            var so: [String: JSONValue] = ["text": .string(s.text)]
            if let t = s.tone { so["tone"] = .string(t) }
            o["summary"] = .object(so)
        }
        if let e = w.expiresAt { o["expires"] = .string(iso.string(from: e)) }
        return .object(o)
    }

    /// Every block type with the fields it uses; fields that are unset are left out.
    static func widgetBlock(_ b: WidgetBlock, index: Int) -> JSONValue {
        var o: [String: JSONValue] = ["type": .string(b.type), "index": .int(index)]
        func put(_ k: String, _ v: String?) { if let v { o[k] = .string(v) } }
        put("id", b.id)
        put("text", b.text)
        put("label", b.label)
        put("value", b.value)
        put("detail", b.detail)
        put("tone", b.tone)
        put("path", b.path)
        put("since", b.since)
        if let f = b.fraction { o["fraction"] = .double(f) }
        if let t = b.trend { o["trend"] = .array(t.map { .double($0) }) }
        if let c = b.columns { o["columns"] = .array(c.map { .string($0) }) }
        if let r = b.rows { o["rows"] = .array(r.map { .array($0.map { .string($0) }) }) }
        if let l = b.lines { o["lines"] = .array(l.map { .string($0) }) }
        if let m = b.max { o["max"] = .int(m) }
        if let n = b.notify { o["notify"] = .bool(n) }
        if let items = b.items {
            o["items"] = .array(items.map { i in
                var d: [String: JSONValue] = ["text": .string(i.text)]
                if let x = i.done { d["done"] = .bool(x) }
                if let x = i.url { d["url"] = .string(x) }
                if let x = i.note { d["note"] = .string(x) }
                if let x = i.state { d["state"] = .string(x) }
                // The word read the way the Mac colours it (done, running, todo, failed, held).
                if let x = WidgetState.classify(i.state) { d["status"] = .string(x.rawValue) }
                if let x = i.value { d["value"] = .string(x) }
                if let x = i.tone { d["tone"] = .string(x) }
                return .object(d)
            })
        }
        if let bs = b.buttons {
            o["buttons"] = .array(bs.map { x in
                var d: [String: JSONValue] = ["label": .string(x.label), "confirm": .bool(x.confirm == true), "primary": .bool(x.primary == true)]
                if let a = x.action { d["action"] = .string(a) }
                if let u = x.open { d["open"] = .string(u) }
                if let c = x.copy { d["copy"] = .string(c) }
                if x.markdown == true { d["markdown"] = .bool(true) }
                return .object(d)
            })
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
        guard let id = e.toolCallId, let t = s.tools[id] else { return entry(i, e, tool: nil, child: nil, queued: e.kind == .user && s.queuedEntryIds.contains(e.id)) }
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
    static func entry(_ i: Int, _ e: TranscriptEntry, tool t: ToolCallState?, child: String?, queued: Bool = false) -> JSONValue {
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
        // Sent while the agent works and not taken in yet: the phone dims it with Edit and Remove.
        if queued { o["queued"] = .bool(true) }
        // The divider where a wakeup fired (see Wakeups.swift).
        if case .notice(let severity) = e.kind, severity == "wakeup" { o["wakeup"] = .bool(true) }
        // A `!command` run (a user turn carrying its output, or a note kept for the next message): the phone draws the card.
        if let r = e.shell {
            o["shell"] = [
                "command": .string(r.command), "cwd": .string(r.cwd), "exitCode": .int(Int(r.exitCode)), "seconds": .double(r.seconds),
                "output": .string(String(r.output.suffix(20_000))), "totalLines": .int(r.totalLines), "truncated": .bool(r.truncated),
                "timedOut": .bool(r.timedOut), "kept": .bool(kind == "notice"),
            ]
        }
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
        // A `widget_show` call: the phone draws the widget instead of a tool row.
        if let w = t.inlineWidget { o["widget"] = widget(w, open: true) }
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
        // Retry on the latest error row (a transient failure) and Continue on an "Adapter exited" row, as on the Mac.
        o["canRetry"] = .bool(s.canRetry)
        if let c = s.continueEntryId { o["continueEntry"] = .string(c) }
        // The versions icon: how many the card has and what the ones in the background are doing.
        if s.record.hasVersions {
            o["versionCount"] = .int(s.record.shownVersions.count)
            switch handler.store.versionsActivity(of: s) {
            case .idle: break
            case .working: o["versionsActivity"] = "working"
            case .needsYou: o["versionsActivity"] = "needs you"
            case .finished: o["versionsActivity"] = "finished"
            case .error: o["versionsActivity"] = "error"
            }
        }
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
