import Foundation
import Testing
@testable import DashyCore

/// The control commands the phone's newer screens use (`RemoteSession` checks and audits, then runs these).
@MainActor
@Suite struct PhoneGapsCommands {
    private func live(_ title: String = "Fix", prompts: [String] = ["hi"]) -> (AgentStore, AgentSession, ControlHandler) {
        var r = AgentRecord(title: title, cwd: "/tmp", projectPath: "/tmp")
        r.sessionId = "s-\(UUID().uuidString)"
        let s = AgentSession.fixture(record: r, updates: [], prompts: prompts)
        s.runtime = AgentRuntime(config: AdapterConfig(adapterPath: "/usr/bin/false", claudePath: nil, cwd: "/tmp", logName: "phone-gaps-test"))
        let store = AgentStore(persistence: nil)
        store.load(fixtures: [s])
        return (store, s, ControlHandler(store: store))
    }

    private func args(_ s: AgentSession, _ extra: [String: JSONValue] = [:]) -> JSONValue {
        var o: [String: JSONValue] = ["agent": .string(s.id.uuidString)]
        for (k, v) in extra { o[k] = v }
        return .object(o)
    }

    @Test func retrySendsTheFailedMessageOnceAndMetaSaysSo() async throws {
        let (_, s, h) = live()
        await #expect(throws: ControlError.self) { _ = try await h.handle("retry", args(s)) }
        s.setFixtureRetry(error: "API Error: 529 Overloaded", display: "do the thing")
        #expect(RemoteJSON.meta(s, handler: h)["canRetry"]?.boolValue == true)
        _ = try await h.handle("retry", args(s))
        #expect(s.entries.last { $0.kind == .user }?.text == "do the thing")
        #expect(RemoteJSON.meta(s, handler: h)["canRetry"]?.boolValue == false)
        await #expect(throws: ControlError.self) { _ = try await h.handle("retry", args(s)) }
    }

    @Test func continueOnlyOnAnInterruptedRow() async throws {
        let (_, s, h) = live()
        await #expect(throws: ControlError.self) { _ = try await h.handle("continue", args(s)) }
        let row = TranscriptEntry(kind: .error, text: "Adapter exited: boom. The running turn was interrupted.", turn: 1)
        s.addFixtureEntry(row)
        #expect(RemoteJSON.meta(s, handler: h)["continueEntry"]?.stringValue == row.id)
        _ = try await h.handle("continue", args(s))
        #expect(s.entries.last?.text == AgentSession.continuePrompt)
        #expect(RemoteJSON.meta(s, handler: h)["continueEntry"] == nil)
    }

    @Test func exportRendersTheChatWithTheMacsSwitches() async throws {
        let (_, s, h) = live("Fix: login/out", prompts: ["hello there"])
        s.addFixtureEntry(TranscriptEntry(kind: .thought, text: "secret thinking", turn: 1))
        let md = try await h.handle("export", args(s, ["format": "markdown", "thinking": false]))
        #expect(md["format"]?.stringValue == "markdown")
        #expect(md["name"]?.stringValue == "Fix  login out.md")
        let text = try #require(md["text"]?.stringValue)
        #expect(text.contains("hello there") && !text.contains("secret thinking"))
        let html = try await h.handle("export", args(s))
        #expect(html["name"]?.stringValue?.hasSuffix(".html") == true)
        #expect(html["text"]?.stringValue?.contains("secret thinking") == true)
    }

    @Test func pinAndUnreadChangeTheCard() async throws {
        let (store, s, h) = live()
        let pinned = try await h.handle("pin", args(s, ["on": true]))
        #expect(pinned["pinned"]?.boolValue == true && store.agents[0].record.isPinned)
        #expect(RemoteJSON.card(s, handler: h)["pinned"]?.boolValue == true)
        _ = try await h.handle("pin", args(s, ["on": false]))
        #expect(!s.record.isPinned)

        #expect(s.state == .idle)
        let u = try await h.handle("unread", args(s, ["on": true]))
        #expect(u["state"]?.stringValue == "done")
        let r = try await h.handle("unread", args(s, ["on": false]))
        #expect(r["state"]?.stringValue == "idle")
        s.send("busy now")
        await #expect(throws: ControlError.self) { _ = try await h.handle("unread", args(s, ["on": true])) }
    }

    @Test func snoozeHidesTheCardUntilAPresetAndUnsnoozeWakesIt() async throws {
        let (store, s, h) = live()
        let m = try await h.handle("snooze", args(s, ["until": "message"]))
        #expect(m["snoozed"]?["kind"]?.stringValue == "message" && store.snoozed.count == 1)
        let t = try await h.handle("snooze", args(s, ["until": "tomorrow"]))
        #expect(t["snoozed"]?["kind"]?.stringValue == "date" && t["snoozed"]?["until"]?.stringValue != nil)
        _ = try await h.handle("unsnooze", args(s))
        #expect(store.snoozed.isEmpty && RemoteJSON.card(s, handler: h)["snoozed"] == nil)
        await #expect(throws: ControlError.self) { _ = try await h.handle("snooze", args(s, ["until": "whenever"])) }
        await #expect(throws: ControlError.self) { _ = try await h.handle("snooze", args(s, ["until": "2001-01-01T00:00:00Z"])) }
    }

    @Test func snoozeUntilReadsPresetsAndDurations() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(try ControlHandler.snoozeUntil("1h", now: now) == .date(now.addingTimeInterval(3600)))
        #expect(try ControlHandler.snoozeUntil("90m", now: now) == .date(now.addingTimeInterval(5400)))
        #expect(try ControlHandler.snoozeUntil("done", now: now) == .done)
        #expect(try ControlHandler.snoozeUntil("monday", now: now) == .date(SnoozeUntil.nextMonday(from: now)))
        #expect(throws: ControlError.self) { try ControlHandler.snoozeUntil("0h", now: now) }
    }

    @Test func queuedMessagesAreFlaggedAndUnqueueTakesOneBack() async throws {
        let (_, s, h) = live()
        s.send("running")
        s.send("a")
        s.send("b")
        let a = try #require(s.entries.last { $0.kind == .user && $0.text == "a" })
        let b = try #require(s.entries.last { $0.kind == .user && $0.text == "b" })
        let run = try #require(s.entries.first { $0.kind == .user && $0.text == "running" })
        #expect(RemoteJSON.entry(0, a, in: s)["queued"]?.boolValue == true)
        #expect(RemoteJSON.entry(0, run, in: s)["queued"] == nil)
        // Edit/Remove hand back the text and leave the other one queued.
        let r = try await h.handle("unqueue", args(s, ["entry": .string(a.id)]))
        #expect(r["text"]?.stringValue == "a")
        #expect(!s.entries.contains { $0.id == a.id } && s.queuedEntryIds == [b.id])
        // Gone already, or never queued: refused.
        await #expect(throws: ControlError.self) { _ = try await h.handle("unqueue", args(s, ["entry": .string(a.id)])) }
        await #expect(throws: ControlError.self) { _ = try await h.handle("unqueue", args(s, ["entry": .string(run.id)])) }
        await #expect(throws: ControlError.self) { _ = try await h.handle("unqueue", args(s)) }
    }

    @Test func theBreakdownSheetGetsRowsTheLargestItemAndOnlyAnOfferableSummary() {
        let b = ContextBreakdown(
            used: 740, size: 1000,
            rows: [.init(kind: .rest, tokens: 180, count: 0, top: nil),
                   .init(kind: .files, tokens: 240, count: 3, top: .init(label: "schema.sql", tokens: 120, count: 1, entryId: "e5"))],
            suggestion: .init(entryId: "m4", label: "schema.sql"))
        let j = RemoteJSON.contextBreakdown(b, canSummarize: { $0 == "m4" }, canCompact: true)
        #expect(j["used"]?.intValue == 740 && j["size"]?.intValue == 1000 && j["canCompact"]?.boolValue == true)
        let rows = j["rows"]?.arrayValue ?? []
        #expect(rows.map { $0["kind"]?.stringValue } == ["rest", "files"])
        #expect(rows[0]["top"] == nil && rows[1]["top"]?["label"]?.stringValue == "schema.sql" && rows[1]["top"]?["tokens"]?.intValue == 120)
        #expect(j["suggestion"]?["entry"]?.stringValue == "m4" && j["suggestion"]?["label"]?.stringValue == "schema.sql")
        // The Mac wouldn't offer it right now (a turn is running): the phone doesn't either.
        #expect(RemoteJSON.contextBreakdown(b, canSummarize: { _ in false }, canCompact: false)["suggestion"] == nil)
    }

    @Test func aSessionWithoutUsageHasNoBreakdownButStillSaysIfItCanCompact() {
        let (_, s, h) = live()
        let j = RemoteJSON.contextBreakdown(s)
        #expect(j["rows"] == nil && j["canCompact"] != nil)
        _ = h
    }

    @Test func theCardCarriesTheIdleCompactionChipForThePhoneToCountDown() {
        let (_, s, h) = live()
        #expect(RemoteJSON.card(s, handler: h)["compaction"] == nil)
        s.handle(.usage(UsageInfo(used: 150_000, size: 1_000_000, cost: nil)))
        s.idleCompactionConfig = { IdleCompaction.Config(enabled: true, minTokens: 100_000, countdown: true) }
        s.setCacheClock(CacheClock(lastRequestAt: Date().addingTimeInterval(-600), ttl: 3600))
        // 44 minutes out: the Mac's own chip is still hidden, the phone gets the time and decides itself.
        #expect(s.compactionChip() == nil)
        guard case .soon(let at)? = s.compactionChip(window: nil) else { Issue.record("no countdown"); return }
        #expect(abs(at.timeIntervalSinceNow - 44 * 60) < 5)
        let c = RemoteJSON.card(s, handler: h)["compaction"]
        #expect(c?["kind"]?.stringValue == "soon" && c?["at"]?.stringValue != nil)
        // The countdown is a setting: off, no chip.
        s.idleCompactionConfig = { IdleCompaction.Config(enabled: true, minTokens: 100_000, countdown: false) }
        #expect(RemoteJSON.card(s, handler: h)["compaction"] == nil)
    }

    @Test func aFreshCompactionOffersUndoUntilTheNextMessage() {
        let (_, s, h) = live(prompts: [])
        let mark = CompactionMark(id: "c1", at: Date(), trigger: .manual, sessionId: s.record.sessionId ?? "", lastMessageId: "msg_1")
        s.updateCard { $0.compactions = [mark]; $0.lastActivityAt = Date().addingTimeInterval(-60) }
        guard case .undo(let id)? = s.compactionChip() else { Issue.record("no undo chip"); return }
        #expect(id == "c1")
        let c = RemoteJSON.card(s, handler: h)["compaction"]
        #expect(c?["kind"]?.stringValue == "undo" && c?["id"]?.stringValue == "c1")
    }

    @Test func btwListsAndReadsSavedChatsAndRefusesBadAsks() throws {
        let (store, s, _) = live()
        let host = RemoteHost(store: store, devices: RemoteDevices(url: nil))
        let tool = SideToolRecord(id: "t1", kind: "read", name: "Read", title: "Read net/client.go", subject: "net/client.go", failed: false, refused: false)
        let turn = SideTurnRecord(question: "where is the retry logic?", answer: "In net/client.go:88", askedAt: Date(), error: nil, tools: [tool])
        let old = SideChatRecord(id: UUID(), sessionId: nil, createdAt: Date().addingTimeInterval(-60), turns: [turn])
        s.updateCard { $0.sideChats = [old] }

        let list = try host.btw("btw.list", s, args(s))
        let c = try #require(list["chats"]?.arrayValue?.first)
        #expect(c["id"]?.stringValue == old.id.uuidString && c["title"]?.stringValue == "where is the retry logic?")
        #expect(c["answering"]?.boolValue == false)
        let t0 = try #require(c["turns"]?.arrayValue?.first)
        #expect(t0["answer"]?.stringValue == "In net/client.go:88")
        #expect(t0["tools"]?.arrayValue?.first?["subject"]?.stringValue == "net/client.go")
        #expect(t0["error"] == nil)

        let got = try host.btw("btw.get", s, args(s, ["chat": .string(old.id.uuidString)]))
        #expect(got["chat"]?["id"]?.stringValue == old.id.uuidString)
        #expect(throws: ControlError.self) { _ = try host.btw("btw.get", s, args(s, ["chat": .string(UUID().uuidString)])) }
        #expect(throws: ControlError.self) { _ = try host.btw("btw.get", s, args(s)) }
        #expect(throws: ControlError.self) { _ = try host.btw("btw", s, args(s, ["text": "  "])) }
        #expect(throws: ControlError.self) { _ = try host.btw("btw", s, args(s, ["text": "hi", "chat": .string(UUID().uuidString)])) }
        // A chat at the question cap can't be continued.
        let full = SideChatRecord(id: UUID(), sessionId: nil, createdAt: Date(), turns: Array(repeating: turn, count: SideChat.maxTurns))
        s.updateCard { $0.sideChats = [full] }
        #expect(throws: ControlError.self) { _ = try host.btw("btw", s, args(s, ["text": "more", "chat": .string(full.id.uuidString)])) }
    }

    @Test func aFailedSideTurnCarriesItsError() {
        let r = SideChatRecord(id: UUID(), sessionId: nil, createdAt: Date(), turns: [
            SideTurnRecord(question: "q", answer: "", askedAt: Date(), error: "boom", tools: []),
        ])
        let j = RemoteJSON.sideChat(r, answering: true)
        #expect(j["answering"]?.boolValue == true)
        #expect(j["turns"]?.arrayValue?.first?["error"]?.stringValue == "boom")
    }

    @Test func contentSearchResultIsCappedAndCountsFiles() {
        let many = (1...250).map { ContentHit(path: "f\($0 % 3).go", line: $0, text: "let x = retry", ranges: [8..<13]) }
        let j = RemoteReview.searchJSON(ContentSearchResult(hits: many, truncated: false), repo: "/r")
        #expect(j["hits"]?.arrayValue?.count == RemoteReview.searchCap)
        #expect(j["truncated"]?.boolValue == true)
        #expect(j["files"]?.intValue == 3)
        #expect(j["hits"]?.arrayValue?.first?["ranges"]?.arrayValue?.first?.arrayValue?.map { $0.intValue } == [8, 13])
        let few = RemoteReview.searchJSON(ContentSearchResult(hits: Array(many.prefix(2))), repo: "/r")
        #expect(few["truncated"]?.boolValue == false)
    }

    @Test func contentSearchTakesTheQueryAsAnArgumentAndSkipsVCSFolders() async throws {
        let dir = NSTemporaryDirectory() + "dashy-fs-search-\(UUID().uuidString)"
        let fm = FileManager.default
        for d in ["", "/.git", "/node_modules/x", "/src"] { try fm.createDirectory(atPath: dir + d, withIntermediateDirectories: true) }
        try "Needle here\nneedle again\n".write(toFile: dir + "/src/a.txt", atomically: true, encoding: .utf8)
        try "needle".write(toFile: dir + "/.git/config", atomically: true, encoding: .utf8)
        try "needle".write(toFile: dir + "/node_modules/x/i.js", atomically: true, encoding: .utf8)
        try "--files; $(touch pwned)".write(toFile: dir + "/src/b.txt", atomically: true, encoding: .utf8)
        defer { try? fm.removeItem(atPath: dir) }
        let any = try await ContentSearch.search(root: dir, query: "needle", caseSensitive: false, regex: false)
        #expect(any.hits.map(\.path) == ["src/a.txt", "src/a.txt"])
        let exact = try await ContentSearch.search(root: dir, query: "needle", caseSensitive: true, regex: false)
        #expect(exact.hits.map(\.line) == [2])
        let re = try await ContentSearch.search(root: dir, query: "^N.e+dle", caseSensitive: true, regex: true)
        #expect(re.hits.map(\.line) == [1])
        // A query that looks like a flag or a shell command is just text.
        let odd = try await ContentSearch.search(root: dir, query: "--files; $(touch pwned)", caseSensitive: true, regex: false)
        #expect(odd.hits.map(\.path) == ["src/b.txt"])
        #expect(!fm.fileExists(atPath: dir + "/pwned"))
    }
}
