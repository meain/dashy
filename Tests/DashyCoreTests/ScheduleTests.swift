import Foundation
import Testing
@testable import DashyCore

private var utc: Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
}

private func date(_ s: String) -> Date {
    let f = ISO8601DateFormatter()
    return f.date(from: s)!
}

@Test func parsesFriendlySpecs() throws {
    #expect(try ScheduleSpec.parse("every 30m") == .interval(1800))
    #expect(try ScheduleSpec.parse("every 2h") == .interval(7200))
    #expect(try ScheduleSpec.parse("daily 09:30") == .cron(CronExpr("30 9 * * *")))
    #expect(try ScheduleSpec.parse("weekdays 08:00") == .cron(CronExpr("0 8 * * 1-5")))
    #expect(try ScheduleSpec.parse("hourly") == .cron(CronExpr("0 * * * *")))
    #expect(throws: ScheduleError.self) { try ScheduleSpec.parse("every 10s") }
    #expect(throws: ScheduleError.self) { try ScheduleSpec.parse("daily 25:00") }
    #expect(throws: ScheduleError.self) { try ScheduleSpec.parse("whenever") }
    #expect(throws: ScheduleError.self) { try CronExpr("61 * * * *") }
}

@Test func cronFindsTheNextMatch() throws {
    let weekdays = try CronExpr("0 9 * * 1-5")
    // Friday 2026-10-23 10:00 → Monday 09:00.
    #expect(weekdays.next(after: date("2026-10-23T10:00:00Z"), calendar: utc) == date("2026-10-26T09:00:00Z"))
    // Before 9 on a weekday → the same day.
    #expect(weekdays.next(after: date("2026-10-22T08:59:30Z"), calendar: utc) == date("2026-10-22T09:00:00Z"))
    // Strictly after: at exactly 09:00 it moves on.
    #expect(weekdays.next(after: date("2026-10-22T09:00:00Z"), calendar: utc) == date("2026-10-23T09:00:00Z"))
    let steps = try CronExpr("*/15 * * * *")
    #expect(steps.next(after: date("2026-10-22T10:07:00Z"), calendar: utc) == date("2026-10-22T10:15:00Z"))
    let monthly = try CronExpr("0 0 1 * *")
    #expect(monthly.next(after: date("2026-12-15T00:00:00Z"), calendar: utc) == date("2027-01-01T00:00:00Z"))
    // Day-of-month and weekday both set: either matches. Oct 22 2026 is a Thursday; the 25th comes before the next one.
    let either = try CronExpr("0 0 25 * 4")
    #expect(either.next(after: date("2026-10-22T00:00:00Z"), calendar: utc) == date("2026-10-25T00:00:00Z"))
    #expect(either.next(after: date("2026-10-25T00:00:00Z"), calendar: utc) == date("2026-10-29T00:00:00Z"))
    #expect(try CronExpr("0 12 * * 7").next(after: date("2026-10-22T00:00:00Z"), calendar: utc) == date("2026-10-25T12:00:00Z"))
}

@Test func cronLastDayAndNthWeekday() throws {
    let last = try CronExpr("0 18 L * *")
    #expect(last.next(after: date("2026-10-29T00:00:00Z"), calendar: utc) == date("2026-10-31T18:00:00Z"))
    #expect(last.next(after: date("2026-10-31T18:00:00Z"), calendar: utc) == date("2026-11-30T18:00:00Z"))
    #expect(last.next(after: date("2027-01-31T18:00:00Z"), calendar: utc) == date("2027-02-28T18:00:00Z"))
    #expect(last.next(after: date("2028-01-31T18:00:00Z"), calendar: utc) == date("2028-02-29T18:00:00Z"))
    // Last Friday: Oct 30 2026, then Nov 27.
    let lastFriday = try CronExpr("0 9 * * 5L")
    #expect(lastFriday.next(after: date("2026-10-23T10:00:00Z"), calendar: utc) == date("2026-10-30T09:00:00Z"))
    #expect(lastFriday.next(after: date("2026-10-30T09:00:00Z"), calendar: utc) == date("2026-11-27T09:00:00Z"))
    // First Friday only, not every Friday.
    let firstFriday = try CronExpr("0 9 * * 5#1")
    #expect(firstFriday.next(after: date("2026-10-23T10:00:00Z"), calendar: utc) == date("2026-11-06T09:00:00Z"))
    // Without # the old either-or rule still applies: the 1st-7th or any Friday.
    let loose = try CronExpr("0 9 1-7 * 5")
    #expect(loose.next(after: date("2026-10-23T10:00:00Z"), calendar: utc) == date("2026-10-30T09:00:00Z"))
    #expect(throws: ScheduleError.self) { try CronExpr("0 9 * * 5#6") }
}

@Suite(.serialized) @MainActor struct SchedulerTests {
    @Test func missedRunsAreSkippedUnlessCatchUp() async {
        let store = AgentStore(persistence: nil)
        let created = date("2026-10-22T00:00:00Z")
        var skipped = Schedule(name: "nightly", prompt: "p", projectPath: "/nonexistent-dir", spec: "every 1h", now: created)
        skipped.catchUp = false
        store.schedules = [skipped]
        // Three hours later (app was closed): the run is too late, so it's skipped and the cursor moves on.
        let started = await store.runDueSchedules(now: created.addingTimeInterval(3 * 3600))
        #expect(started.isEmpty)
        #expect(store.schedules[0].lastResult?.hasPrefix("skipped") == true)
        #expect(store.schedules[0].cursor == created.addingTimeInterval(3 * 3600))
        #expect(store.schedules[0].lastRunAt == nil)
    }

    @Test func pausedAndNotYetDueSchedulesDoNothing() async {
        let store = AgentStore(persistence: nil)
        let now = date("2026-10-22T00:00:00Z")
        var paused = Schedule(name: "paused", prompt: "p", projectPath: "/x", spec: "every 1h", now: now)
        paused.enabled = false
        let future = Schedule(name: "later", prompt: "p", projectPath: "/x", spec: "every 1h", now: now)
        store.schedules = [paused, future]
        let started = await store.runDueSchedules(now: now.addingTimeInterval(1800))
        #expect(started.isEmpty)
        #expect(store.schedules.allSatisfy { $0.lastResult == nil })
        #expect(store.schedules[0].nextRun() == nil)
    }

    @Test func dueRunThatCantStartIsRecordedAsFailed() async {
        let store = AgentStore(persistence: nil)
        let now = date("2026-10-22T00:00:00Z")
        store.schedules = [Schedule(name: "broken", prompt: "p", projectPath: "/nonexistent-dir", spec: "every 1h", isolation: .jjWorkspace, now: now)]
        let started = await store.runDueSchedules(now: now.addingTimeInterval(3600 + 30))
        #expect(started.isEmpty)
        #expect(store.schedules[0].lastResult?.hasPrefix("failed") == true)
    }

    @Test func scheduleCommandsRoundTrip() async throws {
        let store = AgentStore(persistence: nil)
        let h = ControlHandler(store: store)
        let added = try await h.handle("schedule.add", ["name": "Morning", "prompt": "hi", "project": "/tmp", "when": "weekdays 09:00"])
        #expect(added["next"]?.stringValue != nil)
        await #expect(throws: ControlError.self) { _ = try await h.handle("schedule.add", ["name": "morning", "prompt": "x", "project": "/tmp", "when": "daily 10:00"]) }
        await #expect(throws: ControlError.self) { _ = try await h.handle("schedule.add", ["name": "bad", "prompt": "x", "project": "/tmp", "when": "someday"]) }
        let paused = try await h.handle("schedule.pause", ["name": "morning"])
        #expect(paused["enabled"]?.boolValue == false)
        #expect(paused["next"] == nil)
        _ = try await h.handle("schedule.resume", ["name": "morning"])
        #expect(try await h.handle("schedule.ls", [:]).arrayValue?.count == 1)
        _ = try await h.handle("schedule.rm", ["name": "Morning"])
        #expect(store.schedules.isEmpty)
    }

    @Test func schedulesPersist() throws {
        let url = URL(fileURLWithPath: "/tmp/dashy-sched-\(UUID().uuidString.prefix(6)).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = AgentStore(persistence: Persistence(url: url))
        store.schedules = [Schedule(name: "keep", prompt: "p", projectPath: "/tmp", spec: "hourly")]
        store.save(immediately: true)
        let again = AgentStore(persistence: Persistence(url: url))
        again.restore()
        #expect(again.schedules.map(\.name) == ["keep"])
    }
}

@Suite(.serialized) @MainActor struct ScheduleRunTests {
    @Test func tracksRunsAcrossActiveAndArchivedAgents() async throws {
        let store = AgentStore(persistence: nil)
        let sch = Schedule(name: "triage", prompt: "p", projectPath: "/tmp", spec: "hourly")
        store.schedules = [sch]
        var recs: [AgentRecord] = []
        for i in 0..<3 {
            var r = AgentRecord(title: "triage run \(i)", cwd: "/tmp", projectPath: "/tmp", createdAt: Date().addingTimeInterval(Double(i) * 60))
            r.scheduleId = i == 2 ? nil : sch.id
            recs.append(r)
        }
        let sessions = recs.map { AgentSession(record: $0) }
        store.load(fixtures: sessions)
        await store.archive(sessions[0], removeWorkspace: false)
        let runs = store.runs(of: sch.id)
        #expect(runs.map(\.title) == ["triage run 1", "triage run 0"])
        #expect(runs.map(\.archived) == [false, true])
        #expect(store.scheduleName(sch.id) == "triage")
        let h = ControlHandler(store: store)
        let r = try await h.handle("schedule.runs", ["name": "triage"])
        #expect(r.arrayValue?.count == 2)
        let shown = try await h.handle("show", ["agent": "run 1"])
        #expect(shown["schedule"]?.stringValue == "triage")
    }
}

@Test func scheduleDraftBuildsAndRoundTripsSpecs() throws {
    var d = ScheduleDraft()
    #expect(d.spec == nil && d.problem == nil)
    d.repeatKind = .weekdays
    d.time = "9:05"
    #expect(d.spec == "weekdays 09:05")
    d.time = "25:00"
    #expect(d.problem != nil)
    d.repeatKind = .custom
    d.time = "08:30"
    d.days = [1, 3, 5]
    #expect(d.spec == "30 8 * * 1,3,5")
    #expect(d.problem == nil && d.nextRun() != nil)
    d.days = []
    #expect(d.problem == "Pick at least one day")
    d.days = Set(0...6)
    #expect(d.spec == "daily 08:30")
    d.advanced = "every 45m"
    #expect(d.spec == "every 45m" && d.problem == nil)
    d.advanced = "every 10s"
    #expect(d.problem != nil)

    #expect(ScheduleDraft(spec: "hourly", catchUp: false).repeatKind == .hourly)
    let w = ScheduleDraft(spec: "weekdays 09:00", catchUp: true)
    #expect(w.repeatKind == .weekdays && w.time == "09:00" && w.catchUp)
    let c = ScheduleDraft(spec: "30 8 * * 1,3,5", catchUp: false)
    #expect(c.repeatKind == .custom && c.days == [1, 3, 5] && c.time == "08:30" && c.advanced.isEmpty)
    let e = ScheduleDraft(spec: "every 2h", catchUp: false)
    #expect(e.repeatKind == .custom && e.advanced == "every 2h")
}

@MainActor @Test func schedulesKeepAHistory() async {
    let store = AgentStore(persistence: nil)
    let now = date("2026-10-22T00:00:00Z")
    store.schedules = [Schedule(name: "h", prompt: "p", projectPath: "/nonexistent-dir", spec: "every 1h", isolation: .jjWorkspace, now: now)]
    _ = await store.runDueSchedules(now: now.addingTimeInterval(3 * 3600))   // missed → skipped
    _ = await store.runDueSchedules(now: now.addingTimeInterval(4 * 3600 + 30)) // due → fails (no such dir)
    #expect(store.schedules[0].events.map(\.kind) == [.skipped, .failed])
}
