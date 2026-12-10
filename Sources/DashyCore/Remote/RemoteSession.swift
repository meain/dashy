import Foundation

/// One phone's connection: authenticates it, runs allowlisted commands and streams thread updates.
@MainActor
final class RemoteSession {
    let channel: RemoteChannel
    unowned let host: RemoteHost
    private(set) var device: RemoteDevice?
    var isAuthed: Bool { device != nil }

    private var openId: UUID?
    private var cache: [String: JSONValue] = [:]
    private var lastTotal = 0
    /// Id of the entry at `lastTotal - 1`: if it changes the transcript was replaced (rewind, resume), not just extended.
    private var lastTailId: String?
    private var lastMeta: JSONValue = .null
    /// What each cached entry was built from, so an unchanged entry isn't re-encoded.
    private var inputs: [String: EntryInput] = [:]
    /// Set when something the open thread's window (entries, tools, subagents) or its meta was built from changes.
    private var entriesFlag: ChangeFlag?
    private var metaFlag: ChangeFlag?
    /// The open thread's widgets, sent as their own `widgets` event so a busy meta doesn't resend them.
    private var widgetsFlag: ChangeFlag?
    private var lastWidgets: JSONValue = .null

    /// The session object the open thread's change tracking is armed on. A rewind, fork or version switch puts a
    /// different object on screen under the same card id, and tracking on the old one would never fire.
    private weak var armedOn: AgentSession?

    /// Arm change tracking on what the stream reads: the window's inputs, the meta and the widgets.
    private func armThread(_ s: AgentSession, total: Int) {
        armedOn = s
        let ef = host.makeFlag(), mf = host.makeFlag()
        _ = ef.take(); _ = mf.take()
        entriesFlag = ef; metaFlag = mf
        inputs = ef.track { Dictionary(windowInputs(s, total: total).map { ($0.entry.id, $0) }, uniquingKeysWith: { $1 }) }
        lastMeta = mf.track { RemoteJSON.meta(s, handler: host.handler) }
        let wf = host.makeFlag()
        _ = wf.take()
        widgetsFlag = wf
        lastWidgets = wf.track { RemoteJSON.widgets(s.record) }
    }

    struct EntryInput: Equatable {
        let i: Int
        let entry: TranscriptEntry
        let tool: ToolCallState?
        let child: String?
        /// A user message the adapter still holds behind the running turn (Edit and Remove apply).
        var queued = false
    }

    private static let window = 60
    private static let maxImages = 4
    private static let maxImageBytes = 10 << 20

    init(channel: RemoteChannel, host: RemoteHost) {
        self.channel = channel
        self.host = host
    }

    static func event(_ name: String, _ data: JSONValue) -> String {
        JSONValue.object(["event": .string(name), "data": data]).compactString
    }

    func run() async {
        // A connection that doesn't authenticate soon is dropped.
        let guardTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            if let self, !self.isAuthed { self.channel.close() }
        }
        defer { guardTask.cancel() }
        for await text in channel.messages { await handle(text) }
        channel.close()
    }

    private func reply(_ id: JSONValue, _ result: Result<JSONValue, Error>) {
        var o: [String: JSONValue] = ["id": id]
        switch result {
        case .success(let v): o["ok"] = true; o["result"] = v
        case .failure(let e): o["ok"] = false; o["error"] = .string((e as? ControlError)?.message ?? "\(e)")
        }
        channel.send(JSONValue.object(o).compactString)
    }

    private func handle(_ text: String) async {
        guard let req = try? JSONValue.parse(Data(text.utf8)), let cmd = req["cmd"]?.stringValue else { return }
        let id = req["id"] ?? .null
        let args = req["args"] ?? [:]
        let wasAuthed = isAuthed
        do {
            let result = try await dispatch(cmd, args)
            reply(id, .success(result))
            if !wasAuthed, isAuthed {
                host.refreshConnected()
                host.sendAgentsTo(self)
            }
        } catch {
            reply(id, .failure(error))
            if !isAuthed { channel.close() }
        }
    }

    private func name(_ s: AgentSession) -> String { s.title }

    /// The permission modes a phone may choose. Anything else (bypassPermissions, …) is a stronger "always allow".
    nonisolated static let phoneModes: Set<String> = ["default", "acceptEdits", "plan", "auto"]

    nonisolated static func checkMode(_ mode: String?, provider: ProviderID = .claude) throws {
        guard let mode, !mode.isEmpty else { return }
        guard modeAllowed(mode, provider: provider) else { throw ControlError("That mode can only be set on the Mac") }
    }

    /// Claude's modes are the four in `phoneModes`; OpenCode's are all but Dashy's allow-all level; another agent's
    /// modes are its own and Dashy can't tell which is the strong one.
    nonisolated static func modeAllowed(_ mode: String, provider: ProviderID) -> Bool {
        switch provider {
        case .claude: return phoneModes.contains(mode)
        case .opencode: return OpenCodeModes.phoneAllows(mode)
        default: return true
        }
    }

    /// `start`'s mode, model and effort, nil meaning "the app's default". For mode only a missing or empty value
    /// means that: "default" is Manual (the id the phone lists and sends), so it is kept. For model and effort
    /// "default" is the app's default too, as in the New Agent sheet.
    nonisolated static func startChoices(_ args: JSONValue) -> (mode: String?, model: String?, effort: String?) {
        func given(_ k: String) -> String? { args[k]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } }
        return (given("mode"), given("model").flatMap { $0 == "default" ? nil : $0 },
                given("effort").flatMap { $0 == "default" ? nil : $0 })
    }

    /// A thread to read: any agent, and also a subagent by its exact id.
    private func threadSession(_ args: JSONValue) throws -> AgentSession {
        if let ref = args["agent"]?.stringValue, let id = UUID(uuidString: ref), let s = findThread(id) { return s }
        return try host.handler.resolve(args)
    }

    /// Subagents are not in the store's list, only under their parent (at any depth).
    private func findThread(_ id: UUID) -> AgentSession? {
        func find(_ list: [AgentSession]) -> AgentSession? {
            for s in list {
                if s.id == id { return s }
                if let c = find(s.children) { return c }
            }
            return nil
        }
        return find(host.store.agents)
    }

    private func dispatch(_ cmd: String, _ args: JSONValue) async throws -> JSONValue {
        switch cmd {
        case "hello":
            guard args["protocol"]?.intValue == 1 else { throw ControlError("Unsupported protocol") }
            guard let token = args["token"]?.stringValue, let d = host.devices.authenticate(token: token) else {
                throw ControlError("Not paired")
            }
            device = d
            channel.maxMessage = 16 << 20
            return ["protocol": 1, "host": .string(host.hostName), "debug": .bool(DashyPaths.isDebugInstance), "device": ["id": .string(d.id), "name": .string(d.name)]]
        case "pair":
            guard let code = args["code"]?.stringValue,
                  let r = host.devices.pair(code: code, name: args["name"]?.stringValue ?? "Phone") else {
                throw ControlError("Wrong or expired code")
            }
            device = r.device
            channel.maxMessage = 16 << 20
            host.clearPairCode()
            host.audit(r.device.name, "paired")
            return ["token": .string(r.token), "deviceId": .string(r.device.id), "host": .string(host.hostName), "debug": .bool(DashyPaths.isDebugInstance)]
        default: break
        }
        // A revoked device can still have messages queued: check it is still paired on every command.
        guard let d = device, host.devices.all.contains(where: { $0.id == d.id }) else {
            device = nil  // handle() closes the socket once the error has been sent
            throw ControlError("Not authenticated")
        }
        let who = d.name

        switch cmd {
        case "ping": return [:]
        case "agents":
            if args["archived"]?.boolValue == true {
                let records = host.store.archived.sorted { ($0.archivedAt ?? $0.lastActivityAt) > ($1.archivedAt ?? $1.lastActivityAt) }
                return ["agents": .array(records.prefix(200).map(RemoteJSON.archivedCard))]
            }
            return ["agents": .array(host.store.agents.filter { !$0.isSubagent }.map { RemoteJSON.card($0, handler: host.handler) })]
        case "schedules":
            return ["schedules": try await host.handler.handle("schedule.ls", [:])]
        case "schedule":
            let name = args["name"]?.stringValue ?? ""
            let action = args["action"]?.stringValue ?? ""
            guard ["pause", "resume", "run"].contains(action) else { throw ControlError("Unknown schedule action") }
            host.audit(who, "schedule \(action) \(name)")
            if action == "run" {
                // Don't hold the phone's request for the whole first turn.
                let sch = try host.handler.resolveSchedule(["name": .string(name)])
                host.store.lastError = nil
                guard await host.store.runSchedule(sch.id, force: true) != nil else {
                    throw ControlError(host.store.lastError ?? "Couldn't start \(sch.name)")
                }
                return [:]
            }
            return try await host.handler.handle("schedule.\(action)", ["name": .string(name)])
        case "files":
            let s = try threadSession(args)
            return ["files": .array(s.changedFiles.map {
                ["path": .string($0.path), "added": .int($0.added), "removed": .int($0.removed), "isNew": .bool($0.isNew)]
            })]
        case "diff":
            let s = try threadSession(args)
            guard let path = args["path"]?.stringValue else { throw ControlError("Missing path") }
            return RemoteJSON.fileDiff(s, path: path)
        case "stop-process":
            let s = try host.handler.resolve(args)
            guard let pid = args["id"]?.stringValue, let p = s.backgroundProcesses.first(where: { $0.id == pid }) else {
                throw ControlError("No such background process")
            }
            host.audit(who, "stop process \(p.title) in \(name(s))")
            s.stopProcess(p)
            return [:]
        case "wakeup-cancel":
            let s = try host.handler.resolve(args)
            guard let wid = args["id"]?.stringValue, let w = s.wakeups.first(where: { $0.id == wid }), w.isPending, w.cancellable else {
                throw ControlError("This one can't be cancelled")
            }
            host.audit(who, "cancel wakeup \(w.title) in \(name(s))")
            s.cancelWakeup(w)
            return [:]
        case "set":
            let s = try host.handler.resolve(args)
            guard let option = args["option"]?.stringValue, let value = args["value"]?.stringValue else { throw ControlError("Missing option or value") }
            let opt = try host.handler.configOption(s, id: option, value: value)
            if opt.category == "mode" || opt.id == "mode" { try Self.checkMode(value, provider: s.record.providerID) }
            host.audit(who, "set \(option)=\(value) on \(name(s))")
            // The same command `dashy-cli set` runs.
            _ = try await host.handler.handle("set", ["agent": .string(s.id.uuidString), "option": .string(option), "value": .string(value)])
            return ["agent": RemoteJSON.card(s, handler: host.handler)]
        case "quick-replies":
            return ["replies": .array(host.store.settings.quickReplyChips.map {
                ["id": .string($0.id), "label": .string($0.label), "prompt": .string($0.prompt),
                 "when": .string($0.shownWhen)]
            })]
        case "open":
            let s = try threadSession(args)
            let limit = min(max(args["limit"]?.intValue ?? 80, 1), 400)
            let total = s.entries.count
            let from = max(0, total - limit)
            openId = s.id
            let list = RemoteJSON.entries(s, from: from, to: total)
            cache = Dictionary(list.suffix(Self.window).compactMap { e in e["id"]?.stringValue.map { ($0, e) } },
                               uniquingKeysWith: { _, new in new })
            lastTotal = total
            lastTailId = s.entries.last?.id
            armThread(s, total: total)
            return ["agent": RemoteJSON.card(s, handler: host.handler), "entries": .array(list), "total": .int(total),
                    "hasMore": .bool(from > 0), "meta": lastMeta, "widgets": lastWidgets]
        case "history":
            let s = try threadSession(args)
            let before = min(args["before"]?.intValue ?? s.entries.count, s.entries.count)
            let limit = min(max(args["limit"]?.intValue ?? 80, 1), 400)
            let from = max(0, before - limit)
            return ["entries": .array(RemoteJSON.entries(s, from: from, to: before)), "hasMore": .bool(from > 0)]
        case "close":
            openId = nil
            cache = [:]
            inputs = [:]
            entriesFlag = nil; metaFlag = nil; widgetsFlag = nil
            lastWidgets = .null
            return [:]
        case "widgets":
            let s = try threadSession(args)
            return ["widgets": RemoteJSON.widgets(s.record)]
        case "widget.check":
            let s = try host.handler.resolve(args)
            return try checkWidget(s, args, who: who)
        case "quickask":
            host.audit(who, "quick ask: \((args["text"]?.stringValue ?? "").prefix(120))")
            return try host.quickAsks.ask(args, device: d.id, session: self)
        case "quickask.read":
            return RemoteQuickAsks.json(try host.quickAsks.job(args, device: d.id))
        case "quickask.agent":
            let j = try host.quickAsks.job(args, device: d.id)
            host.audit(who, "quick ask to agent: \(j.question.prefix(120))")
            return try host.quickAsks.makeAgent(j)
        case "quickask.cancel":
            host.quickAsks.cancel(try host.quickAsks.job(args, device: d.id))
            return [:]
        case "send":
            let s = try host.handler.resolve(args)
            var text = args["text"]?.stringValue ?? ""
            text += try saveImages(args["images"], leading: text.isEmpty)
            guard !text.isEmpty else { throw ControlError("Missing text") }
            host.audit(who, "send to \(name(s)): \(text.prefix(120))")
            if args["afterFree"]?.boolValue == true {
                host.store.sendWhenFree(blocks: [.text(text)], display: text, to: s)
            } else {
                host.store.send(text, to: s, interrupt: args["interrupt"]?.boolValue ?? false)
            }
            return ["agent": RemoteJSON.card(s, handler: host.handler)]
        case "queue.release":
            let s = try host.handler.resolve(args)
            host.audit(who, "send queued message now on \(name(s))")
            host.store.releaseQueued(s)
            return ["agent": RemoteJSON.card(s, handler: host.handler)]
        case "queue.cancel":
            let s = try host.handler.resolve(args)
            host.audit(who, "cancel queued message on \(name(s))")
            let text = host.store.cancelQueued(s)
            return ["text": text.map { .string($0) } ?? .null, "agent": RemoteJSON.card(s, handler: host.handler)]
        case "resume":
            let s = try host.handler.resolve(args)
            host.audit(who, "resume \(name(s))")
            host.store.ensureStarted(s)
            return ["agent": RemoteJSON.card(s, handler: host.handler)]
        case "stop":
            let s = try host.handler.resolve(args)
            host.audit(who, "stop \(name(s))")
            s.cancel()
            return ["agent": RemoteJSON.card(s, handler: host.handler)]
        case "approve", "deny":
            let s = try host.handler.resolve(args)
            var a: [String: JSONValue] = ["agent": .string(s.id.uuidString)]
            // The request this answers: the one asked for, else the first, the same choice ControlHandler makes.
            // A request id that no longer exists must fail: falling back to "the first one" would answer a
            // request the user never saw (a stale card, a double tap).
            let pending: PendingRequest
            if let wanted = args["request"]?.stringValue, !wanted.isEmpty {
                guard wanted.count >= 8, let found = s.allPending.first(where: { $0.1.id.hasPrefix(wanted) }) else { throw ControlError("That request is gone") }
                pending = found.1
            } else if let first = s.allPending.first {
                pending = first.1
            } else {
                throw ControlError("\(name(s)) has nothing pending")
            }
            a["request"] = .string(pending.id)
            if cmd == "approve" {
                guard case .permission(let r) = pending.kind else { throw ControlError("That isn't a permission. Reply with a message instead.") }
                // Never "always allow" from the phone, and no silent fallback to it either.
                let chosen: PermissionOption?
                if let opt = args["option"]?.stringValue { chosen = r.options.first { $0.optionId == opt } } else { chosen = r.options.first { $0.kind == .allowOnce } }
                guard let chosen, chosen.kind != .allowAlways, chosen.isAllow else { throw ControlError("That option isn't available from the phone") }
                a["option"] = .string(chosen.optionId)
                host.audit(who, "approve \(name(s)): \(pending.summary)")
            } else {
                host.audit(who, "deny \(name(s)): \(pending.summary)")
            }
            _ = try await host.handler.handle(cmd, .object(a))
            return ["agent": RemoteJSON.card(s, handler: host.handler)]
        case "projects":
            return ["projects": .array(host.projectPaths().prefix(80).map {
                ["path": .string($0), "name": .string(($0 as NSString).lastPathComponent)]
            })]
        case "options":
            let st = host.store.settings
            // The shared lists (`AgentOptions`) of the asked provider (the default one when not named). Claude's modes
            // are only the ones a phone may pick; another provider's modes are its own.
            let pid = try ControlHandler.provider(args, st) ?? st.defaultProviderID
            let opts = AgentOptions.shared
            func pairs(_ l: [AgentOption]) -> JSONValue { .array(l.map { ["value": .string($0.value), "name": .string($0.name)] }) }
            let d = st.defaults(for: pid)
            var out: [String: JSONValue] = [
                "provider": .string(pid.rawValue),
                // Only listed once there is more than one agent on, so the phone shows nothing new until then.
                "providers": st.hasMultipleProviders ? .array(st.enabledProviders.map { ["id": .string($0.id.rawValue), "name": .string($0.name)] }) : .array([]),
                "modes": pairs(opts.list(.mode, for: pid).filter { Self.modeAllowed($0.value, provider: pid) }),
                "models": pairs(opts.list(.model, for: pid)),
                "efforts": pairs(opts.list(.effort, for: pid)),
                "isolations": .array(Isolation.allCases.map { ["value": .string($0.rawValue), "name": .string($0.label)] }),
                "defaults": ["mode": .string(d.mode ?? (pid == .claude ? "acceptEdits" : "")), "model": .string(d.model ?? "default"),
                             "effort": .string(d.effort ?? "default"),
                             "isolation": .string(st.defaultIsolation ?? Isolation.sameDirectory.rawValue)],
            ]
            // The models starred on the Mac and the last picked, for a long list's search page.
            out["starred"] = .array(st.starredModels(for: pid).map { .string($0) })
            out["recent"] = .array(st.recentModels(for: pid).map { .string($0) })
            if pid != .claude { out["hasModes"] = .bool(opts.has(.mode, for: pid)); out["hasEfforts"] = .bool(opts.has(.effort, for: pid)) }
            return .object(out)
        case "model.star":
            // Star or unstar a model of one agent; the Mac's own picker shows the same stars.
            guard let model = args["model"]?.stringValue, !model.isEmpty else { throw ControlError("Missing model") }
            let st = host.store.settings
            let pid = try ControlHandler.provider(args, st) ?? st.defaultProviderID
            let on = args["on"]?.boolValue ?? !st.starredModels(for: pid).contains(model)
            if on != st.starredModels(for: pid).contains(model) { host.store.settings.toggleStar(model, for: pid) }
            return ["starred": .array(host.store.settings.starredModels(for: pid).map { .string($0) })]
        case "past-chats":
            guard let project = args["project"]?.stringValue, host.projectPaths().contains(project) else { throw ControlError("Pick a project from the list") }
            let pid = try ControlHandler.provider(args, host.store.settings) ?? host.store.settings.defaultProviderID
            let list = try await host.store.listSessions(cwd: project, provider: pid)
            return ["chats": .array(list.prefix(60).map {
                ["sessionId": .string($0.sessionId), "title": .string($0.title ?? "Untitled"), "updated": .string($0.updatedAt ?? "")]
            })]
        case "start":
            guard let project = args["project"]?.stringValue, host.projectPaths().contains(project) else {
                throw ControlError("Pick a project from the list")
            }
            guard let prompt = args["prompt"]?.stringValue, !prompt.isEmpty || args["resume"]?.stringValue != nil else { throw ControlError("Missing prompt") }
            let st = host.store.settings
            let iso = args["isolation"]?.stringValue.flatMap(Isolation.init(rawValue:))
                ?? st.defaultIsolation.flatMap(Isolation.init(rawValue:)) ?? .sameDirectory
            let plan = args["plan"]?.boolValue ?? false
            // `afterFree`: made as a planned agent and started once no other agent in its repo is busy.
            let afterFree = args["afterFree"]?.boolValue ?? false
            let pid = try ControlHandler.provider(args, st)
            // A phone may not pick a provider's strongest modes.
            try Self.checkMode(args["mode"]?.stringValue, provider: pid ?? st.defaultProviderID)
            let picked = Self.startChoices(args)
            host.audit(who, "start in \(project): \(prompt.prefix(120))")
            if let m = picked.model { host.store.settings.noteRecentModel(m, for: pid ?? st.defaultProviderID) }
            var req = NewAgentRequest(prompt: prompt, projectPath: project, isolation: iso, mode: plan ? "plan" : picked.mode,
                                      model: picked.model, effort: picked.effort, resumeSessionId: args["resume"]?.stringValue,
                                      title: args["title"]?.stringValue, planOnly: (args["planOnly"]?.boolValue ?? false) || afterFree,
                                      provider: pid?.rawValue)
            if plan, req.planOnly { req.mode = nil }
            let created = await host.store.create(req, keepSelection: true)
            guard let s = created else { throw ControlError(host.store.lastError ?? "Couldn't start the agent") }
            if afterFree { host.store.startWhenFree(s) }
            return ["agent": RemoteJSON.card(s, handler: host.handler)]
        case "archive":
            let s = try host.handler.resolve(args)
            host.audit(who, "archive \(name(s))")
            await host.store.archive(s, removeWorkspace: false)
            return [:]
        case "bookmark":
            guard let s = try? host.handler.resolve(args) else {
                // An archived agent: the handler knows how to find it.
                _ = try await host.handler.handle("bookmark", args)
                return [:]
            }
            host.store.setBookmarked(s.id, args["on"]?.boolValue ?? true)
            return ["agent": RemoteJSON.card(s, handler: host.handler)]
        case "fork":
            let s = try host.handler.resolve(args)
            host.audit(who, "fork \(name(s))")
            var fa: [String: JSONValue] = ["agent": .string(s.id.uuidString)]
            if let e = args["entry"]?.stringValue, !e.isEmpty { fa["entry"] = .string(e) }
            let r = try await host.handler.handle("fork", .object(fa))
            guard let idStr = r["id"]?.stringValue, let f = try? host.handler.resolve(["agent": .string(idStr)]) else { return [:] }
            return ["agent": RemoteJSON.card(f, handler: host.handler)]
        // Review: repositories, commits, files, diffs, comments, marks.
        case "review.repos": return await host.review.repos(try host.handler.resolve(args))
        case "review.commit": return try await host.review.commitFiles(try host.handler.resolve(args), args)
        case "review.diff": return try await host.review.diff(try host.handler.resolve(args), args)
        case "review.mark": return try await host.review.mark(try host.handler.resolve(args), args)
        case "review.comments": return host.review.comments(try host.handler.resolve(args))
        case "review.comment":
            let s = try host.handler.resolve(args)
            host.audit(who, "review comment on \(name(s)): \(args["path"]?.stringValue ?? "")")
            return try await host.review.addComment(s, args)
        case "review.comment.edit": return try host.review.editComment(args)
        case "review.comment.delete": try host.review.deleteComment(args); return [:]
        case "review.send":
            let s = try host.handler.resolve(args)
            host.audit(who, "send review to \(name(s))")
            return try host.review.send(s, args)
        // Repo browser and editor.
        case "fs.list": return try await host.review.list(try host.handler.resolve(args), args)
        case "fs.read": return try await host.review.read(try host.handler.resolve(args), args)
        case "fs.search": return try await host.review.search(try host.handler.resolve(args), args)
        case "fs.image": return try host.review.image(args)
        case "fs.file": return try host.review.file(args)
        case "fs.asset": return try host.review.asset(args)
        case "fs.resolve": return await host.review.resolve(try host.handler.resolve(args), args)
        case "fs.write":
            let s = try host.handler.resolve(args)
            host.audit(who, "edit \(args["path"]?.stringValue ?? "") in \(name(s))")
            return try await host.review.write(s, args)
        // Managing agents.
        case "rename":
            let s = try host.handler.resolve(args)
            guard let t = args["title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { throw ControlError("Missing title") }
            host.audit(who, "rename \(name(s)) to \(t)")
            _ = try await host.handler.handle("rename", ["agent": .string(s.id.uuidString), "title": .string(t)])
            return ["agent": RemoteJSON.card(s, handler: host.handler)]
        case "tag":
            let s = try host.handler.resolve(args)
            host.store.setTag(s.id, args["tag"]?.stringValue)
            return ["agent": RemoteJSON.card(s, handler: host.handler)]
        case "begin":
            let s = try host.handler.resolve(args)
            try Self.checkMode(args["mode"]?.stringValue, provider: s.record.providerID)
            host.audit(who, "begin planned \(name(s))")
            _ = try await host.handler.handle("begin", ["agent": .string(s.id.uuidString), "mode": args["mode"] ?? .null])
            return ["agent": RemoteJSON.card(s, handler: host.handler)]
        case "unarchive":
            guard let id = args["id"]?.stringValue.flatMap(UUID.init(uuidString:)), host.store.archived.contains(where: { $0.id == id }) else {
                throw ControlError("No such archived agent")
            }
            host.audit(who, "unarchive \(id.uuidString.prefix(8))")
            _ = try await host.handler.handle("unarchive", ["agent": .string(id.uuidString)])
            return [:]
        case "delete":
            guard let id = args["id"]?.stringValue, UUID(uuidString: id) != nil else { throw ControlError("Missing id") }
            host.audit(who, "delete archived \(id.prefix(8))")
            _ = try await host.handler.handle("delete", ["agent": .string(id)])
            return [:]
        case "rewind":
            let s = try host.handler.resolve(args)
            guard let entry = args["entry"]?.stringValue, !entry.isEmpty else { throw ControlError("Missing entry") }
            host.audit(who, "rewind \(name(s))")
            var ra: [String: JSONValue] = ["agent": .string(s.id.uuidString), "entry": .string(entry)]
            if args["kind"]?.stringValue == "fork" { ra["kind"] = "fork" }  // a new version here that keeps this one running
            let r = try await host.handler.handle("rewind", .object(ra))
            return ["text": r["text"] ?? ""]
        case "versions":
            let s = try host.handler.resolve(args)
            return try await host.handler.handle("versions", ["agent": .string(s.id.uuidString)])
        case "switch":
            let s = try host.handler.resolve(args)
            guard let v = args["version"]?.stringValue, !v.isEmpty else { throw ControlError("Missing version") }
            host.audit(who, "switch version \(name(s))")
            return try await host.handler.handle("switch", ["agent": .string(s.id.uuidString), "version": .string(v)])
        case "branch":
            let s = try host.handler.resolve(args)
            host.audit(who, "branch \(name(s))")
            return try await host.handler.handle("branch", ["agent": .string(s.id.uuidString)])
        case "queue.edit", "queue.remove":
            // Edit takes the message back for the composer, Remove drops it; both cancel the running turn (as on the Mac).
            let s = try host.handler.resolve(args)
            guard let entry = args["entry"]?.stringValue, !entry.isEmpty else { throw ControlError("Missing entry") }
            host.audit(who, "\(cmd) \(name(s))")
            let r = try await host.handler.handle("unqueue", ["agent": .string(s.id.uuidString), "entry": .string(entry)])
            return cmd == "queue.edit" ? ["text": r["text"] ?? ""] : [:]
        case "snooze", "unsnooze":
            let s = try host.handler.resolve(args)
            host.audit(who, "\(cmd) \(name(s))")
            _ = try await host.handler.handle(cmd, ["agent": .string(s.id.uuidString), "until": args["until"] ?? .null])
            return ["agent": RemoteJSON.card(s, handler: host.handler)]
        case "shell.status":
            return ["enabled": .bool(host.devices.all.first { $0.id == d.id }?.shellEnabled == true)]
        case "shell":
            let s = try host.handler.resolve(args)
            return try host.shell(s, args, device: d)
        case "btw", "btw.get", "btw.list":
            let s = try host.handler.resolve(args)
            if cmd == "btw" { host.audit(who, "btw \(name(s))") }
            return try host.btw(cmd, s, args)
        case "context.breakdown":
            // Reads the files the agent read to size them, so only when the sheet opens.
            let s = try host.handler.resolve(args)
            return RemoteJSON.contextBreakdown(s)
        case "compact":
            // Starts the compaction and answers at once (it can take minutes); the card's chip says "compacting…"
            // and the Mac's chat shows the row. A failure lands in the Mac's error banner as for its own button.
            let s = try host.handler.resolve(args)
            guard s.canCompactNow || s.status == .notStarted || s.status == .stopped else { throw ControlError("Can't compact right now") }
            host.audit(who, "compact \(name(s))")
            let store = host.handler.store
            Task { @MainActor in
                do { try await store.compact(s) } catch {
                    store.lastError = "Couldn't compact: \((error as? ACPError)?.message ?? "\(error)")"
                }
            }
            return ["agent": RemoteJSON.card(s, handler: host.handler)]
        case "compact.undo", "compact.redo":
            let s = try host.handler.resolve(args)
            host.audit(who, "\(cmd) \(name(s))")
            var ca: [String: JSONValue] = ["agent": .string(s.id.uuidString), "action": .string(cmd == "compact.undo" ? "undo" : "redo")]
            if let id = args["id"]?.stringValue { ca["id"] = .string(id) }
            _ = try await host.handler.handle("compact", .object(ca))
            return ["agent": RemoteJSON.card(host.handler.store.agent(s.id) ?? s, handler: host.handler)]
        case "pin", "unread":
            let s = try host.handler.resolve(args)
            let on = args["on"]?.boolValue ?? true
            _ = try await host.handler.handle(cmd, ["agent": .string(s.id.uuidString), "on": .bool(on)])
            return ["agent": RemoteJSON.card(s, handler: host.handler)]
        case "export":
            let s = try host.handler.resolve(args)
            host.audit(who, "export \(name(s))")
            var a = args.objectValue ?? [:]
            a["agent"] = .string(s.id.uuidString)
            return try await host.handler.handle("export", .object(a))
        case "retry", "continue":
            let s = try host.handler.resolve(args)
            host.audit(who, "\(cmd) \(name(s))")
            _ = try await host.handler.handle(cmd, ["agent": .string(s.id.uuidString)])
            return ["agent": RemoteJSON.card(s, handler: host.handler)]
        case "summarize":
            let s = try host.handler.resolve(args)
            guard let entry = args["entry"]?.stringValue, !entry.isEmpty else { throw ControlError("Missing entry") }
            host.audit(who, "summarize \(name(s)) from here")
            _ = try await host.handler.handle("summarize", ["agent": .string(s.id.uuidString), "entry": .string(entry)])
            return [:]
        case "schedule.add", "schedule.edit", "schedule.rm", "schedule.runs":
            // The project must come from the list, or be the one the schedule already has (older schedules may
            // point somewhere the list no longer shows).
            if let p = args["project"]?.stringValue, !host.projectPaths().contains(p) {
                let same = cmd == "schedule.edit" && (try? host.handler.resolveSchedule(args))?.projectPath == p
                if !same { throw ControlError("Pick a project from the list") }
            }
            let schedProvider = (try? ControlHandler.provider(args, host.store.settings))
                ?? (cmd == "schedule.edit" ? (try? host.handler.resolveSchedule(args)).map { ProviderID.resolve($0.provider) } : nil)
                ?? host.store.settings.defaultProviderID
            try Self.checkMode(args["mode"]?.stringValue, provider: schedProvider)
            let what = ["project", "when", "mode", "isolation"].compactMap { k in args[k]?.stringValue.map { "\(k)=\($0)" } }.joined(separator: " ")
            host.audit(who, "\(cmd) \(args["name"]?.stringValue ?? "") \(what) prompt: \(args["prompt"]?.stringValue?.prefix(80) ?? "")")
            return try await host.handler.handle(cmd, args)
        case "board":
            // Only the filters are forwarded: an `agent` argument would scope the list to one source.
            var a: JSONValue = ["limit": .int(args["limit"]?.intValue ?? 50)]
            if let s = args["status"]?.stringValue { a = a.setting("status", .string(s)) }
            return ["board": try await host.handler.handle("board.ls", a), "unread": .int(host.store.unreadBoardCount)]
        case "board.read":
            return try await host.handler.handle(cmd, ["id": args["id"] ?? .null])
        case "board.reply":
            // The same wake path as the Mac's reply box; it never waits for the agent.
            host.audit(who, "board reply on \(args["id"]?.stringValue ?? ""): \((args["text"]?.stringValue ?? "").prefix(120))")
            return try await host.handler.handle("board.say", ["id": args["id"] ?? .null, "text": args["text"] ?? .null])
        case "board.mark":
            host.audit(who, "board mark \(args["id"]?.stringValue ?? "") done=\(args["done"]?.boolValue.map(String.init) ?? "-") unread=\(args["unread"]?.boolValue.map(String.init) ?? "-")")
            return try await host.handler.handle(cmd, ["id": args["id"] ?? .null, "done": args["done"] ?? .null, "unread": args["unread"] ?? .null])
        case "notes":
            return ["notes": try await host.handler.handle("note.ls", args)]
        case "note.read":
            return try await host.handler.handle(cmd, args)
        case "note.add", "note.edit", "note.rm", "note.pin", "note.archive":
            host.audit(who, "\(cmd) \(args["id"]?.stringValue ?? "")")
            return try await host.handler.handle(cmd, args)
        default:
            throw ControlError("Unknown command \"\(cmd)\"")
        }
    }

    /// `widget.check {agent, widget, block, index, on}`: tick or untick a checklist row (`index` is the item) or a
    /// "- [ ]" line of a markdown block (`index` is the line in its text), through the Mac's own toggles. `block` is
    /// the block's index or id. A checklist with `notify` tells the agent, in the Mac's words.
    private func checkWidget(_ s: AgentSession, _ args: JSONValue, who: String) throws -> JSONValue {
        guard let wid = args["widget"]?.stringValue, let w = s.record.liveWidgets.first(where: { $0.id == wid }) else { throw ControlError("No such widget") }
        let bi: Int? = args["block"]?.intValue ?? args["block"]?.stringValue.flatMap { b in w.blocks.firstIndex { $0.id == b } }
        guard let bi, w.blocks.indices.contains(bi), let n = args["index"]?.intValue, let on = args["on"]?.boolValue else {
            throw ControlError("Missing block, index or on")
        }
        let b = w.blocks[bi]
        switch b.type {
        case "checklist":
            guard let items = b.items, items.indices.contains(n) else { throw ControlError("No such row") }
            if (items[n].done == true) != on, let r = host.store.toggleWidgetItem(s, widget: wid, block: bi, item: n), r.notify {
                host.audit(who, "widget tick in \(name(s)): \(r.text.prefix(80))")
                host.store.send("\(r.done ? "Ticked" : "Unticked") “\(r.text)” in widget “\(w.title ?? wid)”", to: s)
            }
        case "markdown":
            let line = WidgetMarkdown.segments(b.text ?? "").first { if case .check(let l, _, _) = $0 { return l == n }; return false }
            guard case .check(_, let done, _) = line else { throw ControlError("No checkbox on that line") }
            if done != on { host.store.toggleWidgetLine(s, widget: wid, block: bi, line: n) }
        default:
            throw ControlError("That block has nothing to tick")
        }
        return ["widgets": RemoteJSON.widgets(s.record)]
    }

    /// The last path component of an uploaded file name with anything odd replaced, or nil if nothing usable is left.
    static func safeFileName(_ name: String) -> String? {
        let base = (name as NSString).lastPathComponent
        let cleaned = String(base.unicodeScalars.map { $0.properties.isAlphabetic || ("0"..."9").contains($0) || ".-_ ".unicodeScalars.contains($0) ? Character($0) : "_" })
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return cleaned.isEmpty ? nil : String(cleaned.suffix(80))
    }

    /// Phone photos and files go into a Dashy-owned folder and reach the agent as "Attached file" lines.
    private func saveImages(_ value: JSONValue?, leading: Bool) throws -> String {
        guard let list = value?.arrayValue, !list.isEmpty else { return "" }
        guard list.count <= Self.maxImages else { throw ControlError("At most \(Self.maxImages) images") }
        // In /tmp so a restart clears them; an untrusted folder there fails the send (`RemoteUploads`).
        let dir = try RemoteUploads.prepare()
        var out = ""
        for item in list {
            guard let b64 = item["data"]?.stringValue, let data = Data(base64Encoded: b64) else { throw ControlError("Bad image data") }
            guard data.count <= Self.maxImageBytes else { throw ControlError("Attachment over 10 MB") }
            let mime = item["mime"]?.stringValue ?? "image/jpeg"
            let ext = mime.contains("png") ? "png" : (mime.contains("webp") ? "webp" : "jpg")
            let id = UUID().uuidString.prefix(8)
            let url: URL
            if let name = item["name"]?.stringValue, let safe = Self.safeFileName(name) {
                // A picked file keeps its own name so the agent can tell what it is.
                url = dir.appendingPathComponent("\(id)-\(safe)")
            } else {
                url = dir.appendingPathComponent("\(id).\(ext)")
            }
            try RemoteUploads.write(data, to: url)
            out += (out.isEmpty && leading ? "" : "\n\n") + "Attached file: \(url.path)"
        }
        return out
    }

    // MARK: Thread stream

    /// The inputs of the last `window` entries: what `RemoteJSON.entry` would encode them from.
    private func windowInputs(_ s: AgentSession, total: Int) -> [EntryInput] {
        let all = s.entries
        let hi = min(total, all.count)
        let lo = max(0, hi - Self.window)
        guard lo < hi else { return [] }
        let queued = s.queuedEntryIds
        return (lo..<hi).map { i in
            let e = all[i]
            guard let cid = e.toolCallId, let t = s.tools[cid] else { return EntryInput(i: i, entry: e, tool: nil, child: nil, queued: queued.contains(e.id)) }
            return EntryInput(i: i, entry: e, tool: t, child: RemoteJSON.subagent(for: t, callId: cid, in: s))
        }
    }

    /// Send the open thread's changes. Does nothing unless something it reads changed (or `full`, the resync
    /// backstop), and re-encodes only the window entries whose inputs changed. What is sent is the same as
    /// re-encoding the whole window and diffing it against what the phone already has.
    func publishThread(full: Bool = false) {
        guard let id = openId, let s = findThread(id), entriesFlag != nil, metaFlag != nil else { return }
        // Another session of the card came on screen: send its transcript whole and watch it instead.
        if armedOn !== s {
            let total = s.entries.count
            armThread(s, total: total)
            cache = Dictionary(RemoteJSON.entries(s, from: max(0, total - Self.window), to: total).compactMap { e in e["id"]?.stringValue.map { ($0, e) } },
                               uniquingKeysWith: { _, new in new })
            lastTotal = total
            lastTailId = s.entries.last?.id
            host.stats.threadFrames += 1
            channel.send(Self.event("thread", ["agent": .string(s.id.uuidString), "entries": .array(RemoteJSON.entries(s, from: max(0, total - 80), to: total)),
                                              "total": .int(total), "reset": .bool(true), "meta": lastMeta]))
            channel.send(Self.event("widgets", ["agent": .string(s.id.uuidString), "widgets": lastWidgets]))
            return
        }
        guard let ef = entriesFlag, let mf = metaFlag else { return }
        if let wf = widgetsFlag {
            let dirty = wf.take()
            if dirty || full {
                let w = dirty ? wf.track { RemoteJSON.widgets(s.record) } : RemoteJSON.widgets(s.record)
                if w != lastWidgets {
                    lastWidgets = w
                    channel.send(Self.event("widgets", ["agent": .string(s.id.uuidString), "widgets": w]))
                }
            }
        }
        let entriesDirty = ef.take(), metaDirty = mf.take()
        guard entriesDirty || metaDirty || full else { return }
        host.stats.threadBuilds += 1
        var total = lastTotal
        var tailId = lastTailId
        var upserts: [JSONValue] = []
        var reset = false
        var newInputs: [String: EntryInput] = [:]
        if entriesDirty || full {
            let scan = { [self] in
                let all = s.entries
                total = all.count
                tailId = all.last?.id
                let replaced = lastTotal > 0 && total >= lastTotal && all[lastTotal - 1].id != lastTailId
                let window = windowInputs(s, total: total)
                if total < lastTotal || replaced {
                    reset = true
                    upserts = RemoteJSON.entries(s, from: max(0, total - 80), to: total)
                    cache = [:]
                    inputs = [:]
                    for w in window { newInputs[w.entry.id] = w }
                } else {
                    for w in window where inputs[w.entry.id] != w {
                        newInputs[w.entry.id] = w
                        let e = RemoteJSON.entry(w.i, w.entry, tool: w.tool, child: w.child, queued: w.queued)
                        if cache[w.entry.id] != e { upserts.append(e) }
                    }
                }
            }
            // Re-arm tracking only when the last registration has fired; a resync builds untracked.
            if entriesDirty { ef.track(scan) } else { scan() }
        }
        var meta = lastMeta
        if metaDirty { meta = mf.track { RemoteJSON.meta(s, handler: host.handler) } } else if full { meta = RemoteJSON.meta(s, handler: host.handler) }
        let metaChanged = meta != lastMeta
        for (k, v) in newInputs { inputs[k] = v }
        guard reset || !upserts.isEmpty || metaChanged || total != lastTotal else { return }
        for e in upserts { if let eid = e["id"]?.stringValue { cache[eid] = e } }
        if cache.count > Self.window * 3 { cache = cache.filter { _, v in (v["i"]?.intValue ?? 0) >= total - Self.window } }
        if inputs.count > Self.window * 3 { inputs = inputs.filter { _, v in v.i >= total - Self.window } }
        lastTotal = total
        lastTailId = tailId
        lastMeta = meta
        host.stats.threadFrames += 1
        var data: [String: JSONValue] = ["agent": .string(s.id.uuidString), "entries": .array(upserts), "total": .int(total), "reset": .bool(reset)]
        if metaChanged || reset { data["meta"] = meta }
        channel.send(Self.event("thread", .object(data)))
    }
}
