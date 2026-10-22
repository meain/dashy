import Foundation

/// Runs remote-control commands against the store. Commands and arguments are documented in `dashy-cli help`.
@MainActor
public final class ControlHandler {
    let store: AgentStore

    public init(store: AgentStore) { self.store = store }

    public func handle(_ cmd: String, _ args: JSONValue) async throws -> JSONValue {
        switch cmd {
        case "ping": return ["agents": .int(store.agents.count), "pid": .int(Int(ProcessInfo.processInfo.processIdentifier))]
        case "agents": return agents(args)
        case "show": return show(try resolve(args), tail: args["tail"]?.intValue ?? 6)
        case "start": return try await start(args)
        case "send": return try await send(args)
        case "wait": return try await wait(args)
        case "stop":
            let s = try resolve(args)
            s.cancel()
            return summary(s)
        case "approve": return try answer(args, allow: true)
        case "deny": return try answer(args, allow: false)
        case "begin": // start a planned agent
            let s = try resolve(args)
            guard s.record.plannedPrompt != nil else { throw ControlError("\(s.title) isn't a planned agent") }
            store.startPlanned(s)
            return summary(s)
        case "archive":
            let s = try resolve(args)
            await store.archive(s, removeWorkspace: args["removeWorkspace"]?.boolValue ?? false)
            return ["archived": .string(s.id.uuidString)]
        default:
            if let r = try await scheduleCommand(cmd, args) { return r }
            throw ControlError("Unknown command \"\(cmd)\"")
        }
    }

    // MARK: Lookup

    /// An agent by full id, id prefix (4+ characters) or a unique part of its title.
    func resolve(_ args: JSONValue) throws -> AgentSession {
        guard let ref = args["agent"]?.stringValue, !ref.isEmpty else { throw ControlError("Missing agent") }
        let roots = store.agents.filter { !$0.isSubagent }
        if let id = UUID(uuidString: ref), let s = roots.first(where: { $0.id == id }) { return s }
        let lower = ref.lowercased()
        var hits = lower.count >= 4 ? roots.filter { $0.id.uuidString.lowercased().hasPrefix(lower) } : []
        if hits.isEmpty { hits = roots.filter { $0.title.lowercased() == lower } }
        if hits.isEmpty { hits = roots.filter { $0.title.lowercased().contains(lower) } }
        switch hits.count {
        case 0: throw ControlError("No agent matches \"\(ref)\"")
        case 1: return hits[0]
        default:
            let names = hits.map { "\($0.id.uuidString.prefix(8)) \($0.title)" }.joined(separator: ", ")
            throw ControlError("\"\(ref)\" matches \(hits.count) agents: \(names)")
        }
    }

    // MARK: Output

    static func stateName(_ s: AgentSession) -> String {
        if s.record.plannedPrompt != nil, s.status == .notStarted { return "planned" }
        switch s.state {
        case .needsYou: return "needs-you"
        case .error: return "error"
        case .working: return "working"
        case .connecting: return "starting"
        case .unread: return "done"
        case .idle: return "idle"
        }
    }

    private static let iso: ISO8601DateFormatter = ISO8601DateFormatter()

    func summary(_ s: AgentSession) -> JSONValue {
        var o: [String: JSONValue] = [
            "id": .string(s.id.uuidString),
            "title": .string(s.title),
            "state": .string(Self.stateName(s)),
            "project": .string(s.record.projectPath),
            "cwd": .string(s.record.cwd),
            "isolation": .string(s.record.isolation.rawValue),
            "turn": .int(s.turn),
            "cost": .double(s.cost),
            "pending": .int(s.allPending.count),
            "updated": .string(Self.iso.string(from: s.record.lastActivityAt)),
        ]
        if let m = s.record.model { o["model"] = .string(m) }
        if let m = s.record.mode { o["mode"] = .string(m) }
        if let t = s.lastAgentSnippet { o["lastMessage"] = .string(t) }
        if let e = s.lastError { o["error"] = .string(e) }
        if let p = s.record.plannedPrompt { o["plannedPrompt"] = .string(p) }
        return .object(o)
    }

    func pendingJSON(_ s: AgentSession) -> JSONValue {
        .array(s.allPending.map { owner, p in
            var o: [String: JSONValue] = ["id": .string(p.id), "summary": .string(p.summary)]
            if owner !== s { o["subagent"] = .string(owner.subagentLabel) }
            switch p.kind {
            case .permission(let r):
                o["kind"] = "permission"
                o["options"] = .array(r.options.map { ["id": .string($0.optionId), "name": .string($0.name), "kind": .string($0.kind.rawValue)] })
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

    func agents(_ args: JSONValue) -> JSONValue {
        let wanted = args["state"]?.stringValue
        var list = store.agents.filter { !$0.isSubagent }.map(summary)
        if let wanted { list = list.filter { $0["state"]?.stringValue == wanted } }
        if args["all"]?.boolValue == true {
            list += store.archived.map { r in
                ["id": .string(r.id.uuidString), "title": .string(r.title), "state": "archived",
                 "project": .string(r.projectPath), "cwd": .string(r.cwd), "cost": .double(r.cost ?? 0),
                 "updated": .string(Self.iso.string(from: r.lastActivityAt))]
            }
        }
        return .array(list)
    }

    func show(_ s: AgentSession, tail: Int) -> JSONValue {
        let talk = s.entries.filter {
            switch $0.kind {
            case .user, .agent, .error: return true
            default: return false
            }
        }
        let lines: [JSONValue] = talk.suffix(max(tail, 0)).map {
            let who: String
            switch $0.kind {
            case .user: who = "user"
            case .error: who = "error"
            default: who = "agent"
            }
            return ["role": .string(who), "text": .string($0.text), "turn": .int($0.turn)]
        }
        var o = summary(s).objectValue ?? [:]
        o["transcript"] = .array(lines)
        o["pendingRequests"] = pendingJSON(s)
        o["changedFiles"] = .array(s.changedFiles.map { .string($0.path) })
        if let p = s.record.plannedPrompt { o["plannedPrompt"] = .string(p) }
        return .object(o)
    }

    // MARK: Commands

    private func start(_ args: JSONValue) async throws -> JSONValue {
        let plan = args["plan"]?.boolValue ?? false
        let prompt = args["prompt"]?.stringValue ?? ""
        guard !prompt.isEmpty else { throw ControlError("Missing prompt") }
        guard let project = args["project"]?.stringValue, !project.isEmpty else { throw ControlError("Missing project") }
        guard FileManager.default.fileExists(atPath: (project as NSString).expandingTildeInPath) else {
            throw ControlError("No such directory: \(project)")
        }
        let iso: Isolation
        switch args["isolation"]?.stringValue ?? "same" {
        case "same", "sameDirectory": iso = .sameDirectory
        case "jj", "jjWorkspace": iso = .jjWorkspace
        case "git", "gitWorktree": iso = .gitWorktree
        case let other: throw ControlError("Unknown isolation \"\(other)\" (same, jj or git)")
        }
        let req = NewAgentRequest(prompt: prompt, projectPath: (project as NSString).expandingTildeInPath, isolation: iso,
                                  mode: args["mode"]?.stringValue, model: args["model"]?.stringValue,
                                  effort: args["effort"]?.stringValue, title: args["title"]?.stringValue, planOnly: plan)
        // A remote start shouldn't move the highlight in the window.
        let before = store.selectedId
        store.lastError = nil
        let created = await store.create(req)
        if before != nil, store.agent(before) != nil { store.selectedId = before }
        guard let s = created else { throw ControlError(store.lastError ?? "Couldn't start the agent") }
        if !plan { try await waitForTurn(s, after: 0) }
        return summary(s)
    }

    private func send(_ args: JSONValue) async throws -> JSONValue {
        let s = try resolve(args)
        guard let text = args["text"]?.stringValue, !text.isEmpty else { throw ControlError("Missing text") }
        let before = s.turn
        store.send(text, to: s, interrupt: args["interrupt"]?.boolValue ?? false)
        try await waitForTurn(s, after: before)
        return summary(s)
    }

    /// The prompt goes out asynchronously (the agent may have to start first). Wait until it has,
    /// so a following `wait` doesn't see the agent idle before its turn begins.
    private func waitForTurn(_ s: AgentSession, after turn: Int) async throws {
        let began = Date()
        while s.turn <= turn {
            if case .failed(let m) = s.status { throw ControlError("The agent failed to start: \(m)") }
            let elapsed = Date().timeIntervalSince(began)
            // Still not starting after a few seconds means the start failed.
            if (s.status == .stopped || s.status == .notStarted), elapsed > 3 {
                throw ControlError(store.lastError ?? "The agent didn't start")
            }
            if elapsed > 90 { throw ControlError("Timed out waiting for the prompt to be sent") }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    func scheduleCommand(_ cmd: String, _ args: JSONValue) async throws -> JSONValue? { nil }

    /// Block until the agent finishes its turn (or needs you, or the timeout passes).
    private func wait(_ args: JSONValue) async throws -> JSONValue {
        let s = try resolve(args)
        let timeout = args["timeout"]?.doubleValue ?? 600
        let stopOnAttention = args["attention"]?.boolValue ?? true
        let deadline = timeout > 0 ? Date().addingTimeInterval(timeout) : nil
        var reason = "idle"
        while true {
            let st = s.state
            if st == .needsYou, stopOnAttention { reason = "needs-you"; break }
            if st != .working, st != .connecting, st != .needsYou { reason = st == .error ? "error" : "idle"; break }
            if let deadline, Date() > deadline { reason = "timeout"; break }
            try await Task.sleep(for: .milliseconds(250))
        }
        var o = summary(s).objectValue ?? [:]
        o["reason"] = .string(reason)
        // The full last reply, not the card snippet.
        if let last = s.entries.last(where: { $0.kind == .agent }) { o["lastMessage"] = .string(last.text) }
        o["pendingRequests"] = pendingJSON(s)
        return .object(o)
    }

    private func answer(_ args: JSONValue, allow: Bool) throws -> JSONValue {
        let s = try resolve(args)
        let requests = s.allPending
        guard !requests.isEmpty else { throw ControlError("\(s.title) has nothing pending") }
        let wanted = args["request"]?.stringValue
        guard let (owner, p) = wanted.flatMap({ id in requests.first { $0.1.id.hasPrefix(id) } }) ?? requests.first else {
            throw ControlError("No pending request \(wanted ?? "")")
        }
        guard case .permission(let r) = p.kind else {
            throw ControlError("\"\(p.summary)\" isn't a permission. Reply with `send` to answer it in words.")
        }
        if allow {
            let always = args["always"]?.boolValue ?? false
            let option = args["option"]?.stringValue.flatMap { id in r.options.first { $0.optionId == id } }
                ?? (always ? r.options.first { $0.kind == .allowAlways } : nil)
                ?? r.options.first { $0.kind == .allowOnce }
                ?? r.options.first { $0.isAllow }
            guard let option else { throw ControlError("The request has no allow option") }
            owner.answerPermission(p.id, optionId: option.optionId)
        } else {
            owner.rejectPermission(p.id)
        }
        return summary(s)
    }
}
