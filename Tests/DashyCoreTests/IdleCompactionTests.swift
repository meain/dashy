import Foundation
import Testing
@testable import DashyCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let config = IdleCompaction.Config(enabled: true, minTokens: 100_000, countdown: true)

private func verdict(at offset: TimeInterval, ttl: TimeInterval? = 3600, used: Int? = 150_000, config c: IdleCompaction.Config = config,
                     optedOut: Bool = false, ready: Bool = true, attemptedFor: Date? = nil) -> IdleCompaction.Verdict
{
    IdleCompaction.verdict(now: t0.addingTimeInterval(offset), lastRequestAt: t0, ttl: ttl, contextUsed: used, config: c,
                           optedOut: optedOut, ready: ready, attemptedFor: attemptedFor)
}

@Test
func itFiresAtNinetyPercentOfTheHourAndWaitsBefore() {
    #expect(IdleCompaction.fireDate(lastRequest: t0, ttl: 3600) == t0.addingTimeInterval(54 * 60))
    #expect(verdict(at: 10 * 60) == .wait(until: t0.addingTimeInterval(54 * 60)))
    #expect(verdict(at: 54 * 60) == .fire)
    #expect(verdict(at: 54 * 60 + 90) == .fire)
}

@Test
func aMissedWindowIsNotCompactedCold() {
    // A Mac that slept through the window has no cache left to read.
    #expect(verdict(at: 54 * 60 + IdleCompaction.lateness + 1) == .skip(.lapsed))
    #expect(verdict(at: 3 * 3600) == .skip(.lapsed))
}

@Test
func theSkipRules() {
    #expect(verdict(at: 54 * 60, config: .off) == .skip(.disabled))
    #expect(verdict(at: 54 * 60, optedOut: true) == .skip(.optedOut))
    #expect(verdict(at: 54 * 60, ttl: 300) == .skip(.notOneHour))
    #expect(verdict(at: 54 * 60, ttl: nil) == .skip(.notOneHour))
    #expect(verdict(at: 54 * 60, used: 99_999) == .skip(.small))
    #expect(verdict(at: 54 * 60, used: nil) == .skip(.small))
    #expect(verdict(at: 54 * 60, ready: false) == .skip(.busy))
    #expect(verdict(at: 54 * 60, attemptedFor: t0) == .skip(.alreadyTried))
    // A try for an earlier idle period doesn't count.
    #expect(verdict(at: 54 * 60, attemptedFor: t0.addingTimeInterval(-7200)) == .fire)
    let none = IdleCompaction.verdict(now: t0, lastRequestAt: nil, ttl: 3600, contextUsed: 200_000, config: config,
                                      optedOut: false, ready: true, attemptedFor: nil)
    #expect(none == .skip(.notRunning))
}

@Test
func settingsDefaultToOnAtAHundredThousand() {
    var s = AppSettings()
    #expect(s.idleCompactionConfig == IdleCompaction.Config(enabled: true, minTokens: 300_000, countdown: true))
    s.idleCompaction = false
    s.idleCompactionMinTokens = 5_000
    #expect(!s.idleCompactionConfig.enabled)
    #expect(s.idleCompactionConfig.minTokens == 20_000) // the floor
}

@MainActor
@Test
func aSessionReadsTheScheduleFromItsOwnState() {
    var rec = AgentRecord(title: "a", cwd: "/tmp/a", projectPath: "/tmp/a")
    rec.sessionId = "s1"
    let s = AgentSession.fixture(record: rec, updates: [.usage(UsageInfo(used: 150_000, size: 1_000_000, cost: nil))])
    s.idleCompactionConfig = { config }
    // No clock yet.
    #expect(s.idleCompactionAt == nil)
    s.setCacheClock(CacheClock(lastRequestAt: Date().addingTimeInterval(-600), ttl: 3600))
    let at = s.idleCompactionAt
    #expect(at != nil && abs(at!.timeIntervalSinceNow - 44 * 60) < 2)
    // A later request pushes it out; an older time from the log doesn't pull it back.
    let later = Date().addingTimeInterval(-60)
    s.setCacheClock(CacheClock(lastRequestAt: later, ttl: 3600))
    s.setCacheClock(CacheClock(lastRequestAt: later.addingTimeInterval(-3000), ttl: nil))
    #expect(abs(s.idleCompactionAt!.timeIntervalSince(later.addingTimeInterval(54 * 60))) < 2)
    // The short cache never qualifies, and opting out switches it off.
    s.setCacheClock(CacheClock(lastRequestAt: nil, ttl: 300))
    #expect(s.idleCompactionAt == nil)
    s.setCacheClock(CacheClock(lastRequestAt: nil, ttl: 3600))
    s.record.noIdleCompaction = true
    #expect(s.idleCompactionAt == nil)
}

@MainActor
@Test
func theTickLeavesAgentsThatAreNotDue() {
    let store = AgentStore(persistence: nil)
    var rec = AgentRecord(title: "a", cwd: "/tmp/a", projectPath: "/tmp/a")
    rec.sessionId = "s1"
    let s = AgentSession.fixture(record: rec, updates: [.usage(UsageInfo(used: 350_000, size: 1_000_000, cost: nil))])
    s.idleCompactionConfig = { config }
    s.setCacheClock(CacheClock(lastRequestAt: Date().addingTimeInterval(-600), ttl: 3600))
    store.load(fixtures: [s])
    #expect(store.idleCompactionTick().isEmpty)
    let due = Date().addingTimeInterval(45 * 60)
    #expect(s.idleCompactionVerdict(now: due) == .fire)
    // Due, but this fixture has no adapter to send `/compact` to: nothing is started, and it isn't retried either.
    #expect(store.idleCompactionTick(now: due).isEmpty)
    #expect(s.idleCompactionVerdict(now: due) == .skip(.alreadyTried))
    #expect(!s.isCompacting)
}

@MainActor
@Test
func anAgentWithBackgroundWorkIsNotCompactedWhileIdle() {
    var rec = AgentRecord(title: "a", cwd: "/tmp/a", projectPath: "/tmp/a")
    rec.sessionId = "s1"
    let spawn = SessionUpdate(json: ["sessionUpdate": "async_task_spawned", "asyncTaskId": "x1", "name": "Sleep",
                                     "taskType": "shell", "canStop": true])
    let s = AgentSession.fixture(record: rec, updates: [.usage(UsageInfo(used: 150_000, size: 1_000_000, cost: nil)), spawn])
    s.idleCompactionConfig = { config }
    s.setCacheClock(CacheClock(lastRequestAt: Date().addingTimeInterval(-600), ttl: 3600))
    let due = Date().addingTimeInterval(45 * 60)
    #expect(s.hasBackgroundWork)
    #expect(s.idleCompactionVerdict(now: due) == .skip(.busy))
    #expect(s.idleCompactionAt == nil)
    // Once the task has finished, the agent is compacted as usual.
    let done = SessionUpdate(json: ["sessionUpdate": "async_task_state_update", "asyncTaskId": "x1", "state": "completed"])
    let t = AgentSession.fixture(record: rec, updates: [.usage(UsageInfo(used: 150_000, size: 1_000_000, cost: nil)), spawn, done])
    t.idleCompactionConfig = { config }
    t.setCacheClock(CacheClock(lastRequestAt: Date().addingTimeInterval(-600), ttl: 3600))
    #expect(!t.hasBackgroundWork)
    #expect(t.idleCompactionVerdict(now: due) == .fire)
}

@Test
func theCacheClockComesFromTheNewestWritesInTheLog() throws {
    let cwd = "/tmp/idle-clock"
    func assistant(_ ts: String, create5m: Int = 0, create1h: Int = 0, read: Int = 0, sidechain: Bool = false) -> JSONValue {
        ["type": "assistant", "timestamp": .string(ts), "isSidechain": .bool(sidechain), "message": ["id": .string(ts), "usage": [
            "cache_read_input_tokens": .int(read), "cache_creation_input_tokens": .int(create5m + create1h),
            "cache_creation": ["ephemeral_5m_input_tokens": .int(create5m), "ephemeral_1h_input_tokens": .int(create1h)],
        ]]]
    }
    let lines: [JSONValue] = [
        ["type": "user", "message": ["role": "user", "content": "hi"]],
        assistant("2026-11-05T10:00:00.000Z", create1h: 30_000),
        // Later responses that only read the cache don't change the lifetime.
        assistant("2026-11-05T10:05:00.000Z", read: 30_000),
        assistant("2026-11-05T10:07:00.000Z", read: 31_000),
        // A subagent's later write is not this conversation's cache.
        assistant("2026-11-05T10:30:00.000Z", create5m: 900, sidechain: true),
    ]
    let root = try writeLog(cwd: cwd, sessionId: "clock1", lines: lines)
    setenv("CLAUDE_CONFIG_DIR", root.path, 1)
    defer { unsetenv("CLAUDE_CONFIG_DIR") }
    let clock = try #require(SessionLog.cacheClock(sessionId: "clock1", cwd: cwd))
    #expect(clock.ttl == 3600)
    let expected = ISO8601DateFormatter.acp.date(from: "2026-11-05T10:07:00.000Z")
    #expect(clock.lastRequestAt == expected)
    #expect(SessionLog.cacheClock(sessionId: "missing", cwd: cwd) == nil)
}

@Test
func aShortCacheWriteIsRecognised() throws {
    let cwd = "/tmp/idle-clock-5m"
    let line: JSONValue = ["type": "assistant", "timestamp": "2026-11-05T10:00:00.000Z", "message": ["id": "m", "usage": [
        "cache_creation": ["ephemeral_5m_input_tokens": 12_000, "ephemeral_1h_input_tokens": 0],
    ]]]
    let root = try writeLog(cwd: cwd, sessionId: "clock2", lines: [line])
    setenv("CLAUDE_CONFIG_DIR", root.path, 1)
    defer { unsetenv("CLAUDE_CONFIG_DIR") }
    #expect(SessionLog.cacheClock(sessionId: "clock2", cwd: cwd)?.ttl == 300)
}
