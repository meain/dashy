import Foundation
import Testing
@testable import DashyCore

/// Updates as the Claude adapter (0.94.0, haiku) sent them for a real ScheduleWakeup and CronCreate, trimmed to the
/// `update` part. The result is text only: there is no structured due time over ACP.
private func upd(_ json: String) -> SessionUpdate {
    SessionUpdate(json: try! JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)))
}

private enum Trace {
    static let wakeupCall = upd(#"{"_meta":{"claudeCode":{"toolName":"ScheduleWakeup"}},"toolCallId":"w1","sessionUpdate":"tool_call","name":"ScheduleWakeup","status":"pending","title":"ScheduleWakeup","kind":"other","content":[]}"#)
    static let wakeupInput = upd(#"{"toolCallId":"w1","sessionUpdate":"tool_call_update","rawInput":{"delaySeconds":60,"noop":false,"prompt":"WAKEUP-PROBE-1","reason":"protocol probe"}}"#)
    static let wakeupDone = upd(#"{"toolCallId":"w1","sessionUpdate":"tool_call_update","status":"completed","content":[{"type":"content","content":{"type":"text","text":"Next wakeup scheduled for 20:32:00 (in 73s). If you owe the user a status update this tick, write it now as ordinary response text; then end the turn — the harness re-invokes you when the wakeup fires or a task-notification arrives."}}]}"#)

    static let cronBadCall = upd(#"{"_meta":{"claudeCode":{"toolName":"CronCreate"}},"toolCallId":"c0","sessionUpdate":"tool_call","name":"CronCreate","status":"pending","title":"CronCreate","kind":"other","content":[]}"#)
    static let cronBadInput = upd(#"{"toolCallId":"c0","sessionUpdate":"tool_call_update","rawInput":{"cron":"3/5 * * * *","prompt":"CRON-PROBE","recurring":true}}"#)
    static let cronBadDone = upd(#"{"toolCallId":"c0","sessionUpdate":"tool_call_update","status":"failed","content":[{"type":"content","content":{"type":"text","text":"<tool_use_error>Invalid cron expression '3/5 * * * *'. Expected 5 fields: M H DoM Mon DoW.</tool_use_error>"}}]}"#)
    static let cronCall = upd(#"{"_meta":{"claudeCode":{"toolName":"CronCreate"}},"toolCallId":"c1","sessionUpdate":"tool_call","name":"CronCreate","status":"pending","title":"CronCreate","kind":"other","content":[]}"#)
    static let cronInput = upd(#"{"toolCallId":"c1","sessionUpdate":"tool_call_update","rawInput":{"cron":"*/5 * * * *","prompt":"CRON-PROBE","recurring":true}}"#)
    static let cronDone = upd(#"{"toolCallId":"c1","sessionUpdate":"tool_call_update","status":"completed","content":[{"type":"content","content":{"type":"text","text":"Scheduled recurring job 0c851f24 (Every 5 minutes). Next run: Nov 9 8:36pm. Session-only (not written to disk, dies when Claude exits). Auto-expires after 7 days. Use CronDelete to cancel sooner."}}]}"#)

    static let deleteCall = upd(#"{"_meta":{"claudeCode":{"toolName":"CronDelete"}},"toolCallId":"d1","sessionUpdate":"tool_call","name":"CronDelete","status":"pending","title":"CronDelete","kind":"other","content":[]}"#)
    static let deleteInput = upd(#"{"toolCallId":"d1","sessionUpdate":"tool_call_update","rawInput":{"id":"0c851f24"}}"#)
    static let deleteDone = upd(#"{"toolCallId":"d1","sessionUpdate":"tool_call_update","status":"completed","content":[{"type":"content","content":{"type":"text","text":"Cancelled job 0c851f24."}}]}"#)

    static let reply = upd(#"{"sessionUpdate":"agent_message_chunk","messageId":"m2","content":{"type":"text","text":"fired"}}"#)
}

@MainActor
@Suite struct WakeupTests {
    private func session(_ updates: [SessionUpdate], prompts: [String] = ["go"]) -> AgentSession {
        AgentSession.fixture(record: rec(), updates: updates, prompts: prompts)
    }

    @Test func readsAScheduledWakeup() throws {
        let s = session([Trace.wakeupCall, Trace.wakeupInput, Trace.wakeupDone])
        let w = try #require(s.wakeups.first)
        #expect(w.kind == .wakeup && w.state == .pending && !w.recurring && !w.cancellable)
        #expect(w.prompt == "WAKEUP-PROBE-1" && w.title == "protocol probe")
        // "in 73s" wins over the 60s that was asked for.
        let secs = try #require(w.due).timeIntervalSince(w.scheduledAt)
        #expect(abs(secs - 73) < 0.01)
    }

    @Test func aWakeupWithoutItsResultIsNotCountedYet() {
        let s = session([Trace.wakeupCall, Trace.wakeupInput])
        #expect(s.wakeups.isEmpty)
    }

    @Test func aFailedCronIsIgnoredAndTheRetryIsKept() throws {
        let s = session([Trace.cronBadCall, Trace.cronBadInput, Trace.cronBadDone, Trace.cronCall, Trace.cronInput, Trace.cronDone])
        #expect(s.wakeups.count == 1)
        let w = try #require(s.wakeups.first)
        #expect(w.kind == .cron && w.recurring && w.cancellable)
        #expect(w.jobId == "0c851f24" && w.scheduleText == "Every 5 minutes")
        #expect(w.interval == 300)
        #expect(try #require(w.expiresAt).timeIntervalSince(w.scheduledAt) == 7 * 86400)
        #expect(w.due != nil)
    }

    @Test func cronDeleteCancelsThatJob() {
        let s = session([Trace.cronCall, Trace.cronInput, Trace.cronDone, Trace.deleteCall, Trace.deleteInput, Trace.deleteDone])
        #expect(s.wakeups.first?.state == .cancelled)
        #expect(s.pendingWakeups.isEmpty)
    }

    @Test func outputWithNoPromptInFlightAfterTheDueTimeIsTheWakeup() throws {
        let s = session([Trace.wakeupCall, Trace.wakeupInput, Trace.wakeupDone])
        s.wakeups[0].due = Date().addingTimeInterval(-1)
        s.handle(Trace.reply)
        s.flushChunks()
        let w = try #require(s.wakeups.first)
        #expect(w.state == .fired && w.firedCount == 1)
        let marker = try #require(s.entries.first { $0.id == w.firedEntryId })
        #expect(marker.kind == .notice(severity: "wakeup") && marker.text.contains("protocol probe"))
        // The divider comes before the reply, and the reply is findable for the Fired row.
        let mi = try #require(s.entries.firstIndex { $0.id == marker.id })
        #expect(s.entries[mi + 1].kind == .agent)
        #expect(s.wakeupReply(w) == "fired")
    }

    @Test func outputBeforeTheDueTimeIsNotAWakeup() {
        let s = session([Trace.wakeupCall, Trace.wakeupInput, Trace.wakeupDone])
        s.handle(Trace.reply)   // a task notification, say; the wakeup is 73s away
        #expect(s.wakeups.first?.state == .pending)
        #expect(!s.entries.contains { $0.kind == .notice(severity: "wakeup") })
    }

    @Test func outputDuringOurOwnTurnIsNeverAWakeup() {
        let s = AgentSession.fixture(record: rec(), updates: [Trace.wakeupCall, Trace.wakeupInput, Trace.wakeupDone],
                                     prompts: ["go"], working: true)
        s.wakeups[0].due = Date().addingTimeInterval(-1)
        s.handle(Trace.reply)
        #expect(s.wakeups.first?.state == .pending)
    }

    @Test func aRecurringJobMovesToItsNextRunWhenItFires() throws {
        let s = session([Trace.cronCall, Trace.cronInput, Trace.cronDone])
        s.wakeups[0].due = Date().addingTimeInterval(-1)
        s.handle(Trace.reply)
        let w = try #require(s.wakeups.first)
        #expect(w.state == .pending && w.firedCount == 1)
        #expect(try #require(w.due) > Date())
    }

    @Test func cancellingAsksTheAgentForCronDelete() {
        let s = session([Trace.cronCall, Trace.cronInput, Trace.cronDone])
        let detector = ClaudeWakeupDetector()
        #expect(detector.cancelRequest(for: s.wakeups[0]) == "Cancel the scheduled job 0c851f24 with CronDelete.")
        #expect(detector.cancelRequest(for: Wakeup(id: "x", kind: .wakeup, prompt: "p", scheduleText: nil, jobId: nil, recurring: false,
                                                    scheduledAt: Date(), cancellable: false)) == nil)
    }

    @Test func thePhoneSeesWakeupsAndTheFiredDivider() throws {
        let s = session([Trace.cronCall, Trace.cronInput, Trace.cronDone, Trace.wakeupCall, Trace.wakeupInput, Trace.wakeupDone])
        let list = try #require(RemoteJSON.wakeups(s).arrayValue)
        #expect(list.count == 2)
        let cron = try #require(list.first { $0["kind"]?.stringValue == "cron" })
        #expect(cron["cancellable"]?.boolValue == true && cron["schedule"]?.stringValue == "Every 5 minutes" && cron["due"] != nil)
        #expect(cron["prompt"]?.stringValue == "CRON-PROBE")
        s.wakeups[1].due = Date().addingTimeInterval(-1)
        s.handle(Trace.reply)
        s.flushChunks()
        let divider = try #require(s.entries.first { $0.kind == .notice(severity: "wakeup") })
        #expect(RemoteJSON.entry(0, divider, in: s)["wakeup"]?.boolValue == true)
        #expect(RemoteJSON.wakeups(s).arrayValue?.contains { $0["state"]?.stringValue == "fired" && $0["reply"]?.stringValue == "fired" } == true)
    }

    @Test func otherAdaptersGetNoDetectorUntilOneIsWritten() {
        #expect(WakeupDetectors.detector(forAdapter: "claude-agent-acp") != nil)
        #expect(WakeupDetectors.detector(forAdapter: "codex-acp") == nil)
    }

    @Test func intervalsAndLoopSentinels() {
        #expect(ClaudeWakeupDetector.interval(cron: "*/10 * * * *") == 600)
        #expect(ClaudeWakeupDetector.interval(cron: "0 */2 * * *") == 7200)
        #expect(ClaudeWakeupDetector.interval(cron: "0 9 * * 1-5") == nil)
        #expect(Wakeup.shortPrompt("<<autonomous-loop-dynamic>>") == "Loop check")
    }
}
