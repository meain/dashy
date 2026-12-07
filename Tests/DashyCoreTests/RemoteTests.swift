import Foundation
import Testing
@testable import DashyCore

@Suite struct RemoteUnitTests {
    @Test func websocketFramesRoundTrip() throws {
        for size in [0, 5, 125, 126, 70_000] {
            let payload = Data(repeating: 0x61, count: size)
            var wire = WS.encode(payload)
            let f = try #require(try WS.decode(&wire, maxSize: 1 << 20))
            #expect(f.opcode == 1 && f.fin && f.payload == payload)
            #expect(wire.isEmpty)
        }
    }

    @Test func decodesMaskedClientFramesAndWaitsForMoreBytes() throws {
        let mask: [UInt8] = [1, 2, 3, 4]
        let text = Array("hello".utf8)
        var frame = Data([0x81, 0x80 | UInt8(text.count)] + mask)
        frame.append(contentsOf: text.enumerated().map { $0.element ^ mask[$0.offset % 4] })
        var partial = frame.prefix(frame.count - 2)
        #expect(try WS.decode(&partial, maxSize: 100) == nil)
        var whole = frame
        let f = try #require(try WS.decode(&whole, maxSize: 100))
        #expect(String(decoding: f.payload, as: UTF8.self) == "hello")
    }

    @Test func phoneCannotPickAPermissiveMode() throws {
        for ok in ["default", "acceptEdits", "plan", "auto", "", nil] { try RemoteSession.checkMode(ok) }
        for bad in ["bypassPermissions", "dontAsk", "acceptEdits "] {
            #expect(throws: ControlError.self) { try RemoteSession.checkMode(bad) }
        }
    }

    @Test func originMustBeThisServerUnderANonRebindableName() {
        #expect(RemoteServer.originAllowed("http://192.168.1.6:7879", host: "192.168.1.6:7879"))
        #expect(RemoteServer.originAllowed("http://localhost:7879", host: "localhost:7879"))
        #expect(RemoteServer.originAllowed("http://[::1]:7879", host: "[::1]:7879"))
        #expect(RemoteServer.originAllowed("http://mac.local:7879", host: "mac.local:7879"))
        #expect(!RemoteServer.originAllowed("http://evil.example", host: "127.0.0.1:7879"))
        // DNS rebinding: the page's name resolves to this Mac, so Origin and Host agree, but it isn't a local name.
        #expect(!RemoteServer.originAllowed("http://evil.example:7879", host: "evil.example:7879"))
        #expect(!RemoteServer.originAllowed("null", host: "127.0.0.1:7879"))
    }

    @Test func handshakeKeyMatchesTheRFCExample() {
        #expect(WS.acceptKey("dGhlIHNhbXBsZSBub25jZQ==") == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
    }

    @Test func onlyPrivateAddressesPass() {
        #expect(PrivateNetwork.v4([192, 168, 1, 4]))
        #expect(PrivateNetwork.v4([10, 0, 0, 1]))
        #expect(PrivateNetwork.v4([172, 20, 0, 1]))
        #expect(PrivateNetwork.v4([100, 100, 1, 1]))
        #expect(PrivateNetwork.v4([127, 0, 0, 1]))
        #expect(!PrivateNetwork.v4([172, 32, 0, 1]))
        #expect(!PrivateNetwork.v4([100, 128, 0, 1]))
        #expect(!PrivateNetwork.v4([8, 8, 8, 8]))
    }

    @Test func pairingCodeIsSingleUseAndBurnsAfterFiveMisses() {
        let d = RemoteDevices(url: nil)
        let code = d.newPairCode()
        #expect(d.pair(code: "WRONG", name: "x") == nil)
        let ok = d.pair(code: code.lowercased(), name: " Pixel ")
        #expect(ok?.device.name == "Pixel")
        #expect(d.pair(code: code, name: "again") == nil)
        #expect(d.authenticate(token: ok!.token)?.id == ok!.device.id)
        #expect(d.authenticate(token: "nope") == nil)
        d.revoke(id: ok!.device.id)
        #expect(d.authenticate(token: ok!.token) == nil)

        let c2 = d.newPairCode()
        for _ in 0..<5 { _ = d.pair(code: "BAD", name: "x") }
        #expect(d.pair(code: c2, name: "late") == nil)
    }

    @Test func devicesPersistOnlyTheTokenHash() throws {
        let url = URL(fileURLWithPath: "/tmp/dashy-remote-\(UUID().uuidString.prefix(8)).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let d = RemoteDevices(url: url)
        let r = try #require(d.pair(code: d.newPairCode(), name: "Pixel"))
        let raw = try String(contentsOf: url, encoding: .utf8)
        #expect(!raw.contains(r.token))
        #expect(RemoteDevices(url: url).authenticate(token: r.token) != nil)
    }
}

/// A real loopback WebSocket against a RemoteHost on fixture agents.
@Suite(.serialized) @MainActor struct RemoteHostTests {
    final class Client: @unchecked Sendable {
        let task: URLSessionWebSocketTask
        var nextId = 1
        var events: [JSONValue] = []
        init(port: Int) {
            task = URLSession.shared.webSocketTask(with: URL(string: "ws://127.0.0.1:\(port)/ws")!)
            task.resume()
        }

        func read() async throws -> JSONValue {
            switch try await task.receive() {
            case .string(let s): return try JSONValue.parse(Data(s.utf8))
            case .data(let d): return try JSONValue.parse(d)
            @unknown default: throw ControlError("odd frame")
            }
        }

        func call(_ cmd: String, _ args: JSONValue = [:]) async throws -> JSONValue {
            let id = nextId
            nextId += 1
            try await task.send(.string(JSONValue.object(["id": .int(id), "cmd": .string(cmd), "args": args]).compactString))
            while true {
                let m = try await read()
                if m["id"]?.intValue == id {
                    if m["ok"]?.boolValue == true { return m["result"] ?? .null }
                    throw ControlError(m["error"]?.stringValue ?? "failed")
                }
                events.append(m)
            }
        }

        func event(_ name: String) async throws -> JSONValue {
            if let i = events.firstIndex(where: { $0["event"]?.stringValue == name }) { return events.remove(at: i)["data"] ?? .null }
            while true {
                let m = try await read()
                if m["event"]?.stringValue == name { return m["data"] ?? .null }
                events.append(m)
            }
        }
    }

    func makeHost(_ titles: [String]) async throws -> (RemoteHost, [AgentSession], Int) {
        let store = AgentStore(persistence: nil)
        let sessions = titles.map { AgentSession(record: AgentRecord(title: $0, cwd: "/tmp/x", projectPath: "/tmp/x")) }
        store.load(fixtures: sessions)
        let host = RemoteHost(store: store, devices: RemoteDevices(url: nil))
        let port = Int.random(in: 40000..<60000)
        host.start(port: port)
        for _ in 0..<50 where !host.isRunning { try await Task.sleep(for: .milliseconds(50)) }
        try #require(host.isRunning, "server didn't start: \(host.error ?? "")")
        return (host, sessions, port)
    }

    @Test func rejectsCommandsBeforeAuthAndWrongCodes() async throws {
        let (host, _, port) = try await makeHost(["A"])
        defer { host.stop() }
        let c = Client(port: port)
        await #expect(throws: ControlError.self) { _ = try await c.call("agents") }
        let c2 = Client(port: port)
        host.newPairCode()
        await #expect(throws: ControlError.self) { _ = try await c2.call("pair", ["code": "WRONGONE", "name": "x"]) }
    }

    @Test func pairsListsOpensAndApproves() async throws {
        let (host, sessions, port) = try await makeHost(["Fix login", "Write docs"])
        defer { host.stop() }
        sessions[0].addFixturePending(.permission(RequestPermissionRequest(
            sessionId: "s", toolCall: ToolCallFields(toolCallId: "t", title: "Run ls", rawInput: ["command": "rm -rf build"]),
            options: [PermissionOption(optionId: "no", name: "No", kind: .rejectOnce),
                      PermissionOption(optionId: "always", name: "Always", kind: .allowAlways),
                      PermissionOption(optionId: "yes", name: "Yes", kind: .allowOnce)])))

        host.newPairCode()
        let code = try #require(host.pairCode?.code)
        let c = Client(port: port)
        let paired = try await c.call("pair", ["code": .string(code), "name": "Pixel"])
        let token = try #require(paired["token"]?.stringValue)
        #expect(host.devices.all.count == 1)

        let first = try await c.event("agents")
        #expect(first["agents"]?.arrayValue?.count == 2)
        let fixing = first["agents"]?.arrayValue?.first { $0["title"]?.stringValue == "Fix login" }
        #expect(fixing?["state"]?.stringValue == "needs-you")
        #expect(fixing?["pendingRequests"]?[0]?["command"]?.stringValue == "rm -rf build")

        // A second connection can use the token.
        let c2 = Client(port: port)
        let hello = try await c2.call("hello", ["protocol": 1, "token": .string(token)])
        #expect(hello["device"]?["name"]?.stringValue == "Pixel")

        let id = try #require(fixing?["id"]?.stringValue)
        let opened = try await c2.call("open", ["agent": .string(id)])
        #expect(opened["agent"]?["title"]?.stringValue == "Fix login")
        #expect(opened["total"]?.intValue == 0)

        await #expect(throws: ControlError.self) { _ = try await c2.call("approve", ["agent": .string(id), "option": "always"]) }
        await #expect(throws: ControlError.self) { _ = try await c2.call("delete", ["agent": .string(id)]) }
        await #expect(throws: ControlError.self) { _ = try await c2.call("start", ["project": "/etc", "prompt": "x"]) }

        // A request id that doesn't exist must not fall back to answering the first pending one.
        await #expect(throws: ControlError.self) { _ = try await c2.call("approve", ["agent": .string(id), "request": "deadbeef-0000-0000"]) }
        await #expect(throws: ControlError.self) { _ = try await c2.call("deny", ["agent": .string(id), "request": "x"]) }
        #expect(sessions[0].allPending.count == 1)

        let rid = try #require(fixing?["pendingRequests"]?[0]?["id"]?.stringValue)
        _ = try await c2.call("approve", ["agent": .string(id), "request": .string(rid)])
        #expect(sessions[0].allPending.isEmpty)
        var cleared = false
        for _ in 0..<10 {
            let ev = try await c2.event("agents")
            if ev["agents"]?.arrayValue?.first(where: { $0["id"]?.stringValue == id })?["pending"]?.intValue == 0 { cleared = true; break }
        }
        #expect(cleared)

        host.revoke(host.devices.all[0].id)
        await #expect(throws: (any Error).self) { _ = try await Client(port: port).call("hello", ["protocol": 1, "token": .string(token)]) }
    }

    @Test func extraScreensHaveData() async throws {
        let (host, sessions, port) = try await makeHost(["Alpha"])
        defer { host.stop() }
        host.newPairCode()
        let c = Client(port: port)
        _ = try await c.call("pair", ["code": .string(host.pairCode!.code), "name": "P"])
        let id = sessions[0].id.uuidString

        let archived = try await c.call("agents", ["archived": true])
        #expect(archived["agents"]?.arrayValue?.isEmpty == true)
        let replies = try await c.call("quick-replies")
        #expect(replies["replies"]?.arrayValue?.count == ChipPrompt.allCases.count)
        let schedules = try await c.call("schedules")
        #expect(schedules["schedules"]?.arrayValue?.isEmpty == true)
        let files = try await c.call("files", ["agent": .string(id)])
        #expect(files["files"]?.arrayValue?.isEmpty == true)
        let diff = try await c.call("diff", ["agent": .string(id), "path": "x.swift"])
        #expect(diff["lines"]?.arrayValue?.isEmpty == true)
        let opened = try await c.call("open", ["agent": .string(id)])
        #expect(opened["meta"]?["config"]?.arrayValue != nil)
        #expect(opened["meta"]?["links"]?.arrayValue != nil)
        await #expect(throws: ControlError.self) { _ = try await c.call("set", ["agent": .string(id), "option": "mode", "value": "x"]) }
        await #expect(throws: ControlError.self) { _ = try await c.call("schedule", ["name": "none", "action": "delete"]) }
    }

    @Test func phoneStartKeepsManualModeAndRefusesABusySession() async throws {
        let (host, sessions, port) = try await makeHost(["Alpha"])
        defer { host.stop() }
        let project = FileManager.default.temporaryDirectory.appendingPathComponent("phone-start-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: project, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: project) }
        host.store.settings.projectRoots = ["/nonexistent-dashy-root"]
        host.store.settings.defaultMode = "auto"
        host.store.recentProjects = [project]
        host.newPairCode()
        let c = Client(port: port)
        _ = try await c.call("pair", ["code": .string(host.pairCode!.code), "name": "P"])

        func start(_ extra: JSONValue) async throws -> AgentSession {
            var a: [String: JSONValue] = ["project": .string(project), "prompt": "x", "planOnly": true]
            for (k, v) in extra.objectValue ?? [:] { a[k] = v }
            let card = try await c.call("start", .object(a))
            let id = try #require(card["agent"]?["id"]?.stringValue.flatMap(UUID.init(uuidString:)))
            return try #require(host.store.agents.first { $0.id == id })
        }
        // "default" is Manual, the id the phone lists for it: kept, not read as "the app's default" (auto here).
        #expect(try await start(["mode": "default"]).record.mode == "default")
        #expect(try await start([:]).record.mode == "auto")
        #expect(try await start(["mode": ""]).record.mode == "auto")
        #expect(try await start(["mode": "acceptEdits"]).record.mode == "acceptEdits")
        // For model and effort "default" still means the app's default.
        host.store.settings.defaultModel = "haiku"
        #expect(try await start(["model": "default"]).record.model == "haiku")
        let choices = RemoteSession.startChoices(["mode": "default", "model": "default", "effort": "default"])
        #expect(choices.mode == "default" && choices.model == nil && choices.effort == nil)

        // A session another agent already has is refused, naming that agent, and nothing is added.
        sessions[0].record.sessionId = "busy-session"
        let count = host.store.agents.count
        do {
            _ = try await c.call("start", ["project": .string(project), "prompt": "", "resume": "busy-session"])
            Issue.record("expected a refusal")
        } catch let e as ControlError {
            #expect(e.message.contains("Alpha") && e.message.contains(String(sessions[0].id.uuidString.prefix(8))) && e.message.contains("Fork"))
        }
        #expect(host.store.agents.count == count)
    }

    @Test func phoneCanListReadReplyAndMarkTheBoard() async throws {
        let (host, sessions, port) = try await makeHost(["Alpha"])
        defer { host.stop() }
        let (e, _) = try host.store.postBoard(from: sessions[0], title: "Drift", summary: "3 stuck", body: "## Tickets", kind: "decision", key: nil, links: [],
                                              buttons: [BoardButton(label: "Yes", text: "yes")], ttlDays: nil)
        host.newPairCode()
        let c = Client(port: port)
        _ = try await c.call("pair", ["code": .string(host.pairCode!.code), "name": "P"])

        let list = try await c.call("board")
        #expect(list["board"]?.arrayValue?.first?["title"]?.stringValue == "Drift")
        #expect(list["unread"]?.intValue == 1)
        let read = try await c.call("board.read", ["id": .string(e.shortId)])
        #expect(read["body"]?.stringValue == "## Tickets" && read["poster"]?.stringValue == "live")
        #expect(read["buttons"]?.arrayValue?.first?["label"]?.stringValue == "Yes")

        // A reply is stored and wakes the poster; an empty one is refused.
        _ = try await c.call("board.reply", ["id": .string(e.shortId), "text": "more?"])
        #expect(host.store.board[0].replies.map(\.text) == ["more?"] && host.store.boardWakes[sessions[0].id] == e.id)
        await #expect(throws: ControlError.self) { _ = try await c.call("board.reply", ["id": .string(e.shortId), "text": " "]) }

        _ = try await c.call("board.mark", ["id": .string(e.shortId), "done": true, "unread": false])
        #expect(host.store.board[0].done)
        #expect(try await c.call("board")["unread"]?.intValue == 0)
    }

    @Test func phoneCanListReadWritePinAndDeleteNotes() async throws {
        let (host, _, port) = try await makeHost(["Alpha"])
        defer { host.stop() }
        host.store.notes = NoteStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("dashy-remote-notes-\(UUID().uuidString)"))
        host.newPairCode()
        let c = Client(port: port)
        _ = try await c.call("pair", ["code": .string(host.pairCode!.code), "name": "P"])

        let made = try await c.call("note.add", ["text": "# Groceries\n- [ ] milk"])
        let id = try #require(made["id"]?.stringValue)
        let listed = try await c.call("notes")
        #expect(listed["notes"]?.arrayValue?.first?["title"]?.stringValue == "Groceries")
        #expect(listed["notes"]?.arrayValue?.first?["pinned"]?.boolValue == false)
        let pinned = try await c.call("note.pin", ["id": .string(id), "on": true])
        #expect(pinned["pinned"]?.boolValue == true)
        // A pinned note can't be archived; once unpinned it moves to the archived list and back.
        await #expect(throws: ControlError.self) { _ = try await c.call("note.archive", ["id": .string(id), "on": true]) }
        _ = try await c.call("note.pin", ["id": .string(id), "on": false])
        let archived = try await c.call("note.archive", ["id": .string(id), "on": true])
        #expect(archived["archived"]?.boolValue == true)
        #expect(try await c.call("notes", ["state": "active"])["notes"]?.arrayValue?.isEmpty == true)
        #expect(try await c.call("notes", ["state": "archived"])["notes"]?.arrayValue?.count == 1)
        let back = try await c.call("note.archive", ["id": .string(id), "on": false])
        #expect(back["archived"]?.boolValue == false)
        _ = try await c.call("note.edit", ["id": .string(id), "text": "# Groceries\n- [x] milk"])
        let read = try await c.call("note.read", ["id": .string(id)])
        #expect(read["text"]?.stringValue == "# Groceries\n- [x] milk")
        _ = try await c.call("note.rm", ["id": .string(id)])
        let after = try await c.call("notes")
        #expect(after["notes"]?.arrayValue?.isEmpty == true)
    }

    @Test func agentCardsCarryTheLastExchange() async throws {
        let (host, sessions, port) = try await makeHost(["Alpha"])
        defer { host.stop() }
        host.newPairCode()
        let c = Client(port: port)
        _ = try await c.call("pair", ["code": .string(host.pairCode!.code), "name": "P"])
        sessions[0].addFixtureEntry(TranscriptEntry(kind: .user, text: "Fix the crash\non cold start", turn: 1))
        sessions[0].addFixtureEntry(TranscriptEntry(kind: .agent, text: "Done. **Tests** pass.", turn: 1))
        let card = try await c.call("agents")["agents"]?.arrayValue?.first
        #expect(card?["lastUser"]?.stringValue == "Fix the crash on cold start")
        #expect(card?["lastMessage"]?.stringValue == "Done. Tests pass.")
    }

    @Test func servesTheWebClientAndStreamsThreadUpdates() async throws {
        let (host, sessions, port) = try await makeHost(["Chatty"])
        defer { host.stop() }
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/")!)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let (body, resp) = try await URLSession.shared.data(for: req)
        #expect((resp as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: body, as: UTF8.self).contains("<html"))

        host.newPairCode()
        let c = Client(port: port)
        _ = try await c.call("pair", ["code": .string(host.pairCode!.code), "name": "P"])
        let id = sessions[0].id.uuidString
        _ = try await c.call("open", ["agent": .string(id)])
        sessions[0].addFixtureEntry(TranscriptEntry(kind: .agent, text: "hello from the agent", turn: 1))
        var seen = false
        for _ in 0..<20 {
            let t = try await c.event("thread")
            if t["entries"]?.arrayValue?.contains(where: { $0["text"]?.stringValue == "hello from the agent" }) == true { seen = true; break }
        }
        #expect(seen)
    }
}

/// Review and the repo browser against a real git repository, through the WebSocket.
@Suite(.serialized) @MainActor struct RemoteReviewTests {
    func sh(_ dir: String, _ args: String...) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = args
        p.currentDirectoryURL = URL(fileURLWithPath: dir)
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
    }

    func out(_ dir: String, _ args: String...) throws -> String {
        let p = Process()
        let pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = args
        p.currentDirectoryURL = URL(fileURLWithPath: dir)
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A git repo with no remote where the agent commits on main: the merge base with main is HEAD, so only the
    /// session start (the first turn's snapshot) shows the agent's commits. The phone and the Mac share
    /// `VCSDetector.detected(_:for:)`, so both list them.
    @Test func agentCommitsOnARemotelessMainAreListed() async throws {
        let dir = "/tmp/dashy-review-main-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try sh(dir, "init", "-q", "-b", "main")
        try sh(dir, "config", "user.email", "t@t"); try sh(dir, "config", "user.name", "t")
        try "one\n".write(toFile: dir + "/a.txt", atomically: true, encoding: .utf8)
        try sh(dir, "add", "."); try sh(dir, "commit", "-q", "-m", "init")
        let start = try out(dir, "rev-parse", "HEAD")
        try "one\ntwo\n".write(toFile: dir + "/a.txt", atomically: true, encoding: .utf8)
        try sh(dir, "commit", "-q", "-am", "agent work")
        let agentCommit = try out(dir, "rev-parse", "HEAD")

        var record = AgentRecord(title: "On main", cwd: dir, projectPath: dir)
        record.turnSnapshots = [1: start]
        // The shared helper: the Mac's Review builds its repos with it too.
        let vcs = try #require(await VCSDetector.detected(dir, for: record))
        #expect(try await vcs.log(revset: nil).map(\.commitId).contains(agentCommit))
        #expect(VCSDetector.isCurrent(vcs, root: dir, for: record))
        #expect(!VCSDetector.isCurrent(await VCSDetector.detected(dir), root: dir, for: record))

        let store = AgentStore(persistence: nil)
        let s = AgentSession(record: record)
        store.load(fixtures: [s])
        let host = RemoteHost(store: store, devices: RemoteDevices(url: nil))
        let port = Int.random(in: 40000..<60000)
        host.start(port: port)
        for _ in 0..<50 where !host.isRunning { try await Task.sleep(for: .milliseconds(50)) }
        defer { host.stop() }
        host.newPairCode()
        let c = RemoteHostTests.Client(port: port)
        _ = try await c.call("pair", ["code": .string(host.pairCode!.code), "name": "P"])
        let repos = try await c.call("review.repos", ["agent": .string(s.id.uuidString)])
        let commits = try #require(repos["repos"]?[0]?["commits"]?.arrayValue)
        let listed = try #require(commits.first { $0["commitId"]?.stringValue == agentCommit })
        #expect(listed["subject"]?.stringValue == "agent work")
        let commit = try await c.call("review.commit", ["agent": .string(s.id.uuidString), "repo": .string(dir),
                                                         "commit": .string(listed["id"]?.stringValue ?? "")])
        #expect(commit["files"]?.arrayValue?.first?["path"]?.stringValue == "a.txt")
    }

    @Test func reviewsCommentsMarksAndEditsFiles() async throws {
        let dir = "/tmp/dashy-review-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try sh(dir, "init", "-q", "-b", "main")
        try sh(dir, "config", "user.email", "t@t"); try sh(dir, "config", "user.name", "t")
        try "one\ntwo\n".write(toFile: dir + "/a.txt", atomically: true, encoding: .utf8)
        try "let t = 3\n".write(toFile: dir + "/c.txt", atomically: true, encoding: .utf8)
        try sh(dir, "add", "."); try sh(dir, "commit", "-q", "-m", "first")
        try sh(dir, "checkout", "-q", "-b", "feature")
        try "one\ntwo\nthree\n".write(toFile: dir + "/a.txt", atomically: true, encoding: .utf8)
        try "new\n".write(toFile: dir + "/b.txt", atomically: true, encoding: .utf8)
        try "let t =  3 \n".write(toFile: dir + "/c.txt", atomically: true, encoding: .utf8)
        try sh(dir, "add", "."); try sh(dir, "commit", "-q", "-m", "second")

        let store = AgentStore(persistence: nil)
        let s = AgentSession(record: AgentRecord(title: "Reviewer", cwd: dir, projectPath: dir))
        store.load(fixtures: [s])
        let host = RemoteHost(store: store, devices: RemoteDevices(url: nil))
        let port = Int.random(in: 40000..<60000)
        host.start(port: port)
        for _ in 0..<50 where !host.isRunning { try await Task.sleep(for: .milliseconds(50)) }
        defer { host.stop() }
        host.newPairCode()
        let c = RemoteHostTests.Client(port: port)
        _ = try await c.call("pair", ["code": .string(host.pairCode!.code), "name": "P"])
        let a: JSONValue = ["agent": .string(s.id.uuidString)]
        func with(_ extra: [String: JSONValue]) -> JSONValue {
            var o = a.objectValue!
            for (k, v) in extra { o[k] = v }
            return .object(o)
        }

        let repos = try await c.call("review.repos", a)
        let repo = try #require(repos["repos"]?[0])
        #expect(repo["kind"]?.stringValue == "git")
        let commits = try #require(repo["commits"]?.arrayValue)
        let second = try #require(commits.first { $0["subject"]?.stringValue == "second" })
        let cid = try #require(second["id"]?.stringValue)
        #expect(second["state"]?.stringValue == "new")
        let root = try #require(repo["root"]?.stringValue)

        let files = try await c.call("review.commit", with(["repo": .string(root), "commit": .string(cid)]))
        #expect(Set(files["files"]?.arrayValue?.compactMap { $0["path"]?.stringValue } ?? []) == ["a.txt", "b.txt", "c.txt"])
        let diff = try await c.call("review.diff", with(["repo": .string(root), "commit": .string(cid), "path": "a.txt"]))
        #expect(diff["lines"]?.arrayValue?.contains { $0["t"]?.stringValue == "+" && $0["text"]?.stringValue == "three" } == true)
        #expect(diff["ignoresWhitespace"] == nil)
        // Ignoring whitespace: a whitespace-only file shows nothing and says so; a real change still shows.
        let ws = try await c.call("review.diff", with(["repo": .string(root), "commit": .string(cid), "path": "c.txt", "ignoreWhitespace": true]))
        #expect(ws["whitespaceOnly"]?.boolValue == true && ws["lines"]?.arrayValue?.isEmpty == true && ws["added"]?.intValue == 0)
        let full = try await c.call("review.diff", with(["repo": .string(root), "commit": .string(cid), "path": "c.txt"]))
        #expect(full["added"]?.intValue == 1)
        let wsA = try await c.call("review.diff", with(["repo": .string(root), "commit": .string(cid), "path": "a.txt", "ignoreWhitespace": true]))
        #expect(wsA["whitespaceOnly"]?.boolValue == false && wsA["added"]?.intValue == 1)

        _ = try await c.call("review.mark", with(["repo": .string(root), "commit": .string(cid), "path": "a.txt", "reviewed": true]))
        let again = try await c.call("review.commit", with(["repo": .string(root), "commit": .string(cid)]))
        #expect(again["files"]?.arrayValue?.first { $0["path"]?.stringValue == "a.txt" }?["reviewed"]?.boolValue == true)
        _ = try await c.call("review.mark", with(["repo": .string(root), "commit": .string(cid), "reviewed": true]))
        let after = try await c.call("review.repos", a)
        #expect(after["repos"]?[0]?["commits"]?.arrayValue?.first { $0["id"]?.stringValue == cid }?["state"]?.stringValue == "reviewed")

        let made = try await c.call("review.comment", with(["repo": .string(root), "commit": .string(cid), "path": "a.txt", "start": 3,
                                                           "quoted": ["three"], "body": "Why three?"]))
        let commentId = try #require(made["comment"]?["id"]?.stringValue)
        #expect(made["comment"]?["state"]?.stringValue == "draft")
        _ = try await c.call("review.comment.edit", ["id": .string(commentId), "body": "Why a third line?"])
        _ = try await c.call("review.send", a)
        let list = try await c.call("review.comments", a)
        #expect(list["comments"]?[0]?["state"]?.stringValue == "sent")
        #expect(list["comments"]?[0]?["body"]?.stringValue == "Why a third line?")

        let tree = try await c.call("fs.list", with(["repo": .string(root)]))
        #expect(tree["files"]?.arrayValue?.contains { $0.stringValue == "b.txt" } == true)
        let read = try await c.call("fs.read", with(["repo": .string(root), "path": "b.txt"]))
        #expect(read["text"]?.stringValue == "new\n")
        let etag = try #require(read["etag"]?.stringValue)
        _ = try await c.call("fs.write", with(["repo": .string(root), "path": "b.txt", "text": "edited\n", "etag": .string(etag)]))
        #expect(try String(contentsOfFile: dir + "/b.txt", encoding: .utf8) == "edited\n")
        await #expect(throws: ControlError.self) {
            _ = try await c.call("fs.write", with(["repo": .string(root), "path": "b.txt", "text": "stale\n", "etag": .string(etag)]))
        }
        for bad in ["../x", "/etc/passwd", ".git/config", ".GIT/config", ".Git/hooks/pre-commit"] {
            await #expect(throws: ControlError.self) { _ = try await c.call("fs.write", with(["repo": .string(root), "path": .string(bad), "text": "x"])) }
        }
        // A folder symlinked to .git can't be written through, and a FIFO is refused instead of hanging the app.
        try FileManager.default.createSymbolicLink(atPath: dir + "/sneaky", withDestinationPath: dir + "/.git")
        await #expect(throws: ControlError.self) { _ = try await c.call("fs.write", with(["repo": .string(root), "path": "sneaky/config", "text": "x"])) }
        #expect(mkfifo(dir + "/pipe", 0o600) == 0)
        await #expect(throws: ControlError.self) { _ = try await c.call("fs.read", with(["repo": .string(root), "path": "pipe"])) }
        try FileManager.default.createSymbolicLink(atPath: dir + "/link", withDestinationPath: "/etc/hosts")
        await #expect(throws: ControlError.self) { _ = try await c.call("fs.read", with(["repo": .string(root), "path": "link"])) }

        // fs.image serves images from outside the repository, and nothing else.
        let outside = NSTemporaryDirectory() + "dashy-img-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: outside + "/.hidden", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: outside + "/.ssh", withIntermediateDirectories: true)
        try Data("k".utf8).write(to: URL(fileURLWithPath: outside + "/.ssh/key.md"))
        defer { try? FileManager.default.removeItem(atPath: outside) }
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0])
        try png.write(to: URL(fileURLWithPath: outside + "/shot.png"))
        try png.write(to: URL(fileURLWithPath: outside + "/.hidden/shot.png"))
        try Data("secret".utf8).write(to: URL(fileURLWithPath: outside + "/notes.png"))
        let img = try await c.call("fs.image", ["path": .string(outside + "/shot.png")])
        #expect(img["data"]?.stringValue == png.base64EncodedString())
        for bad in [outside + "/notes.png", outside + "/.hidden/shot.png", outside + "/../shot.png", "shot.png", "/etc/hosts"] {
            await #expect(throws: ControlError.self) { _ = try await c.call("fs.image", ["path": .string(bad)]) }
        }

        // fs.resolve: a repo file by its relative path and line, an outside file as read-only, and non-files left out.
        try Data("note\n".utf8).write(to: URL(fileURLWithPath: outside + "/todo.md"))
        let res = try await c.call("fs.resolve", with(["paths": ["b.txt:3", "nope.txt", "and/or", .string(outside + "/todo.md"), .string(outside + "/.hidden/shot.png"), .string(outside + "/.ssh/key.md")]]))
        let got = try #require(res["resolved"]?.objectValue)
        #expect(got["b.txt:3"]?["path"]?.stringValue == "b.txt" && got["b.txt:3"]?["line"]?.intValue == 3 && got["b.txt:3"]?["repo"]?.stringValue == root)
        #expect(got[outside + "/todo.md"]?["outside"]?.boolValue == true)
        #expect(got["nope.txt"] == nil && got["and/or"] == nil && got[outside + "/.hidden/shot.png"]?["outside"]?.boolValue == true && got[outside + "/.ssh/key.md"] == nil)
        // fs.file reads that outside file as text, and refuses hidden folders, `..` and relative paths.
        let ft = try await c.call("fs.file", ["path": .string(outside + "/todo.md")])
        #expect(ft["text"]?.stringValue == "note\n")
        for bad in [outside + "/.ssh/key.md", outside + "/../todo.md", "todo.md"] {
            await #expect(throws: ControlError.self) { _ = try await c.call("fs.file", ["path": .string(bad)]) }
        }
        // fs.asset serves a report's relative files from the report's own folder, through the same channel.
        try FileManager.default.createDirectory(atPath: outside + "/rep/img", withIntermediateDirectories: true)
        try Data("<html></html>".utf8).write(to: URL(fileURLWithPath: outside + "/rep/r.html"))
        try png.write(to: URL(fileURLWithPath: outside + "/rep/img/a b.png"))
        let asset = try await c.call("fs.asset", ["base": .string(outside + "/rep/r.html"), "ref": "img/a%20b.png?v=1#x"])
        #expect(asset["data"]?.stringValue == png.base64EncodedString() && asset["mime"]?.stringValue == "image/png")
        await #expect(throws: ControlError.self) { _ = try await c.call("fs.asset", ["base": .string(outside + "/rep/r.html"), "ref": "../shot.png"]) }
        // Over 10 MB (a sparse file) is reported as tooLarge, not sent.
        let big = try FileHandle(forWritingTo: { FileManager.default.createFile(atPath: outside + "/rep/big.png", contents: nil); return URL(fileURLWithPath: outside + "/rep/big.png") }())
        try big.truncate(atOffset: UInt64(10 << 20) + 1); try big.close()
        let tooBig = try await c.call("fs.asset", ["base": .string(outside + "/rep/r.html"), "ref": "big.png"])
        #expect(tooBig["tooLarge"]?.boolValue == true && tooBig["data"] == nil)
    }
}

@Suite struct ReportAssetTests {
    let root: String
    let report: String
    init() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory() + "dashy-asset-\(UUID().uuidString)").resolvingSymlinksInPath().path
        let fm = FileManager.default
        try fm.createDirectory(atPath: root + "/.martifacts/assets/.ssh", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: root + "/secret", withIntermediateDirectories: true)
        report = root + "/.martifacts/r.html"
        try Data("<html/>".utf8).write(to: URL(fileURLWithPath: report))
        try Data("x".utf8).write(to: URL(fileURLWithPath: root + "/.martifacts/assets/a.png"))
        try Data("k".utf8).write(to: URL(fileURLWithPath: root + "/.martifacts/assets/.ssh/k.png"))
        try Data("s".utf8).write(to: URL(fileURLWithPath: root + "/secret/s.txt"))
        try Data("s".utf8).write(to: URL(fileURLWithPath: root + "/.martifacts/top.txt"))
        try fm.createSymbolicLink(atPath: root + "/.martifacts/out.txt", withDestinationPath: root + "/secret/s.txt")
        try fm.createSymbolicLink(atPath: root + "/.martifacts/outdir", withDestinationPath: root + "/secret")
        try fm.createSymbolicLink(atPath: root + "/.martifacts/inlink.txt", withDestinationPath: root + "/.martifacts/top.txt")
    }

    @Test func resolvesInsideTheReportFolder() throws {
        #expect(try RemoteReview.assetPath(base: report, ref: "assets/a.png") == root + "/.martifacts/assets/a.png")
        #expect(try RemoteReview.assetPath(base: report, ref: "./assets/a.png?x=1#y") == root + "/.martifacts/assets/a.png")
        #expect(try RemoteReview.assetPath(base: report, ref: "inlink.txt") == root + "/.martifacts/top.txt")
    }

    @Test func refusesEscapesAndBadRefs() throws {
        for ref in ["../secret/s.txt", "assets/../../secret/s.txt", "%2e%2e/secret/s.txt", "/etc/hosts", root + "/secret/s.txt",
                    "out.txt", "outdir/s.txt", "assets/.ssh/k.png", "", "#frag", "?q", "assets/a\u{0}.png"] {
            #expect(throws: ControlError.self, "\(ref)") { _ = try RemoteReview.assetPath(base: report, ref: ref) }
        }
        #expect(throws: ControlError.self) { _ = try RemoteReview.assetPath(base: root + "/.ssh/r.html", ref: "a.png") }
        #expect(throws: ControlError.self) { _ = try RemoteReview.assetPath(base: "r.html", ref: "a.png") }
    }

    @Test func mimeTypes() {
        #expect(RemoteReview.assetMime("a/b.PNG") == "image/png")
        #expect(RemoteReview.assetMime("x.svg") == "image/svg+xml")
        #expect(RemoteReview.assetMime("x.css") == "text/css")
        #expect(RemoteReview.assetMime("x.js") == "text/javascript")
        #expect(RemoteReview.assetMime("x.woff2") == "font/woff2")
        #expect(RemoteReview.assetMime("x.unknown") == "application/octet-stream")
    }
}
