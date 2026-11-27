import Foundation
import Testing
@testable import DashyCore

// State that must hold without a live adapter: the tolerant `state.json` load, the unsolicited turn, the
// prompt cache clock, the queue after a silent prompt, the reset before a replay, and request timeouts.

private func stateDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("engine-state-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

/// `state` as the JSON object `Persistence.save` writes, for tests to damage.
private func stateJSON(_ state: PersistedState) throws -> [String: Any] {
    let e = JSONEncoder()
    e.dateEncodingStrategy = .iso8601
    return try #require(JSONSerialization.jsonObject(with: e.encode(state)) as? [String: Any])
}

private func write(_ object: [String: Any], to url: URL) throws {
    try JSONSerialization.data(withJSONObject: object).write(to: url)
}

private func keptCopies(in dir: URL) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.contains(".corrupt-") }
}

private func twoAgents() -> PersistedState {
    var state = PersistedState()
    state.agents = [AgentRecord(title: "good", cwd: "/tmp/a", projectPath: "/tmp/a"),
                    AgentRecord(title: "bad", cwd: "/tmp/b", projectPath: "/tmp/b")]
    state.recentProjects = ["/tmp/a"]
    return state
}

@Suite struct TolerantStateLoad {
    @Test func readSettingsPeeksWithoutTouchingTheBackup() throws {
        let dir = try stateDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("state.json")
        #expect(Persistence.readSettings(url: url).projectRoots == nil)
        var state = twoAgents()
        state.settings.projectRoots = ["~/src", "/tmp/work"]
        try write(stateJSON(state), to: url)
        let before = try Data(contentsOf: url)
        let s = Persistence.readSettings(url: url)
        #expect(s.projectRootPaths == [NSHomeDirectory() + "/src", "/tmp/work"])
        // Read-only: no `.bak`, no copy aside, the file itself unchanged.
        #expect(!FileManager.default.fileExists(atPath: Persistence(url: url).backupURL.path))
        let after = try Data(contentsOf: url)
        #expect(keptCopies(in: dir).isEmpty && after == before)
        try Data("{ not json".utf8).write(to: url)
        #expect(Persistence.readSettings(url: url).projectRoots == nil && keptCopies(in: dir).isEmpty)
    }

    @Test func oneUnreadableAgentCostsOnlyThatAgent() throws {
        let dir = try stateDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("state.json")
        var json = try stateJSON(twoAgents())
        var agents = try #require(json["agents"] as? [[String: Any]])
        agents[1]["createdAt"] = "not a date"
        json["agents"] = agents
        json["schedules"] = "not a list"
        try write(json, to: url)

        let p = Persistence(url: url)
        let state = p.load()
        #expect(state.agents.map(\.title) == ["good"])
        #expect(state.recentProjects == ["/tmp/a"])
        #expect(state.schedules == nil)
        let problem = try #require(p.loadProblem)
        #expect(problem.contains("1 of 2 agents") && problem.contains("all schedules"))
        // The file as it was is kept, its path is in the message, and it isn't taken for a good backup.
        let kept = keptCopies(in: dir)
        #expect(kept.count == 1 && problem.contains(kept[0]))
        #expect(!FileManager.default.fileExists(atPath: p.backupURL.path))
        #expect(!p.saveBlocked)
    }

    @Test func anUnreadableFileFallsBackToTheLastGoodBackup() throws {
        let dir = try stateDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("state.json")
        let p = Persistence(url: url)
        // No file at all is a first launch: empty, and nothing to report.
        #expect(p.load().agents.isEmpty && p.loadProblem == nil)

        p.save(twoAgents(), immediately: true)
        #expect(p.load().agents.count == 2 && p.loadProblem == nil)
        #expect(FileManager.default.fileExists(atPath: p.backupURL.path))

        try Data("{ this is not json".utf8).write(to: url)
        let state = p.load()
        #expect(state.agents.map(\.title) == ["good", "bad"])
        let problem = try #require(p.loadProblem)
        #expect(problem.contains(p.backupURL.path) && keptCopies(in: dir).count == 1)
        // The backup survives a bad load, and saving is allowed again because the bad file was copied aside.
        #expect(!p.saveBlocked)
        #expect(try Data(contentsOf: p.backupURL).count > 20)

        // With no backup either, it starts empty but still says so.
        try FileManager.default.removeItem(at: p.backupURL)
        #expect(p.load().agents.isEmpty)
        #expect(p.loadProblem?.contains("Starting empty") == true)
    }

    @Test func aFileFromANewerBuildIsNeverOverwritten() throws {
        let dir = try stateDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("state.json")
        var json = try stateJSON(twoAgents())
        json["version"] = PersistedState.currentVersion + 1
        json["somethingNew"] = ["a": 1]
        try write(json, to: url)
        let before = try Data(contentsOf: url)

        let p = Persistence(url: url)
        #expect(p.load().agents.count == 2)
        #expect(p.saveBlocked && p.loadProblem?.contains("newer Dashy") == true)
        p.save(PersistedState(), immediately: true)
        p.save(PersistedState())
        p.flush()
        #expect(try Data(contentsOf: url) == before)
        #expect(!FileManager.default.fileExists(atPath: p.backupURL.path))
    }

    @MainActor
    @Test func theStoreTellsTheUserWhatWasSkipped() throws {
        let dir = try stateDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("state.json")
        var json = try stateJSON(twoAgents())
        var agents = try #require(json["agents"] as? [[String: Any]])
        agents[0].removeValue(forKey: "cwd")
        json["agents"] = agents
        try write(json, to: url)

        let store = AgentStore(persistence: Persistence(url: url))
        store.restore()
        #expect(store.agents.map(\.title) == ["bad"])
        #expect(store.lastError?.contains("1 of 2 agents") == true)
    }
}

/// A session that is up, with a runtime whose adapter was never started: prompts go into a pipe nobody reads.
@MainActor
private func liveSession(updates: [SessionUpdate] = [], prompts: [String] = []) -> AgentSession {
    var r = rec()
    r.sessionId = "s-\(UUID().uuidString)"
    let s = AgentSession.fixture(record: r, updates: updates, prompts: prompts)
    s.runtime = AgentRuntime(config: AdapterConfig(adapterPath: "/usr/bin/false", claudePath: nil, cwd: "/tmp", logName: "engine-state-test"))
    return s
}

private func tool(_ id: String, _ status: ToolCallStatus) -> SessionUpdate {
    .toolCall(ToolCallFields(toolCallId: id, title: "Bash", kind: .execute, status: status))
}

@MainActor
@Suite struct UnsolicitedTurns {
    @Test func outputWithNoPromptInFlightIsATurnThatEndsWhenItGoesQuiet() throws {
        let s = liveSession(updates: [chunk("agent_message_chunk", "earlier", "m0")], prompts: ["hi"])
        var ended: [StopReason] = []
        s.onTurnEnd = { _, stop in ended.append(stop) }
        // Building the fixture is history, not a turn.
        #expect(!s.unsolicitedTurn && s.state == .idle && s.canCompactNow)

        s.handle(chunk("agent_message_chunk", "woke up", "m1"))
        #expect(s.unsolicitedTurn && s.isWorking && s.state == .working)
        // Compacting waits for the turn; going back to an earlier message doesn't (the running version keeps running).
        #expect(!s.canCompactNow && s.canRewindNow)
        #expect(s.turn == 1 && s.inFlightPrompts == 0)

        // Still inside the quiet period: nothing ends.
        s.checkUnsolicitedTurn(now: Date().addingTimeInterval(s.unsolicitedQuiet - 5))
        #expect(s.unsolicitedTurn && ended.isEmpty)

        s.checkUnsolicitedTurn(now: Date().addingTimeInterval(s.unsolicitedQuiet + 1))
        #expect(!s.unsolicitedTurn && !s.isWorking && s.unread && s.state == .unread)
        #expect(ended == [.endTurn])
        #expect(s.entries.last?.kind == .turnEnd(.endTurn))
        #expect(s.entries.dropLast().last?.text == "woke up")
        #expect(s.lastStopReason == .endTurn && s.turnStartedAt == nil)
        // A second look is not a second turn end.
        s.checkUnsolicitedTurn(now: Date().addingTimeInterval(600))
        #expect(ended.count == 1)
    }

    @Test func aRunningToolOrAnOpenRequestHoldsTheTurn() {
        let s = liveSession()
        var ended = 0
        s.onTurnEnd = { _, _ in ended += 1 }
        s.handle(tool("t1", .inProgress))
        #expect(s.unsolicitedTurn)
        let later = Date().addingTimeInterval(s.unsolicitedQuiet + 60)
        s.checkUnsolicitedTurn(now: later)
        #expect(s.unsolicitedTurn && ended == 0)
        // A tool that never reports its end doesn't hold it for ever.
        s.checkUnsolicitedTurn(now: Date().addingTimeInterval(AgentSession.unsolicitedStall + 60))
        #expect(!s.unsolicitedTurn && ended == 1)

        // A tool result doesn't start a turn, but new output does; a request waiting for an answer holds it.
        s.handle(.toolCallUpdate(ToolCallFields(toolCallId: "t1", status: .completed)))
        #expect(!s.unsolicitedTurn)
        s.handle(chunk("agent_thought_chunk", "hm"))
        #expect(s.unsolicitedTurn)
        s.addFixturePending(.url(message: "open", url: "https://example.com"))
        s.checkUnsolicitedTurn(now: Date().addingTimeInterval(AgentSession.unsolicitedStall + 60))
        #expect(s.unsolicitedTurn && ended == 1)
    }

    @Test func theResultsUsageEndsItSoonerAndMoreOutputTakesThatBack() {
        let s = liveSession()
        var ended = 0
        s.onTurnEnd = { _, _ in ended += 1 }
        s.handle(chunk("agent_message_chunk", "a", "m1"))
        // Usage without a cost is a mid-stream update.
        s.handle(.usage(UsageInfo(used: 10, size: 100, cost: nil)))
        s.checkUnsolicitedTurn(now: Date().addingTimeInterval(s.unsolicitedResultGrace + 1))
        #expect(s.unsolicitedTurn)

        let withCost = SessionUpdate(json: ["sessionUpdate": "usage_update", "used": 10, "size": 100,
                                            "cost": ["amount": 0.5, "currency": "USD"]])
        s.handle(withCost)
        s.handle(chunk("agent_message_chunk", "b", "m1"))
        s.checkUnsolicitedTurn(now: Date().addingTimeInterval(s.unsolicitedResultGrace + 1))
        #expect(s.unsolicitedTurn)

        s.handle(withCost)
        s.checkUnsolicitedTurn(now: Date().addingTimeInterval(s.unsolicitedResultGrace + 1))
        #expect(!s.unsolicitedTurn && ended == 1 && s.unread)
        #expect(s.record.cost == 0.5)
    }

    @Test func aPromptTakesTheTurnOverAndItsOwnEndIsTheOnlyOneAnnounced() {
        let s = liveSession()
        var ended: [StopReason] = []
        s.onTurnEnd = { _, stop in ended.append(stop) }
        s.handle(chunk("agent_message_chunk", "on my own", "m1"))
        #expect(s.unsolicitedTurn)

        s.send("now do this")
        #expect(!s.unsolicitedTurn && s.inFlightPrompts == 1 && s.isWorking && ended.isEmpty && !s.unread)
        #expect(s.entries.map(\.kind) == [.agent, .turnEnd(.endTurn), .user])
        // Output during our own prompt is not a turn of its own.
        s.handle(chunk("agent_message_chunk", "ok", "m2"))
        #expect(!s.unsolicitedTurn)
        s.finishPrompt(.endTurn, turn: s.turn)
        #expect(ended == [.endTurn] && !s.isWorking && s.unread)
        s.checkUnsolicitedTurn(now: Date().addingTimeInterval(600))
        #expect(ended.count == 1)
        #expect(s.entries.filter { if case .turnEnd = $0.kind { return true }; return false }.count == 2)
    }

    @Test func replaysSubagentsAndStoppedSessionsNeverStartOne() throws {
        let s = liveSession()
        let saved = s.beginReplay()
        s.handle(chunk("agent_message_chunk", "old reply", "m1"))
        s.handle(tool("t1", .completed))
        s.endReplay(saved, failed: false)
        #expect(!s.unsolicitedTurn && !s.isWorking && s.lastRequestAt == nil)

        let child = try #require(s.child(for: "agent-1", name: "Explore", task: "look"))
        child.handle(chunk("agent_message_chunk", "child output"))
        #expect(!child.unsolicitedTurn && !s.unsolicitedTurn)

        s.handle(chunk("agent_message_chunk", "x", "m2"))
        #expect(s.unsolicitedTurn)
        s.stop(closing: false)
        #expect(!s.unsolicitedTurn && !s.isWorking)
        s.handle(chunk("agent_message_chunk", "late", "m2"))
        #expect(!s.unsolicitedTurn)
    }

    @Test func cancellingItEndsItWithoutAnUnreadMark() {
        let s = liveSession()
        var ended: [StopReason] = []
        s.onTurnEnd = { _, stop in ended.append(stop) }
        s.handle(chunk("agent_message_chunk", "x", "m1"))
        s.cancel()
        s.checkUnsolicitedTurn(now: Date().addingTimeInterval(s.unsolicitedQuiet + 1))
        #expect(ended == [.cancelled] && !s.unread)
    }
}

@MainActor
@Suite struct EngineState {
    @Test func liveOutputMovesThePromptCacheClock() throws {
        let s = liveSession(updates: [chunk("agent_message_chunk", "from the fixture", "m0")])
        #expect(s.lastRequestAt == nil)
        let old = Date().addingTimeInterval(-3000)
        s.setCacheClock(CacheClock(lastRequestAt: old, ttl: 3600))
        s.handle(chunk("agent_message_chunk", "live", "m1"))
        #expect(try #require(s.lastRequestAt).timeIntervalSinceNow > -5)
        // With a prompt in flight too, and for tool calls.
        s.checkUnsolicitedTurn(now: Date().addingTimeInterval(600))
        s.send("go")
        s.setCacheClock(CacheClock(lastRequestAt: old, ttl: 3600))
        s.handle(tool("t1", .pending))
        #expect(try #require(s.lastRequestAt).timeIntervalSinceNow > -5)
        s.setCacheClock(CacheClock(lastRequestAt: nil, ttl: 3600))
        s.handle(chunk("agent_thought_chunk", "thinking"))
        #expect(try #require(s.lastRequestAt).timeIntervalSinceNow > -5)
    }

    @Test func aMessageQueuedBehindASilentPromptIsAboveItsReply() {
        let s = liveSession(prompts: ["first"])
        #expect(s.compact())
        #expect(s.isCompacting && s.inFlightPrompts == 1)
        s.send("typed while compacting")
        #expect(s.inFlightPrompts == 2)
        // The compaction's own output goes in above the queued message.
        s.handle(.compaction(id: "c1", status: "in_progress", error: nil, summary: nil, preTokens: nil, postTokens: nil))
        #expect(s.entries.map(\.kind) == [.user, .compaction, .user])

        s.finishPrompt(.endTurn, turn: s.turn, silent: true)
        #expect(!s.isCompacting && s.inFlightPrompts == 1)
        s.handle(chunk("agent_message_chunk", "the reply", "m1"))
        s.flushChunks()
        #expect(s.entries.map(\.kind) == [.user, .compaction, .user, .agent])
        #expect(s.entries.last?.text == "the reply")
    }

    @Test func aLiveTranscriptIsResetBeforeAReplay() {
        let s = liveSession(updates: [chunk("agent_message_chunk", "reply", "m1"), tool("t1", .completed)], prompts: ["hi"])
        s.addFixtureEntry(TranscriptEntry(kind: .error, text: "Adapter exited. The running turn was interrupted.", turn: 1))
        let live = s.entries
        #expect(live.count == 4)
        s.stop(closing: false)

        // What was on screen stays on screen while the history loads, and the replay starts from nothing.
        let saved = s.beginReplay()
        #expect(s.isReplaying && s.entries.isEmpty && s.tools.isEmpty)
        #expect(s.shownEntries == live)
        s.handle(chunk("user_message_chunk", "hi"))
        s.handle(chunk("agent_message_chunk", "reply", "m1"))
        s.handle(tool("t1", .completed))
        s.endReplay(saved, failed: false)
        #expect(!s.isReplaying && s.replayBackdrop == nil)
        // Once each, plus the error the log doesn't have.
        #expect(s.entries.map(\.kind) == [.user, .agent, .tool("t1"), .error])
        #expect(s.orderedTools.map(\.id) == ["t1"])
    }

    @Test func aFailedReplayPutsTheTranscriptBack() {
        let s = liveSession(updates: [chunk("agent_message_chunk", "reply", "m1"), tool("t1", .completed)], prompts: ["hi"])
        let live = s.entries
        s.stop(closing: false)
        let saved = s.beginReplay()
        s.handle(chunk("user_message_chunk", "hi"))
        s.endReplay(saved, failed: true)
        #expect(s.entries == live && s.orderedTools.map(\.id) == ["t1"] && !s.isPreview)
    }

    @Test func aRequestForAnUnknownSessionWaitsForItToBeRegistered() async {
        let rt = AgentRuntime(config: AdapterConfig(adapterPath: "/usr/bin/false", claudePath: nil, cwd: "/tmp", logName: "engine-state-test"))
        rt.unknownSessionWait = .milliseconds(300)
        let clock = ContinuousClock()
        let start = clock.now
        let nobody = await rt.awaitSession(for: "agent-nobody")
        #expect(nobody == nil)
        #expect(clock.now - start >= .milliseconds(250))

        rt.unknownSessionWait = .seconds(20)
        var r = rec()
        r.sessionId = "agent-late"
        let s = AgentSession(record: r)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            rt.register(s)
        }
        let found = await rt.awaitSession(for: "agent-late")
        #expect(found === s)
    }
}

@Suite struct RequestTimeouts {
    @Test func aRequestTheAdapterNeverAnswersFails() async throws {
        let agent = FakeAgent()
        let conn = Connection(input: agent.toClient.fileHandleForReading, output: agent.fromClient.fileHandleForWriting)
        await conn.start(handler: Recorder())
        do {
            _ = try await conn.request("session/new", [:], timeout: .milliseconds(200))
            Issue.record("expected a timeout")
        } catch let e as ACPError {
            #expect(e.isTimeout && e.message.contains("session/new"))
        }
        // A late answer is ignored, and the connection still works.
        let stale = try agent.readLine()
        try agent.send(["jsonrpc": "2.0", "id": stale["id"]!, "result": "late"])
        async let result = conn.request("ping", [:], timeout: .seconds(20))
        let req = try agent.readLine()
        try agent.send(["jsonrpc": "2.0", "id": req["id"]!, "result": "pong"])
        #expect(try await result == "pong")
    }

    @Test func aLoadOnlyTimesOutWhenItsSessionGoesQuiet() async throws {
        let agent = FakeAgent()
        let conn = Connection(input: agent.toClient.fileHandleForReading, output: agent.fromClient.fileHandleForWriting)
        await conn.start(handler: Recorder())
        let clock = ContinuousClock()
        let start = clock.now
        let feeder = Task {
            // The replay keeps coming for longer than the limit, then stops.
            for _ in 0..<6 {
                try await Task.sleep(for: .milliseconds(100))
                try agent.send(["jsonrpc": "2.0", "method": "session/update", "params": ["sessionId": "s1", "update": [:]]])
            }
        }
        do {
            _ = try await conn.request("session/load", ["sessionId": "s1"], timeout: .milliseconds(300), quietSession: "s1")
            Issue.record("expected a timeout")
        } catch let e as ACPError {
            #expect(e.isTimeout)
        }
        try await feeder.value
        #expect(clock.now - start >= .milliseconds(800))
    }
}
