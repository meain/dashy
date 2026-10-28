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
        return .object(o)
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
        if let id = e.toolCallId, let t = s.tools[id] { o["tool"] = tool(t) }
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
            "subagents": .array(s.children.map {
                ["id": .string($0.id.uuidString), "label": .string($0.subagentLabel), "state": .string($0.subagentState ?? "")]
            }),
            "changedFiles": .array(s.changedFiles.map { .string($0.path) }),
        ]
        if let m = s.record.mode { o["mode"] = .string(m) }
        if let m = s.record.model { o["model"] = .string(m) }
        return .object(o)
    }

    /// Entries `from..<to` of the transcript with their indexes.
    static func entries(_ s: AgentSession, from: Int, to: Int) -> [JSONValue] {
        let all = s.entries
        let lo = max(0, from), hi = min(all.count, to)
        guard lo < hi else { return [] }
        return (lo..<hi).map { entry($0, all[$0], in: s) }
    }
}
