import Foundation
import Observation

/// Resumes a continuation once: from whichever of a change, a timer or a cancel comes first.
final class OnceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<Void, Never>?
    private var fired = false

    func arm(_ c: CheckedContinuation<Void, Never>) {
        let now: Bool = lock.withLock {
            if fired { return true }
            cont = c
            return false
        }
        if now { c.resume() }
    }

    func fire() {
        let c: CheckedContinuation<Void, Never>? = lock.withLock {
            if fired { return nil }
            fired = true
            defer { cont = nil }
            return cont
        }
        c?.resume()
    }
}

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
        case "env": return try await env(args)
        case "approve": return try answer(args, allow: true)
        case "deny": return try answer(args, allow: false)
        case "begin": // start a planned agent
            let s = try resolve(args)
            guard s.record.plannedPrompt != nil else { throw ControlError("\(s.title) isn't a planned agent") }
            store.startPlanned(s, mode: args["mode"]?.stringValue)
            return summary(s)
        case "fork":
            let s = try resolve(args)
            let before = store.selectedId
            let f: AgentSession
            // `entry` or `turn` forks at a message (before a user message, through an agent message); without them
            // the whole conversation is copied.
            let at: String? = (args["entry"] != nil || args["turn"] != nil) ? try rewindTarget(s, args) : nil
            do { f = try await store.fork(s, at: at, title: args["title"]?.stringValue, prompt: args["prompt"]?.stringValue) } catch {
                throw ControlError((error as? ControlError)?.message ?? "Couldn't fork: \(error)")
            }
            if before != nil, store.agent(before) != nil { store.selectedId = before }
            if args["prompt"]?.stringValue?.isEmpty == false { try await waitForTurn(f, after: 0) }
            return summary(f)
        case "compact": return try await compact(args)
        case "btw":
            let s = try resolve(args)
            let questions = (args["questions"]?.arrayValue ?? []).compactMap(\.stringValue)
            guard !questions.isEmpty else { throw ControlError("btw needs a question") }
            let chat = store.makeSideChat(s, persist: false)
            chat.headless = true
            defer { chat.close() }
            for q in questions { await chat.ask(q) }
            if let t = chat.turns.first, t.answer.isEmpty, let e = t.error { throw ControlError("Couldn't ask: \(e)") }
            return ["turns": .array(chat.turns.map {
                ["question": .string($0.question), "answer": .string($0.answer), "error": $0.error.map { .string($0) } ?? .null]
            })]
        case "bookmark":
            let on = args["on"]?.boolValue ?? true
            if let s = try? resolve(args) {
                store.setBookmarked(s.id, on)
                return summary(s)
            }
            let r = try resolveArchived(args)
            store.setBookmarked(r.id, on)
            return ["id": .string(r.id.uuidString), "title": .string(r.title), "state": "archived", "bookmarked": .bool(on)]
        case "pin":
            let s = try resolve(args)
            if s.isSubagent { throw ControlError("Subagents can't be pinned") }
            store.setPinned(s.id, args["on"]?.boolValue ?? true)
            return summary(s)
        case "tag":
            let text = args["tag"]?.stringValue
            if let s = try? resolve(args) {
                store.setTag(s.id, text)
                return summary(s)
            }
            let r = try resolveArchived(args)
            store.setTag(r.id, text)
            return ["id": .string(r.id.uuidString), "title": .string(r.title), "state": "archived", "tag": .string(text ?? "")]
        case "delete":
            let r = try resolveArchived(args)
            if r.isBookmarked { throw ControlError("\"\(r.title)\" is bookmarked. Remove the bookmark first: bookmark --off") }
            await store.deleteArchived(r.id, removeWorkspace: args["removeWorkspace"]?.boolValue ?? false)
            return ["deleted": .string(r.title), "id": .string(r.id.uuidString)]
        case "archive":
            let s = try resolve(args)
            await store.archive(s, removeWorkspace: args["removeWorkspace"]?.boolValue ?? false)
            return ["archived": .string(s.id.uuidString)]
        default:
            if let r = try await manageCommand(cmd, args) { return r }
            if let r = try await agentToolCommand(cmd, args) { return r }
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

    /// An archived agent, by the same kinds of reference. Delete and unarchive only apply to these;
    /// `activeError` is what a reference to a live agent gets.
    func resolveArchived(_ args: JSONValue, activeError: String = "Archive it first: only archived agents can be deleted") throws -> AgentRecord {
        guard let ref = args["agent"]?.stringValue, !ref.isEmpty else { throw ControlError("Missing agent") }
        if store.agents.contains(where: { $0.id.uuidString.caseInsensitiveCompare(ref) == .orderedSame }) {
            throw ControlError(activeError)
        }
        let lower = ref.lowercased()
        var hits = lower.count >= 4 ? store.archived.filter { $0.id.uuidString.lowercased().hasPrefix(lower) } : []
        if hits.isEmpty { hits = store.archived.filter { $0.title.lowercased() == lower } }
        if hits.isEmpty { hits = store.archived.filter { $0.title.lowercased().contains(lower) } }
        switch hits.count {
        case 0:
            if (try? resolve(args)) != nil { throw ControlError(activeError) }
            throw ControlError("No archived agent matches \"\(ref)\"")
        case 1: return hits[0]
        default: throw ControlError("\"\(ref)\" matches \(hits.count) archived agents: \(hits.map { "\($0.id.uuidString.prefix(8)) \($0.title)" }.joined(separator: ", "))")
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
        case .background: return "background"
        case .idle: return "idle"
        }
    }

    static let iso: ISO8601DateFormatter = ISO8601DateFormatter()

    /// `compact AGENT [action: now|undo|redo|list]`
    func compact(_ args: JSONValue) async throws -> JSONValue {
        let s = try resolve(args)
        do {
            switch args["action"]?.stringValue ?? "now" {
            case "list":
                return ["compactions": .array((s.record.compactions ?? []).map { markJSON($0, s) })]
            case "undo":
                try await store.undoCompaction(s, id: args["id"]?.stringValue)
            case "redo":
                try await store.redoCompaction(s, id: args["id"]?.stringValue)
            default:
                let m = try await store.compact(s)
                return ["compaction": markJSON(m, s), "agent": summary(s)]
            }
        } catch {
            throw ControlError((error as? ControlError)?.message ?? (error as? ACPError)?.message ?? "\(error)")
        }
        return ["agent": summary(s), "compactions": .array((s.record.compactions ?? []).map { markJSON($0, s) })]
    }

    func markJSON(_ m: CompactionMark, _ s: AgentSession) -> JSONValue {
        var o: [String: JSONValue] = [
            "id": .string(m.id), "at": .string(Self.iso.string(from: m.at)), "trigger": .string(m.trigger.rawValue),
            "session": .string(m.sessionId), "restored": .bool(m.isRestored),
            "canUndo": .bool(s.canUndoCompaction(m.id)), "canRedo": .bool(s.canRedoCompaction(m.id)),
        ]
        if let b = m.tokensBefore { o["tokensBefore"] = .int(b) }
        if let a = m.tokensAfter { o["tokensAfter"] = .int(a) }
        if let r = m.restoredSessionId { o["restoredSession"] = .string(r) }
        if let t = m.summary { o["summary"] = .string(t) }
        return .object(o)
    }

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
            "bookmarked": .bool(s.record.isBookmarked),
            "pinned": .bool(s.record.isPinned),
            "updated": .string(Self.iso.string(from: s.record.lastActivityAt)),
        ]
        if let t = s.record.tag { o["tag"] = .string(t) }
        if let p = s.record.provider { o["provider"] = .string(p) }
        if s.record.isSnoozed {
            // Hidden from Agents until then: a time, its next message, or the end of its turn.
            var so: [String: JSONValue] = [:]
            if let d = s.record.snoozedUntil { so["until"] = .string(Self.iso.string(from: d)) }
            so["kind"] = .string(s.record.snoozedUntil != nil ? "date" : (s.record.snoozedUntilDone == true ? "done" : "message"))
            o["snoozed"] = .object(so)
        }
        if let f = s.record.forkedFrom {
            var fo: [String: JSONValue] = ["id": .string(f.agentId.uuidString), "title": .string(f.title)]
            if let t = f.turn { fo["turn"] = .int(t) }
            o["forkedFrom"] = .object(fo)
        }
        if let b = s.record.budget { o["budget"] = Self.budgetJSON(b, spent: s.cost, workSeconds: s.workSeconds) }
        if let m = s.record.model { o["model"] = .string(m) }
        if let m = s.record.mode { o["mode"] = .string(m) }
        o["env"] = .string(s.envState.label)
        if let t = s.lastAgentSnippet { o["lastMessage"] = .string(t) }
        if let t = s.lastUserSnippet { o["lastUser"] = .string(t) }
        if let e = s.lastError { o["error"] = .string(e) }
        if let sid = s.record.scheduleId, let name = store.schedules.first(where: { $0.id == sid })?.name { o["schedule"] = .string(name) }
        if let p = s.record.plannedPrompt { o["plannedPrompt"] = .string(p) }
        if let at = s.record.plannedStartAt { o["startsAt"] = .string(ISO8601DateFormatter().string(from: at)) }
        if let q = s.record.afterFree, let place = store.queuePlace(s) {
            var qo: [String: JSONValue] = ["place": .int(place.place), "waitingOn": .array(place.waitingOn.map { .string($0.title) }),
                                           "held": .bool(q.isHeld)]
            if let t = q.text { qo["text"] = .string(t) }
            o["queued"] = .object(qo)
        }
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
        var list = store.agents.filter { !$0.isSubagent }.map(summary)
        if args["all"]?.boolValue == true {
            // Newest archive first.
            let records = store.archived.sorted { ($0.archivedAt ?? $0.lastActivityAt) > ($1.archivedAt ?? $1.lastActivityAt) }
            list += records.map { r in
                ["id": .string(r.id.uuidString), "title": .string(r.title), "state": "archived",
                 "bookmarked": .bool(r.isBookmarked),
                 "project": .string(r.projectPath), "cwd": .string(r.cwd), "cost": .double(r.cost ?? 0),
                 "updated": .string(Self.iso.string(from: r.lastActivityAt))]
            }
        }
        // Filters apply to archived agents too.
        if let wanted = args["state"]?.stringValue { list = list.filter { $0["state"]?.stringValue == wanted } }
        if args["bookmarked"]?.boolValue == true { list = list.filter { $0["bookmarked"]?.boolValue == true } }
        if let sched = args["schedule"]?.stringValue?.lowercased() {
            list = list.filter { $0["schedule"]?.stringValue?.lowercased() == sched }
        }
        return .array(list)
    }

    /// `env`: the agent's direnv state, optionally after `allow` (runs `direnv allow`), `reload` or `skip`
    /// (turn direnv off for the project). Each action restarts the agent and waits until it is up again.
    func env(_ args: JSONValue) async throws -> JSONValue {
        let s = try resolve(args)
        switch args["action"]?.stringValue {
        case nil, "": break
        case "allow":
            try await store.allowDirenv(s)
        case "reload": store.reloadEnv(s)
        case "skip": store.disableDirenv(s)
        case let other?: throw ControlError("Unknown env action \(other) (allow, reload, skip)")
        }
        if args["action"]?.stringValue?.isEmpty == false {
            let deadline = Date().addingTimeInterval(330)
            try await Task.sleep(for: .milliseconds(300))
            while Date() < deadline {
                if s.status == .ready { break }
                if case .failed = s.status { break }
                try await Task.sleep(for: .milliseconds(200))
            }
        }
        return summary(s)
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
            // The id is what `rewind` and `summarize` take as `entry`.
            return ["id": .string($0.id), "role": .string(who), "text": .string($0.text), "turn": .int($0.turn)]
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
        // `afterFree`: created planned, and started once no other agent in its checkout is busy.
        let afterFree = args["afterFree"]?.boolValue ?? false
        // `at`: planned, and started by itself at that time (PlannedStart.swift).
        let startAt: Date?
        if let at = args["at"]?.stringValue {
            do { startAt = try StartTime.parse(at) } catch { throw ControlError("\(error)") }
        } else {
            startAt = nil
        }
        let plan = (args["plan"]?.boolValue ?? false) || afterFree || startAt != nil
        let prompt = try withAttachments(args["prompt"]?.stringValue ?? "", args)
        // `resume`: a Claude Code session id to continue (the phone's past chats); the prompt is optional then.
        let resume = args["resume"]?.stringValue.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        guard !prompt.isEmpty || resume != nil else { throw ControlError("Missing prompt") }
        if let resume {
            guard !plan else { throw ControlError("A resumed session can't be planned: leave out plan") }
            guard resume.count <= 200, resume.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else {
                throw ControlError("\"\(resume)\" isn't a session id")
            }
            // `create` refuses it too (for the phone and the window); here the message can name the command.
            if let why = store.resumeConflict(resume), let (r, isArchived) = store.agentUsingSession(resume) {
                throw ControlError("\(why) (dashy-cli \(isArchived ? "unarchive" : "fork") \(r.id.uuidString.prefix(8)))")
            }
        }
        guard let project = args["project"]?.stringValue, !project.isEmpty else { throw ControlError("Missing project") }
        guard Self.isDirectory((project as NSString).expandingTildeInPath) else {
            throw ControlError("No such directory: \(project)")
        }
        // Checked before anything starts: the session drops a value it can't match without a word.
        let provider = try Self.provider(args, store.settings)
        let effective = provider ?? store.settings.defaultProviderID
        let mode = try Self.option("mode", args, provider: effective)
        let model = try Self.option("model", args, provider: effective).flatMap { $0 == "default" ? nil : $0 }
        let effort = try Self.option("effort", args, provider: effective).flatMap { $0 == "default" ? nil : $0 }
        let iso: Isolation
        switch args["isolation"]?.stringValue ?? "same" {
        case "same", "sameDirectory": iso = .sameDirectory
        case "jj", "jjWorkspace": iso = .jjWorkspace
        case "git", "gitWorktree": iso = .gitWorktree
        case let other: throw ControlError("Unknown isolation \"\(other)\" (same, jj or git)")
        }
        // A resumed session loads first and then gets the prompt, so the turn count to wait past is known.
        let budget = try Self.budget(args, usd: "budget", minutes: "budgetMinutes")
        let req = NewAgentRequest(prompt: resume == nil ? prompt : "", projectPath: (project as NSString).expandingTildeInPath, isolation: iso,
                                  mode: mode, model: model,
                                  effort: effort, resumeSessionId: resume, title: args["title"]?.stringValue, planOnly: plan,
                                  budget: budget, startAt: startAt, tag: args["tag"]?.stringValue, provider: provider?.rawValue)
        // A remote start shouldn't move the highlight in the window.
        store.lastError = nil
        let created = await store.create(req, keepSelection: true)
        guard let s = created else { throw ControlError(store.lastError ?? "Couldn't start the agent") }
        if let resume {
            if case .failed(let m) = s.status { throw ControlError("Couldn't resume \(resume): \(m)") }
            if !prompt.isEmpty {
                let before = s.turn
                store.send(prompt, to: s)
                try await waitForTurn(s, after: before)
            }
        } else if afterFree {
            store.startWhenFree(s)
            // Free already: it starts now, so a following `wait` sees its turn.
            if s.record.afterFree == nil { try await waitForTurn(s, after: 0) }
        } else if !plan {
            try await waitForTurn(s, after: 0)
        }
        return summary(s)
    }

    /// True for an existing directory; a file of the same name isn't a project.
    static func isDirectory(_ path: String) -> Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &dir) && dir.boolValue
    }

    /// `model`, `mode` or `effort` from the args, checked against the shared list (`AgentOptions`, the same
    /// values a `dashy://new` link takes), so a typo is an error instead of a silent run on the default.
    /// nil when not given.
    static func option(_ key: String, _ args: JSONValue, options: AgentOptions = .shared, provider: ProviderID = .claude) throws -> String? {
        guard var v = args[key]?.stringValue else { return nil }
        let kind = AgentOptions.Kind(rawValue: key) ?? .effort
        if kind == .mode {
            // A level's name ("accept-edits", "bypass-permissions") stands for that agent's own mode id. Bypass permissions is for
            // the Mac's pickers only: an agent starting another agent here would hand out rights it may not have.
            let r = PermissionLevel.resolve(v, on: provider)
            if r.level == .fullAccess { throw ControlError("Bypass permissions can only be set in the Mac app") }
            if let level = r.level, r.id == nil { throw ControlError("\(provider.rawValue) has no \(level.label) mode") }
            if let id = r.id { v = id }
        }
        let known = options.values(kind, for: provider)
        // A provider that hasn't reported its lists yet (no session opened) can't say what is valid: take the value.
        if !options.hasReported(for: provider), v != "default" { return v }
        guard options.allows(kind, v, for: provider) else {
            if known.isEmpty { throw ControlError("\(provider.rawValue) has no \(key) setting") }
            throw ControlError("Unknown \(key) \"\(v)\" (\(known.sorted().joined(separator: ", ")))")
        }
        return v
    }

    /// `provider` from the args: nil when not given, else a provider that is set up and on.
    static func provider(_ args: JSONValue, _ settings: AppSettings) throws -> ProviderID? {
        guard let raw = args["provider"]?.stringValue?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        let id = ProviderID.resolve(raw)
        guard settings.provider(id) != nil else {
            let names = settings.allProviders.map(\.id.rawValue).joined(separator: ", ")
            throw ControlError("Unknown provider \"\(raw)\" (\(names))")
        }
        guard settings.isEnabled(id) else { throw ControlError("\(raw) is off. Turn it on in Settings › Providers.") }
        return id
    }

    /// Attached files go in as "Attached file: <path>" lines, like the app's composer does for non-image files.
    private func withAttachments(_ text: String, _ args: JSONValue) throws -> String {
        var body = text
        for p in args["attachments"]?.arrayValue?.compactMap(\.stringValue) ?? [] {
            guard FileManager.default.fileExists(atPath: p) else { throw ControlError("No such file: \(p)") }
            body += (body.isEmpty ? "" : "\n\n") + "Attached file: \(p)"
        }
        return body
    }

    private func send(_ args: JSONValue) async throws -> JSONValue {
        // An archived agent says so, with the command that brings it back.
        let s = try resolveLive(args)
        let text = try withAttachments(args["text"]?.stringValue ?? "", args)
        guard !text.isEmpty else { throw ControlError("Missing text") }
        let before = s.turn
        if args["afterFree"]?.boolValue ?? false {
            store.sendWhenFree(blocks: [.text(text)], display: text, to: s)
            if s.record.afterFree != nil { return summary(s) }
        } else {
            store.send(text, to: s, interrupt: args["interrupt"]?.boolValue ?? false)
        }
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
            let stoppedish = s.status == .stopped || s.status == .notStarted
            // Still not starting after a few seconds means the start failed.
            if stoppedish, elapsed > 3 { throw ControlError(store.lastError ?? "The agent didn't start") }
            if elapsed > 90 { throw ControlError("Timed out waiting for the prompt to be sent") }
            // Wake on a change to the turn or status, or when the next time limit is due.
            let due = (stoppedish ? 3 : 90) - elapsed + 0.01
            try await Self.awaitChange(limit: min(due, Self.changeCap)) { _ = s.turn; _ = s.status }
        }
    }

    /// Longest a waiter sleeps without a change: a backstop for state Observation doesn't see.
    static var changeCap: TimeInterval = 5

    /// Suspend until something `read` reads changes (Observation), `limit` seconds pass or the task is
    /// cancelled (then it throws `CancellationError`). The caller re-checks its condition afterwards.
    static func awaitChange(limit: TimeInterval, _ read: () -> Void) async throws {
        try Task.checkCancellation()
        let gate = OnceGate()
        var timer: Task<Void, Never>?
        await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                gate.arm(cont)
                withObservationTracking(read, onChange: { gate.fire() })
                timer = Task {
                    try? await Task.sleep(for: .seconds(max(0, limit)))
                    gate.fire()
                }
            }
        } onCancel: {
            gate.fire()
        }
        timer?.cancel()
        try Task.checkCancellation()
    }

    /// Block until the agent finishes its turn (or needs you, or the timeout passes).
    /// Wakes on a change to the agent's state, not on a poll; a cancelled request (the CLI went away)
    /// stops it at once.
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
            let left = deadline.map { $0.timeIntervalSinceNow + 0.01 } ?? Self.changeCap
            try await Self.awaitChange(limit: min(left, Self.changeCap)) { _ = s.state }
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

    // MARK: Schedules

    func scheduleJSON(_ s: Schedule) -> JSONValue {
        var o: [String: JSONValue] = [
            "id": .string(s.id.uuidString), "name": .string(s.name), "spec": .string(s.spec), "enabled": .bool(s.enabled),
            "prompt": .string(s.prompt), "project": .string(s.projectPath), "isolation": .string(s.isolation.rawValue),
            "catchUp": .bool(s.catchUp),
        ]
        if let p = s.provider { o["provider"] = .string(p) }
        if let m = s.model { o["model"] = .string(m) }
        if let m = s.mode { o["mode"] = .string(m) }
        if let e = s.effort { o["effort"] = .string(e) }
        if let u = s.runBudgetUSD { o["runBudgetUSD"] = .double(u) }
        if let m = s.runBudgetMinutes { o["runBudgetMinutes"] = .int(m) }
        if let n = s.nextRun() { o["next"] = .string(Self.iso.string(from: n)) }
        if let l = s.lastRunAt { o["lastRun"] = .string(Self.iso.string(from: l)) }
        if let r = s.lastResult { o["lastResult"] = .string(r) }
        if let a = s.lastAgentId { o["lastAgent"] = .string(a.uuidString) }
        return .object(o)
    }

    /// A number passed as a JSON number or a string, nil when absent. Negative or non-numeric is an error.
    static func number(_ args: JSONValue, _ key: String) throws -> Double? {
        guard let v = args[key], v != .null else { return nil }
        let n = v.doubleValue ?? v.stringValue.flatMap { Double($0.replacingOccurrences(of: "$", with: "")) }
        guard let n, n >= 0 else { throw ControlError("\(key) must be a number of zero or more") }
        return n
    }

    /// The caps in `args` as a budget; nil when neither is given (or both are zero).
    static func budget(_ args: JSONValue, usd: String, minutes: String) throws -> AgentBudget? {
        let u = try number(args, usd)
        let m = try number(args, minutes)
        let b = AgentBudget(usd: u, minutes: m.map { Int($0) })
        return b.isEmpty ? nil : b
    }

    static func budgetJSON(_ b: AgentBudget, spent: Double, workSeconds: Double) -> JSONValue {
        var o: [String: JSONValue] = ["spent": .double(spent), "workSeconds": .double(workSeconds)]
        if let u = b.usd { o["usd"] = .double(u) }
        if let m = b.minutes { o["minutes"] = .int(m) }
        if let h = b.hit { o["hit"] = .string(h) }
        if let r = b.reading(spent: spent, workSeconds: workSeconds) { o["level"] = .string(r.level == .ok ? "ok" : r.level == .warn ? "warn" : "tripped") }
        return .object(o)
    }

    static func isolation(_ s: String) throws -> Isolation {
        switch s {
        case "same": return .sameDirectory
        case "jj": return .jjWorkspace
        case "git": return .gitWorktree
        default: throw ControlError("Unknown isolation \"\(s)\" (same, jj or git)")
        }
    }

    func resolveSchedule(_ args: JSONValue) throws -> Schedule {
        guard let ref = args["name"]?.stringValue, !ref.isEmpty else { throw ControlError("Missing schedule name") }
        let lower = ref.lowercased()
        if let byName = store.schedules.first(where: { $0.name.lowercased() == lower }) { return byName }
        let byId = lower.count >= 4 ? store.schedules.filter { $0.id.uuidString.lowercased().hasPrefix(lower) } : []
        guard let first = byId.first else { throw ControlError("No schedule with name or id \"\(ref)\"") }
        guard byId.count == 1 else { throw ControlError("\"\(ref)\" matches \(byId.count) schedules; use more of the id or the name") }
        return first
    }

    func scheduleCommand(_ cmd: String, _ args: JSONValue) async throws -> JSONValue? {
        switch cmd {
        case "schedule.ls":
            return .array(store.schedules.map(scheduleJSON))
        case "schedule.add":
            guard let name = args["name"]?.stringValue, !name.isEmpty else { throw ControlError("Missing schedule name") }
            guard let prompt = args["prompt"]?.stringValue, !prompt.isEmpty else { throw ControlError("Missing prompt") }
            guard let project = args["project"]?.stringValue, !project.isEmpty else { throw ControlError("Missing project") }
            let path = (project as NSString).expandingTildeInPath
            guard Self.isDirectory(path) else { throw ControlError("No such directory: \(project)") }
            guard let spec = args["when"]?.stringValue else { throw ControlError("Missing --when (or --every / --cron)") }
            // A schedule stores nil for "use the default". Its provider is fixed now: the one named, else today's default.
            let provider = try Self.provider(args, store.settings) ?? store.settings.defaultProviderID
            let model = try Self.option("model", args, provider: provider).flatMap { $0 == "default" ? nil : $0 }
            let mode = try Self.option("mode", args, provider: provider).flatMap { $0 == "default" ? nil : $0 }
            let effort = try Self.option("effort", args, provider: provider).flatMap { $0 == "default" ? nil : $0 }
            do { _ = try ScheduleSpec.parse(spec) } catch { throw ControlError("\(error)") }
            guard !store.schedules.contains(where: { $0.name.lowercased() == name.lowercased() }) else {
                throw ControlError("A schedule named \"\(name)\" already exists")
            }
            let iso = try Self.isolation(args["isolation"]?.stringValue ?? "same")
            var sch = Schedule(name: name, prompt: prompt, projectPath: path, spec: spec, isolation: iso,
                               model: model, mode: mode, effort: effort, catchUp: args["catchUp"]?.boolValue ?? false,
                               provider: provider.stored)
            let rb = try Self.budget(args, usd: "runBudget", minutes: "runBudgetMinutes")
            sch.runBudgetUSD = rb?.usd
            sch.runBudgetMinutes = rb?.minutes
            store.schedules.append(sch)
            return scheduleJSON(sch)
        case "schedule.edit":
            let sch = try resolveSchedule(args)
            guard let i = store.schedules.firstIndex(where: { $0.id == sch.id }) else { return nil }
            var s = sch
            if let n = args["newName"]?.stringValue {
                guard !n.isEmpty else { throw ControlError("Name can't be empty") }
                guard !store.schedules.contains(where: { $0.id != s.id && $0.name.lowercased() == n.lowercased() }) else {
                    throw ControlError("A schedule named \"\(n)\" already exists")
                }
                s.name = n
            }
            if let p = args["prompt"]?.stringValue {
                guard !p.isEmpty else { throw ControlError("Prompt can't be empty") }
                s.prompt = p
            }
            if let project = args["project"]?.stringValue {
                let path = (project as NSString).expandingTildeInPath
                guard Self.isDirectory(path) else { throw ControlError("No such directory: \(project)") }
                s.projectPath = path
            }
            if let iso = args["isolation"]?.stringValue { s.isolation = try Self.isolation(iso) }
            // "default" clears an override.
            func opt(_ k: String) throws -> String?? {
                guard let v = try Self.option(k, args, provider: s.providerID) else { return nil }
                return .some(v == "default" ? nil : v)
            }
            if let v = try opt("model") { s.model = v }
            if let v = try opt("mode") { s.mode = v }
            if let v = try opt("effort") { s.effort = v }
            if let c = args["catchUp"]?.boolValue { s.catchUp = c }
            // Zero clears a cap, so a budget can be taken off with --run-budget 0.
            if let u = try Self.number(args, "runBudget") { s.runBudgetUSD = u > 0 ? u : nil }
            if let m = try Self.number(args, "runBudgetMinutes") { s.runBudgetMinutes = m > 0 ? Int(m) : nil }
            if let spec = args["when"]?.stringValue, spec != s.spec {
                do { _ = try ScheduleSpec.parse(spec) } catch { throw ControlError("\(error)") }
                s.spec = spec
                // A new time counts from now, so editing doesn't replay what was due before.
                s.cursor = Date()
            }
            store.schedules[i] = s
            return scheduleJSON(s)
        case "schedule.runs":
            let sch = try resolveSchedule(args)
            return .array(store.runs(of: sch.id).map {
                ["id": .string($0.id.uuidString), "title": .string($0.title), "state": .string($0.state),
                 "started": .string(Self.iso.string(from: $0.startedAt)), "cost": .double($0.cost), "archived": .bool($0.archived)]
            })
        case "schedule.rm":
            let sch = try resolveSchedule(args)
            store.schedules.removeAll { $0.id == sch.id }
            return ["removed": .string(sch.name)]
        case "schedule.pause", "schedule.resume":
            let sch = try resolveSchedule(args)
            guard let i = store.schedules.firstIndex(where: { $0.id == sch.id }) else { return nil }
            store.schedules[i].enabled = cmd == "schedule.resume"
            // Resuming doesn't replay what was due while it was paused.
            if cmd == "schedule.resume" { store.schedules[i].cursor = Date() }
            return scheduleJSON(store.schedules[i])
        case "schedule.run":
            let sch = try resolveSchedule(args)
            store.lastError = nil
            guard let s = await store.runSchedule(sch.id, force: true) else {
                throw ControlError(store.lastError ?? "Couldn't start \(sch.name)")
            }
            try await waitForTurn(s, after: 0)
            return summary(s)
        default:
            return nil
        }
    }
}
