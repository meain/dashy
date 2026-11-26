import Foundation

/// Managing a live (or archived) agent: unarchive, rename (live or archived), set model/mode/effort, rewind and summarize.
/// `dashy-cli` and the phone (`RemoteSession`) both run these; the phone does its own checks and audit
/// line first and then calls the same command, so there is one code path.
extension ControlHandler {
    func manageCommand(_ cmd: String, _ args: JSONValue) async throws -> JSONValue? {
        switch cmd {
        case "unarchive":
            let r = try resolveArchived(args, activeError: "That agent isn't archived")
            store.unarchive(r.id)
            guard let s = store.agent(r.id) else { throw ControlError("Couldn't bring back \"\(r.title)\"") }
            return summary(s)
        case "rename":
            // A live agent wins; only a reference no live agent matches falls through to the archived ones.
            let live: AgentSession?
            do { live = try resolve(args) } catch let e as ControlError {
                guard e.message.hasPrefix("No agent matches"), (try? resolveArchived(args)) != nil else { throw e }
                live = nil
            }
            guard let t = args["title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else {
                throw ControlError("Missing title")
            }
            let title = String(t.prefix(200))
            if let s = live {
                s.record.title = title
                store.save()
                return summary(s)
            }
            let r = try resolveArchived(args)
            store.renameArchived(r.id, title)
            return ["id": .string(r.id.uuidString), "title": .string(title), "state": "archived"]
        case "set": return try await setOptions(args)
        case "budget":
            let s = try resolve(args)
            if args["clear"]?.boolValue == true {
                s.setBudget(nil)
            } else if args["usd"] != nil || args["minutes"] != nil {
                // Passing one limit leaves the other as it was; zero removes a limit.
                var usd = s.record.budget?.usd
                var minutes = s.record.budget?.minutes
                if let u = try Self.number(args, "usd") { usd = u > 0 ? u : nil }
                if let m = try Self.number(args, "minutes") { minutes = m > 0 ? Int(m) : nil }
                s.setBudget(AgentBudget(usd: usd, minutes: minutes))
            }
            store.save()
            return summary(s)
        case "rewind":
            let s = try resolveLive(args)
            let entry = try rewindTarget(s, args)
            let text: String?
            do { text = try await store.rewind(s, at: entry) } catch { throw Self.controlError(error) }
            var o = summary(s).objectValue ?? [:]
            o["text"] = .string(text ?? "")
            return .object(o)
        case "summarize":
            let s = try resolveLive(args)
            let entry = try summarizeAnchor(s, args)
            do { try await store.summarize(s, from: entry) } catch { throw Self.controlError(error) }
            return summary(s)
        default:
            return nil
        }
    }

    /// A live agent, like `resolve`, but a reference that only matches an archived agent says so and how to
    /// bring it back, instead of "No agent matches".
    func resolveLive(_ args: JSONValue) throws -> AgentSession {
        do { return try resolve(args) } catch let e as ControlError {
            guard e.message.hasPrefix("No agent matches"), let r = try? resolveArchived(args) else { throw e }
            throw ControlError("\"\(r.title)\" is archived. Bring it back first: dashy-cli unarchive \(r.id.uuidString.prefix(8))")
        }
    }

    static func controlError(_ error: Error) -> ControlError {
        if let e = error as? ControlError { return e }
        if let e = error as? ACPError { return ControlError(e.message) }
        return ControlError("\(error)")
    }

    // MARK: Set

    /// `set`: either the phone's form (`option`, a config option id, and `value`, one of its values) or the
    /// CLI's (`model`, `mode`, `effort`, each checked against the shared list first). A planned agent that
    /// hasn't started keeps the values for its start; any other agent is started if needed, since the
    /// values come from its live session.
    func setOptions(_ args: JSONValue) async throws -> JSONValue {
        let s = try resolveLive(args)
        if let id = args["option"]?.stringValue {
            guard let value = args["value"]?.stringValue else { throw ControlError("Missing option or value") }
            let opt = try configOption(s, id: id, value: value)
            await s.setOption(opt, value: value)
            return summary(s)
        }
        let wanted: [(AgentOptions.Kind, String)] = try AgentOptions.Kind.allCases.compactMap { k in
            try Self.option(k.rawValue, args).map { (k, $0) }
        }
        guard !wanted.isEmpty else { throw ControlError("Nothing to set: pass a model, mode or effort") }
        func value(_ k: AgentOptions.Kind) -> String? { wanted.first { $0.0 == k }?.1 }
        if s.record.plannedPrompt != nil, s.status == .notStarted || s.status == .stopped {
            store.updatePlanned(s, model: value(.model), mode: value(.mode), effort: value(.effort))
            return summary(s)
        }
        try await waitUntilReady(s)
        // Every value is checked before any is set, so a bad one changes nothing.
        let changes = try wanted.map { k, v in try configOption(s, kind: k, value: v) }
        let noticesBefore = s.notices.count
        for (opt, v) in changes { await s.setOption(opt, value: v) }
        if s.notices.count > noticesBefore, let e = s.notices.last(where: { $0.hasPrefix("Couldn't change") }) { throw ControlError(e) }
        var o = summary(s).objectValue ?? [:]
        if let effort = s.effortOption?.currentString { o["effort"] = .string(effort) }
        return .object(o)
    }

    /// The phone's lookup: the option by id, and the value must be one it lists.
    func configOption(_ s: AgentSession, id: String, value: String) throws -> SessionConfigOption {
        guard let opt = s.configOptions.first(where: { $0.id == id }), opt.options.contains(where: { $0.value == value }) else {
            throw ControlError("Unknown option")
        }
        return opt
    }

    /// The session's option for a kind and the value to send: an exact value, else the one value whose id or
    /// label contains it (the adapter may list "opus[1m]" or "claude-opus-…").
    func configOption(_ s: AgentSession, kind: AgentOptions.Kind, value: String) throws -> (SessionConfigOption, String) {
        let opt: SessionConfigOption? = switch kind {
        case .model: s.modelOption
        case .mode: s.modeOption
        case .effort: s.effortOption
        }
        guard let opt else { throw ControlError("\(s.title) has no \(kind.rawValue) setting") }
        if let exact = opt.options.first(where: { $0.value == value }) { return (opt, exact.value) }
        let lower = value.lowercased()
        let hits = opt.options.filter { $0.value.lowercased().contains(lower) || $0.name.lowercased().contains(lower) }
        guard hits.count == 1 else {
            throw ControlError("\(s.title) can't use \(kind.rawValue) \"\(value)\" (\(opt.options.map(\.value).joined(separator: ", ")))")
        }
        return (opt, hits[0].value)
    }

    /// Start the agent if it isn't running and wait until its session is up.
    func waitUntilReady(_ s: AgentSession) async throws {
        guard s.status != .ready else { return }
        store.ensureStarted(s)
        let began = Date()
        while s.status != .ready {
            if case .failed(let m) = s.status { throw ControlError("The agent failed to start: \(m)") }
            if Date().timeIntervalSince(began) > 90 { throw ControlError("Timed out waiting for \(s.title) to start") }
            try await Self.awaitChange(limit: Self.changeCap) { _ = s.status }
        }
    }

    // MARK: Rewind and summarize targets

    /// A transcript message by `entry` (its id, or a unique prefix of 6+ characters) among user and agent messages.
    private func message(_ s: AgentSession, _ ref: String) throws -> TranscriptEntry {
        let talk = s.entries.filter { $0.kind == .user || $0.kind == .agent }
        if let e = talk.first(where: { $0.id == ref }) { return e }
        let lower = ref.lowercased()
        let hits = lower.count >= 6 ? talk.filter { $0.id.lowercased().hasPrefix(lower) } : []
        guard hits.count == 1 else {
            throw ControlError(hits.isEmpty ? "No message \"\(ref)\" in \(s.title) (ids are in show --json)" : "\"\(ref)\" matches \(hits.count) messages; use more of the id")
        }
        return hits[0]
    }

    /// Where `rewind` cuts: the message given by `entry`, the user message of `turn`, or else the last user
    /// message (undo the last message; its text comes back).
    func rewindTarget(_ s: AgentSession, _ args: JSONValue) throws -> String {
        if let ref = args["entry"]?.stringValue, !ref.isEmpty { return try message(s, ref).id }
        if let n = args["turn"]?.intValue {
            guard let e = s.entries.first(where: { $0.kind == .user && $0.turn == n }) else { throw ControlError("\(s.title) has no turn \(n)") }
            return e.id
        }
        guard let last = s.entries.last(where: { $0.kind == .user }) else { throw ControlError("\(s.title) has no message to rewind to") }
        return last.id
    }

    /// The agent message `summarize` keeps: the one given by `entry`, or the agent's last reply in `turn`.
    func summarizeAnchor(_ s: AgentSession, _ args: JSONValue) throws -> String {
        if let ref = args["entry"]?.stringValue, !ref.isEmpty {
            let e = try message(s, ref)
            guard e.kind == .agent else { throw ControlError("Summarize starts after an agent message, not a user message") }
            return e.id
        }
        guard let n = args["turn"]?.intValue else { throw ControlError("Missing entry: pass an agent message id or a turn") }
        guard let e = s.entries.last(where: { $0.kind == .agent && $0.turn == n && $0.messageId != nil }) else {
            throw ControlError("\(s.title) has no agent reply in turn \(n)")
        }
        return e.id
    }
}
