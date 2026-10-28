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
    private var lastMeta: JSONValue = .null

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

    /// A thread to read: any agent, and also a subagent by its exact id.
    private func threadSession(_ args: JSONValue) throws -> AgentSession {
        if let ref = args["agent"]?.stringValue, let id = UUID(uuidString: ref), let s = host.store.agents.first(where: { $0.id == id }) {
            return s
        }
        return try host.handler.resolve(args)
    }

    private func dispatch(_ cmd: String, _ args: JSONValue) async throws -> JSONValue {
        switch cmd {
        case "hello":
            guard args["protocol"]?.intValue == 1 else { throw ControlError("Unsupported protocol") }
            guard let token = args["token"]?.stringValue, let d = host.devices.authenticate(token: token) else {
                throw ControlError("Not paired")
            }
            device = d
            return ["protocol": 1, "host": .string(host.hostName), "device": ["id": .string(d.id), "name": .string(d.name)]]
        case "pair":
            guard let code = args["code"]?.stringValue,
                  let r = host.devices.pair(code: code, name: args["name"]?.stringValue ?? "Phone") else {
                throw ControlError("Wrong or expired code")
            }
            device = r.device
            host.clearPairCode()
            host.audit(r.device.name, "paired")
            return ["token": .string(r.token), "deviceId": .string(r.device.id), "host": .string(host.hostName)]
        default: break
        }
        guard let who = device?.name else { throw ControlError("Not authenticated") }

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
            let s = try host.handler.resolve(args)
            return ["files": .array(s.changedFiles.map {
                ["path": .string($0.path), "added": .int($0.added), "removed": .int($0.removed), "isNew": .bool($0.isNew)]
            })]
        case "diff":
            let s = try host.handler.resolve(args)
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
        case "set":
            let s = try host.handler.resolve(args)
            guard let option = args["option"]?.stringValue, let value = args["value"]?.stringValue else { throw ControlError("Missing option or value") }
            guard let opt = s.configOptions.first(where: { $0.id == option }), opt.options.contains(where: { $0.value == value }) else {
                throw ControlError("Unknown option")
            }
            host.audit(who, "set \(option)=\(value) on \(name(s))")
            await s.setOption(opt, value: value)
            return ["agent": RemoteJSON.card(s, handler: host.handler)]
        case "quick-replies":
            return ["replies": .array(ChipPrompt.allCases.map {
                ["id": .string($0.rawValue), "label": .string($0.label), "prompt": .string(host.store.settings.prompt($0)),
                 "when": .string($0.shownWhen)]
            })]
        case "open":
            let s = try threadSession(args)
            let limit = min(max(args["limit"]?.intValue ?? 80, 1), 400)
            let total = s.entries.count
            let from = max(0, total - limit)
            openId = s.id
            let list = RemoteJSON.entries(s, from: from, to: total)
            cache = Dictionary(uniqueKeysWithValues: list.suffix(Self.window).compactMap { e in e["id"]?.stringValue.map { ($0, e) } })
            lastTotal = total
            lastMeta = RemoteJSON.meta(s, handler: host.handler)
            return ["agent": RemoteJSON.card(s, handler: host.handler), "entries": .array(list), "total": .int(total),
                    "hasMore": .bool(from > 0), "meta": lastMeta]
        case "history":
            let s = try threadSession(args)
            let before = min(args["before"]?.intValue ?? s.entries.count, s.entries.count)
            let limit = min(max(args["limit"]?.intValue ?? 80, 1), 400)
            let from = max(0, before - limit)
            return ["entries": .array(RemoteJSON.entries(s, from: from, to: before)), "hasMore": .bool(from > 0)]
        case "close":
            openId = nil
            cache = [:]
            return [:]
        case "send":
            let s = try host.handler.resolve(args)
            var text = args["text"]?.stringValue ?? ""
            text += try saveImages(args["images"], leading: text.isEmpty)
            guard !text.isEmpty else { throw ControlError("Missing text") }
            host.audit(who, "send to \(name(s)): \(text.prefix(120))")
            host.store.send(text, to: s, interrupt: args["interrupt"]?.boolValue ?? false)
            return ["agent": RemoteJSON.card(s, handler: host.handler)]
        case "stop":
            let s = try host.handler.resolve(args)
            host.audit(who, "stop \(name(s))")
            s.cancel()
            return ["agent": RemoteJSON.card(s, handler: host.handler)]
        case "approve", "deny":
            let s = try host.handler.resolve(args)
            var a: [String: JSONValue] = ["agent": .string(s.id.uuidString)]
            if let r = args["request"] { a["request"] = r }
            if cmd == "approve" {
                if let opt = args["option"]?.stringValue {
                    // Never "always allow" from the phone.
                    for (_, p) in s.allPending {
                        if case .permission(let r) = p.kind, let o = r.options.first(where: { $0.optionId == opt }), o.kind == .allowAlways {
                            throw ControlError("Always-allow isn't available from the phone")
                        }
                    }
                    a["option"] = .string(opt)
                }
                let what = s.firstPending?.1.summary ?? "request"
                host.audit(who, "approve \(name(s)): \(what)")
            } else {
                host.audit(who, "deny \(name(s)): \(s.firstPending?.1.summary ?? "request")")
            }
            _ = try await host.handler.handle(cmd, .object(a))
            return ["agent": RemoteJSON.card(s, handler: host.handler)]
        case "projects":
            return ["projects": .array(host.projectPaths().prefix(80).map {
                ["path": .string($0), "name": .string(($0 as NSString).lastPathComponent)]
            })]
        case "start":
            guard let project = args["project"]?.stringValue, host.projectPaths().contains(project) else {
                throw ControlError("Pick a project from the list")
            }
            guard let prompt = args["prompt"]?.stringValue, !prompt.isEmpty else { throw ControlError("Missing prompt") }
            let iso = host.store.settings.defaultIsolation.flatMap(Isolation.init(rawValue:)) ?? .sameDirectory
            let plan = args["plan"]?.boolValue ?? false
            host.audit(who, "start in \(project): \(prompt.prefix(120))")
            let before = host.store.selectedId
            let created = await host.store.create(NewAgentRequest(prompt: prompt, projectPath: project, isolation: iso,
                                                                  mode: plan ? "plan" : nil))
            if before != nil, host.store.agent(before) != nil { host.store.selectedId = before }
            guard let s = created else { throw ControlError(host.store.lastError ?? "Couldn't start the agent") }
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
            let r = try await host.handler.handle("fork", ["agent": .string(s.id.uuidString)])
            guard let idStr = r["id"]?.stringValue, let f = try? host.handler.resolve(["agent": .string(idStr)]) else { return [:] }
            return ["agent": RemoteJSON.card(f, handler: host.handler)]
        default:
            throw ControlError("Unknown command \"\(cmd)\"")
        }
    }

    /// Phone photos go into a Dashy-owned folder and reach the agent as "Attached file" lines.
    private func saveImages(_ value: JSONValue?, leading: Bool) throws -> String {
        guard let list = value?.arrayValue, !list.isEmpty else { return "" }
        guard list.count <= Self.maxImages else { throw ControlError("At most \(Self.maxImages) images") }
        let dir = DashyPaths.appSupport.appendingPathComponent("remote-uploads")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var out = ""
        for item in list {
            guard let b64 = item["data"]?.stringValue, let data = Data(base64Encoded: b64) else { throw ControlError("Bad image data") }
            guard data.count <= Self.maxImageBytes else { throw ControlError("Image over 10 MB") }
            let mime = item["mime"]?.stringValue ?? "image/jpeg"
            let ext = mime.contains("png") ? "png" : (mime.contains("webp") ? "webp" : "jpg")
            let url = dir.appendingPathComponent("\(UUID().uuidString.prefix(8)).\(ext)")
            try data.write(to: url)
            out += (out.isEmpty && leading ? "" : "\n\n") + "Attached file: \(url.path)"
        }
        return out
    }

    // MARK: Thread stream

    func publishThread() {
        guard let id = openId, let s = host.store.agent(id) else { return }
        let total = s.entries.count
        var upserts: [JSONValue] = []
        var reset = false
        if total < lastTotal {
            reset = true
            upserts = RemoteJSON.entries(s, from: max(0, total - 80), to: total)
            cache = [:]
        } else {
            upserts = RemoteJSON.entries(s, from: max(0, total - Self.window), to: total).filter { e in
                guard let eid = e["id"]?.stringValue else { return true }
                return cache[eid] != e
            }
        }
        let meta = RemoteJSON.meta(s, handler: host.handler)
        let metaChanged = meta != lastMeta
        guard reset || !upserts.isEmpty || metaChanged || total != lastTotal else { return }
        for e in upserts { if let eid = e["id"]?.stringValue { cache[eid] = e } }
        if cache.count > Self.window * 3 { cache = cache.filter { _, v in (v["i"]?.intValue ?? 0) >= total - Self.window } }
        lastTotal = total
        lastMeta = meta
        var data: [String: JSONValue] = ["agent": .string(s.id.uuidString), "entries": .array(upserts), "total": .int(total), "reset": .bool(reset)]
        if metaChanged || reset { data["meta"] = meta }
        channel.send(Self.event("thread", .object(data)))
    }
}
