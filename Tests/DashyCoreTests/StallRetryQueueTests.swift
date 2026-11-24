import Foundation
import Testing
@testable import DashyCore

/// A session that is up, with a runtime whose adapter was never started: prompts go nowhere, and the tests
/// finish them by hand.
@MainActor
private func upSession(prompts: [String] = []) -> AgentSession {
    var r = rec()
    r.sessionId = "s-\(UUID().uuidString)"
    let s = AgentSession.fixture(record: r, updates: [], prompts: prompts)
    s.runtime = AgentRuntime(config: AdapterConfig(adapterPath: "/usr/bin/false", claudePath: nil, cwd: "/tmp", logName: "stall-retry-test"))
    return s
}

@MainActor
private func userIds(_ s: AgentSession, _ texts: [String]) -> [String] {
    texts.compactMap { t in s.entries.last { $0.kind == .user && $0.text == t }?.id }
}

@MainActor
@Suite struct QuietState {
    @Test func aWorkingAgentIsQuietAfterThreeMinutesWithoutUpdates() {
        let s = upSession()
        s.send("build it")
        #expect(s.isWorking && s.quietMinutes == nil)
        s.refreshQuiet(now: Date().addingTimeInterval(AgentSession.quietAfter - 10))
        #expect(s.quietMinutes == nil)
        s.refreshQuiet(now: Date().addingTimeInterval(AgentSession.quietAfter + 5))
        #expect(s.quietMinutes == 3)
        s.refreshQuiet(now: Date().addingTimeInterval(6 * 60 + 5))
        #expect(s.quietMinutes == 6)
        #expect(AgentSession.quietLabel(6) == "quiet 6m" && AgentSession.quietLabel(65) == "quiet 1h 5m")

        // Any update clears it at once, a tool output delta included.
        s.handle(.toolCall(ToolCallFields(toolCallId: "t1", title: "make", kind: .execute, status: .inProgress)))
        #expect(s.quietMinutes == nil)
        s.flushChunks()
        // A long tool with no output still counts as quiet: the label stays neutral.
        s.refreshQuiet(now: Date().addingTimeInterval(AgentSession.quietAfter + 5))
        #expect(s.quietMinutes == 3 && s.runningTool != nil)
    }

    @Test func notWorkingOrWaitingOnYouIsNeverQuiet() {
        let s = upSession()
        s.refreshQuiet(now: Date().addingTimeInterval(3600))
        #expect(s.quietMinutes == nil)

        s.send("go")
        s.addFixturePending(.url(message: "open", url: "https://example.com"))
        s.refreshQuiet(now: Date().addingTimeInterval(3600))
        #expect(s.quietMinutes == nil)
    }

    @Test func aBusySubagentKeepsItsParentFromLookingQuiet() throws {
        let s = upSession()
        s.send("delegate")
        let child = try #require(s.child(for: "agent-1", name: "Explore", task: "look"))
        s.refreshQuiet(now: Date().addingTimeInterval(AgentSession.quietAfter + 5))
        #expect(s.quietMinutes == 3)
        child.handle(chunk("agent_message_chunk", "still reading", "c1"))
        #expect(s.quietMinutes == nil)
        // The child's update moved the parent's clock too.
        s.refreshQuiet(now: Date().addingTimeInterval(60))
        #expect(s.quietMinutes == nil)
    }

    @Test func theTurnEndingClearsIt() {
        let s = upSession()
        s.send("go")
        s.refreshQuiet(now: Date().addingTimeInterval(AgentSession.quietAfter + 5))
        #expect(s.quietMinutes != nil)
        s.finishPrompt(.endTurn, turn: s.turn)
        #expect(s.quietMinutes == nil)
        s.refreshQuiet(now: Date().addingTimeInterval(3600))
        #expect(s.quietMinutes == nil)
    }
}

@MainActor
@Suite struct RetryFailedPrompt {
    private let overloaded = ACPError(code: ACPError.internalError,
                                      message: "API Error: 529 {\"type\":\"error\",\"error\":{\"type\":\"overloaded_error\",\"message\":\"Overloaded\"}}")

    private func fail(_ s: AgentSession, _ text: String, error: Error, seq: Int? = nil) {
        let id = s.entries.last { $0.kind == .user && $0.text == text }?.id ?? "?"
        s.promptFailed(error, parts: [.init(id: id, blocks: [.text(text)], display: text)], summary: nil,
                       turn: s.turn, silent: false, seq: seq ?? s.retrySeqForTests)
        s.finishPrompt(.cancelled, turn: s.turn)
    }

    @Test func transientErrorsAreTold() {
        #expect(AgentSession.isTransient(message: "API Error: 529 Overloaded"))
        #expect(AgentSession.isTransient(message: "API Error: Request timed out."))
        #expect(AgentSession.isTransient(message: "API Error: Connection error."))
        #expect(AgentSession.isTransient(message: "429 Too Many Requests"))
        #expect(AgentSession.isTransient(message: "rate_limit_error: This request would exceed your rate limit"))
        #expect(AgentSession.isTransient(message: "fetch failed"))
        #expect(!AgentSession.isTransient(message: "Invalid API key · Please run /login"))
        #expect(!AgentSession.isTransient(message: "Credit balance is too low"))
        #expect(!AgentSession.isTransient(message: "Internal error: Session not found"))
        #expect(!AgentSession.isTransient(message: "Read 15000 lines"))
        let kind = ACPError(code: ACPError.internalError, message: "Internal error", data: ["errorKind": "rate_limit"])
        #expect(AgentSession.isTransient(kind, message: "Internal error"))
    }

    @Test func aTransientFailureKeepsThePromptAndRetrySendsItOnce() {
        let s = upSession()
        var sent: [[ContentBlock]] = []
        s.onPromptDispatch = { sent.append($0) }
        s.send("do the thing")
        fail(s, "do the thing", error: overloaded)
        #expect(s.lastError != nil && s.canRetry)
        #expect(s.entries.last?.kind == .turnEnd(.cancelled))

        let r = try? #require(s.takeRetry())
        #expect(r?.display == "do the thing" && r?.blocks == [.text("do the thing")])
        // Taken: a second click has nothing to send.
        #expect(s.takeRetry() == nil && !s.canRetry)
        if let r { s.send(blocks: r.blocks, display: r.display) }
        #expect(s.lastError == nil)  // the banner goes away
        #expect(sent.count == 2 && sent.last == [.text("do the thing")])
        #expect(s.entries.filter { $0.kind == .user }.count == 2)
    }

    @Test func aNewMessageOrDismissDropsTheRetry() {
        let s = upSession()
        s.send("first")
        fail(s, "first", error: overloaded)
        #expect(s.canRetry)
        s.send("something else")
        #expect(!s.canRetry && s.retryable.isEmpty)

        let t = upSession()
        t.send("first")
        fail(t, "first", error: overloaded)
        t.dismissError()
        #expect(!t.canRetry && t.retryable.isEmpty)
    }

    @Test func aFailureArrivingAfterANewerMessageOffersNoRetry() {
        let s = upSession()
        s.send("first")
        let firstSeq = s.retrySeqForTests
        s.send("typed meanwhile")
        // "first" fails after "typed meanwhile" went out: retrying it would send it behind your back.
        fail(s, "first", error: overloaded, seq: firstSeq)
        #expect(s.lastError != nil && !s.canRetry)
    }

    @Test func aPermanentErrorOffersNoRetry() {
        let s = upSession()
        s.send("hi")
        fail(s, "hi", error: ACPError(code: ACPError.internalError, message: "Invalid API key · Please run /login"))
        #expect(s.lastError != nil && !s.canRetry)
    }
}

@MainActor
@Suite struct QueuedMessages {
    @Test func messagesSentWhileWorkingAreQueuedUntilTheRunningPromptAnswers() {
        let s = upSession()
        s.send("running")
        s.send("a")
        s.send("b")
        let ids = userIds(s, ["a", "b"])
        #expect(s.queuedEntryIds == Set(ids) && s.canWithdrawQueued)
        // Output of the running turn goes in above them.
        s.handle(chunk("agent_message_chunk", "working on it", "m1"))
        s.flushChunks()
        #expect(s.entries.map(\.text).suffix(3) == ["working on it", "a", "b"])
        s.finishPrompt(.endTurn, turn: 1)
        #expect(s.queuedEntryIds == [ids[1]])
        s.finishPrompt(.endTurn, turn: 2)
        #expect(s.queuedEntryIds.isEmpty)
    }

    @Test func removingOneResendsTheRestInOrderAndKeepsTheCount() throws {
        let s = upSession()
        var sent: [[ContentBlock]] = []
        s.onPromptDispatch = { sent.append($0) }
        s.send("running")
        for t in ["a", "b", "c"] { s.send(t) }
        let ids = userIds(s, ["a", "b", "c"])
        #expect(s.inFlightPrompts == 4)

        let taken = try #require(s.withdrawQueued(ids[1]))
        #expect(taken.blocks == [.text("b")] && taken.display == "b")
        #expect(!s.entries.contains { $0.id == ids[1] })
        // The rest go out again as one prompt, in order, and keep their bubbles as queued.
        #expect(sent.last == [.text("a"), .text("c")])
        #expect(s.queuedEntryIds == [ids[0], ids[2]])
        #expect(s.entries.map(\.text).suffix(2) == ["a", "c"])
        #expect(s.inFlightPrompts == 5)

        // The cancel answers the four old prompts; the resent one then runs, so nothing is queued.
        for _ in 0..<3 { s.finishPrompt(.cancelled, turn: s.turn) }
        #expect(s.queuedEntryIds == [ids[0], ids[2]] && s.isWorking)
        s.finishPrompt(.cancelled, turn: s.turn)
        #expect(s.queuedEntryIds.isEmpty && s.inFlightPrompts == 1 && s.isWorking)
        // No turn end was drawn in between: the agent kept working.
        #expect(!s.entries.contains { if case .turnEnd = $0.kind { return true }; return false })
        s.finishPrompt(.endTurn, turn: s.turn)
        #expect(!s.isWorking && s.entries.last?.kind == .turnEnd(.endTurn))
    }

    @Test func removingTheOnlyQueuedMessageStopsTheTurn() throws {
        let s = upSession()
        var sent = 0
        s.onPromptDispatch = { _ in sent += 1 }
        s.send("running")
        s.send("oops")
        let id = try #require(userIds(s, ["oops"]).first)
        #expect(s.withdrawQueued(id) != nil)
        #expect(sent == 2 && s.queuedEntryIds.isEmpty && s.turn == 1)
        // Already gone: a second click does nothing.
        #expect(s.withdrawQueued(id) == nil)
        s.finishPrompt(.cancelled, turn: 1)
        s.finishPrompt(.cancelled, turn: 2)
        #expect(!s.isWorking && s.entries.last?.kind == .turnEnd(.cancelled))
    }

    @Test func aWithdrawnSummaryGoesBackForTheNextPrompt() throws {
        let s = upSession(prompts: ["hi"])
        s.send("running")
        s.addFixtureSummary("the summary", pending: true)
        var sent: [[ContentBlock]] = []
        s.onPromptDispatch = { sent.append($0) }
        s.send("queued with summary")
        #expect(s.record.pendingSummary == nil && sent.last?.count == 2)
        let id = try #require(userIds(s, ["queued with summary"]).first)
        s.withdrawQueued(id)
        #expect(s.record.pendingSummary == "the summary")
    }

    @Test func anInterruptCarriesTheQueuedMessagesAheadOfTheNewOne() {
        let s = upSession()
        var sent: [[ContentBlock]] = []
        s.onPromptDispatch = { sent.append($0) }
        s.send("running")
        s.send("a")
        s.interrupt(with: "now")
        let ids = userIds(s, ["a", "now"])
        #expect(sent.last == [.text("a"), .text("now")])
        #expect(s.queuedEntryIds == Set(ids))
        // running and "a" answer cancelled; the combined prompt then runs.
        s.finishPrompt(.cancelled, turn: 1)
        s.finishPrompt(.cancelled, turn: 2)
        #expect(s.queuedEntryIds.isEmpty && s.isWorking)
    }

    @Test func nothingCanBeWithdrawnWhenStopped() throws {
        let s = upSession()
        s.send("running")
        s.send("a")
        let id = try #require(userIds(s, ["a"]).first)
        s.stop(closing: false)
        #expect(s.queuedEntryIds.isEmpty && !s.canWithdrawQueued && s.withdrawQueued(id) == nil)
    }
}

@MainActor
@Suite struct ContinueAfterCrash {
    private let crash = "Adapter exited: boom. The running turn was interrupted."

    @Test func theLatestCrashRowOffersContinueWhileIdleAndNothingWasSent() {
        let s = upSession(prompts: ["hi"])
        let first = TranscriptEntry(kind: .error, text: crash, turn: 1)
        s.addFixtureEntry(first)
        #expect(s.continueEntryId == first.id)
        let second = TranscriptEntry(kind: .error, text: crash, turn: 1)
        s.addFixtureEntry(TranscriptEntry(kind: .agent, text: "partial", turn: 1))
        s.addFixtureEntry(second)
        #expect(s.continueEntryId == second.id)
        // Other errors don't count.
        s.addFixtureEntry(TranscriptEntry(kind: .error, text: "API Error: 529 Overloaded", turn: 1))
        #expect(s.continueEntryId == second.id)

        // Waiting on you, or working: no chip.
        s.addFixturePending(.url(message: "open", url: "https://example.com"))
        #expect(s.continueEntryId == nil)
    }

    @Test func sendingAnythingEndsTheOffer() {
        let s = upSession(prompts: ["hi"])
        s.addFixtureEntry(TranscriptEntry(kind: .error, text: crash, turn: 1))
        s.send(AgentSession.continuePrompt)
        #expect(s.isWorking && s.continueEntryId == nil)
        s.finishPrompt(.endTurn, turn: s.turn)
        #expect(!s.isWorking && s.continueEntryId == nil)
    }

    @Test func theStoreSendsTheContinuePromptOnlyWhenOffered() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dashy-continue-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AgentStore(persistence: Persistence(url: dir.appendingPathComponent("state.json")))
        let s = upSession(prompts: ["hi"])
        #expect(!store.continueInterrupted(s))
        s.addFixtureEntry(TranscriptEntry(kind: .error, text: crash, turn: 1))
        #expect(store.continueInterrupted(s))
        #expect(s.entries.last?.text == AgentSession.continuePrompt)
        #expect(!store.continueInterrupted(s))
    }
}

@Suite struct MessageRecallSteps {
    @Test func upStepsBackDownStepsForwardToEmpty() {
        var r = MessageRecall()
        let h = ["third", "second", "first"]
        #expect(r.step(.down, text: "", history: h) == nil)
        #expect(r.step(.up, text: "", history: h) == "third")
        #expect(r.step(.up, text: "third", history: h) == "second")
        #expect(r.step(.up, text: "second", history: h) == "first")
        // The oldest stays, and the key is still used.
        #expect(r.step(.up, text: "first", history: h) == "first")
        #expect(r.step(.down, text: "first", history: h) == "second")
        #expect(r.step(.down, text: "second", history: h) == "third")
        #expect(r.step(.down, text: "third", history: h) == "")
        #expect(r.index == nil)
    }

    @Test func editingLeavesRecallSoTheArrowsMoveTheCaret() {
        var r = MessageRecall()
        let h = ["line one\nline two", "older"]
        #expect(r.step(.up, text: "", history: h) == "line one\nline two")
        #expect(r.step(.up, text: "line one\nline two!", history: h) == nil)
        #expect(r.index == nil)
        #expect(r.step(.down, text: "typed", history: h) == nil)
        #expect(r.step(.up, text: "", history: []) == nil)
    }

    @Test func historyIsNewestFirstWithoutRepeatsOrFileLines() {
        let e: [TranscriptEntry] = [
            TranscriptEntry(kind: .user, text: "one", turn: 1),
            TranscriptEntry(kind: .agent, text: "reply", turn: 1),
            TranscriptEntry(kind: .user, text: "two\n📎 notes.txt", turn: 2),
            TranscriptEntry(kind: .user, text: "two", turn: 3),
            TranscriptEntry(kind: .user, text: "📎 only.png", turn: 4),
        ]
        #expect(MessageRecall.history(e) == ["two", "one"])
    }
}
