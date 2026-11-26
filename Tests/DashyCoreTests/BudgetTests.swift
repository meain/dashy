import Foundation
import Testing
@testable import DashyCore

@Test func budgetReadingFollowsTheWorseLimit() {
    let b = AgentBudget(usd: 10, minutes: 20)
    #expect(b.reading(spent: 1, workSeconds: 60)?.level == .ok)
    #expect(b.reading(spent: 8.5, workSeconds: 60)?.level == .warn)
    #expect(b.reading(spent: 8.5, workSeconds: 60)?.limit == .usd)
    // Time is further along than money.
    #expect(b.reading(spent: 1, workSeconds: 21 * 60)?.level == .tripped)
    #expect(b.reading(spent: 1, workSeconds: 21 * 60)?.limit == .time)
    #expect(AgentBudget().reading(spent: 99, workSeconds: 99999) == nil)
    #expect(AgentBudget(usd: 0, minutes: 0).isEmpty)
}

@Test func hitTextNamesTheLimit() {
    #expect(AgentBudget(usd: 10).hitText(spent: 10.31, workSeconds: 5) == "$10.31 of $10")
    #expect(AgentBudget(minutes: 20).hitText(spent: 1, workSeconds: 20 * 60 + 3) == "20m of 20m")
}

@Test func rearmGrantsTheStepOnTopOfWhatIsSpent() {
    var b = AgentBudget(usd: 10, minutes: 20)
    b.hit = "x"
    b.rearm(spent: 10.31, workSeconds: 5 * 60)
    #expect(abs((b.usd ?? 0) - 20.31) < 0.001)
    // Time wasn't reached, so it is left alone.
    #expect(b.minutes == 20)
    #expect(b.hit == nil)
    // A second trip grants the original step again, not the grown cap.
    b.rearm(spent: 21, workSeconds: 5 * 60)
    #expect(abs((b.usd ?? 0) - 31) < 0.001)
}

@Test func oldRecordsDecodeWithoutABudget() throws {
    var r = AgentRecord(title: "t", cwd: "/tmp", projectPath: "/tmp")
    r.budget = AgentBudget(usd: 5)
    r.workSeconds = 42
    let data = try JSONEncoder().encode(r)
    let back = try JSONDecoder().decode(AgentRecord.self, from: data)
    #expect(back.budget?.usd == 5 && back.workSeconds == 42)
    var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    json["budget"] = nil
    json["workSeconds"] = nil
    let old = try JSONDecoder().decode(AgentRecord.self, from: JSONSerialization.data(withJSONObject: json))
    #expect(old.budget == nil && old.workSeconds == nil)
}

@Suite(.serialized) @MainActor struct BudgetSessionTests {
    func session(_ b: AgentBudget?, working: Bool = true) -> AgentSession {
        var r = AgentRecord(title: "t", cwd: "/tmp", projectPath: "/tmp")
        r.budget = b
        return AgentSession.fixture(record: r, updates: [], working: working)
    }

    func usage(_ s: AgentSession, _ dollars: Double) {
        s.handle(.usage(UsageInfo(used: 1, size: 10, cost: Cost(amount: dollars, currency: "USD"))))
    }

    @Test func dollarCapStopsTheRunOnceAndNotifies() {
        let s = session(AgentBudget(usd: 5))
        var trips: [String] = []
        s.onBudgetTrip = { _, t in trips.append(t) }
        usage(s, 3)
        #expect(trips.isEmpty && s.record.budget?.hit == nil)
        usage(s, 5.4)
        usage(s, 6)
        #expect(trips == ["$5.40 of $5"])
        #expect(s.record.budget?.hit != nil)
    }

    @Test func idleAgentIsNotCancelled() {
        let s = session(AgentBudget(usd: 5), working: false)
        var trips = 0
        s.onBudgetTrip = { _, _ in trips += 1 }
        usage(s, 9)
        #expect(trips == 0)
        #expect(s.budgetReading?.level == .tripped)
    }

    @Test func timeCapCountsWorkNotWaiting() {
        var b = AgentBudget(minutes: 10)
        b.hit = nil
        let s = session(b)
        s.record.workSeconds = 5 * 60
        #expect(s.workSeconds >= 5 * 60 && s.budgetReading?.level != .tripped)
        s.record.workSeconds = 11 * 60
        var trips = 0
        s.onBudgetTrip = { _, _ in trips += 1 }
        s.checkBudget()
        s.checkBudget()
        #expect(trips == 1)
    }

    @Test func settingAndClearingABudget() {
        let s = session(nil)
        s.setBudget(AgentBudget(usd: 5))
        #expect(s.record.budget?.usd == 5)
        s.setBudget(AgentBudget())
        #expect(s.record.budget == nil)
    }

    @Test func raisingAClearsTheLatchAndKeepsGoing() {
        let s = session(AgentBudget(usd: 5))
        usage(s, 5.2)
        #expect(s.record.budget?.hit != nil)
        s.raiseBudget(usd: 5)
        #expect(s.record.budget?.usd == 10 && s.record.budget?.hit == nil)
        // Raised by less than the overshoot: the step is granted on top of what is spent.
        usage(s, 20)
        s.raiseBudget(usd: 1)
        #expect((s.record.budget?.usd ?? 0) > 20)
    }

    @Test func replayDoesNotTrip() {
        let s = session(AgentBudget(usd: 1), working: false)
        var trips = 0
        s.onBudgetTrip = { _, _ in trips += 1 }
        usage(s, 50)
        #expect(trips == 0)
    }
}

@Suite(.serialized) @MainActor struct BudgetControlTests {
    func makeStore() -> (AgentStore, AgentSession) {
        let store = AgentStore(persistence: nil)
        let s = AgentSession(record: AgentRecord(title: "Fix login", cwd: "/tmp/x", projectPath: "/tmp/x"))
        store.load(fixtures: [s])
        return (store, s)
    }

    @Test func budgetCommandSetsKeepsAndClears() async throws {
        let (store, s) = makeStore()
        let h = ControlHandler(store: store)
        var r = try await h.handle("budget", ["agent": "login", "usd": "5", "minutes": "30"])
        #expect(r["budget"]?["usd"]?.doubleValue == 5 && r["budget"]?["minutes"]?.doubleValue == 30)
        // One limit changes, the other stays.
        r = try await h.handle("budget", ["agent": "login", "usd": "8"])
        #expect(s.record.budget?.usd == 8 && s.record.budget?.minutes == 30)
        // Zero removes one limit.
        r = try await h.handle("budget", ["agent": "login", "minutes": "0"])
        #expect(s.record.budget?.minutes == nil && s.record.budget?.usd == 8)
        // No flags only reads.
        r = try await h.handle("budget", ["agent": "login"])
        #expect(r["budget"]?["usd"]?.doubleValue == 8)
        r = try await h.handle("budget", ["agent": "login", "clear": true])
        #expect(s.record.budget == nil && r["budget"] == nil)
        await #expect(throws: ControlError.self) { _ = try await h.handle("budget", ["agent": "login", "usd": "-3"]) }
    }

    @Test func scheduleRunBudgetIsEditedAndReported() async throws {
        let (store, _) = makeStore()
        let h = ControlHandler(store: store)
        _ = try await h.handle("schedule.add", ["name": "nightly", "prompt": "p", "project": "/tmp", "when": "hourly",
                                                "runBudget": "3", "runBudgetMinutes": "20"])
        var sch = try #require(store.schedules.first)
        #expect(sch.runBudgetUSD == 3 && sch.runBudgetMinutes == 20)
        #expect(sch.runBudget?.usd == 3 && sch.runBudget?.minutes == 20)
        _ = try await h.handle("schedule.edit", ["name": "nightly", "runBudget": "0"])
        sch = try #require(store.schedules.first)
        #expect(sch.runBudgetUSD == nil && sch.runBudgetMinutes == 20)
        // The editor's route clears with zero too.
        store.updateSchedule(sch.id, ScheduleEdit(runBudgetUSD: 7, runBudgetMinutes: 0))
        #expect(store.schedules[0].runBudgetUSD == 7 && store.schedules[0].runBudgetMinutes == nil)
    }

    @Test func tripStopsAScheduledRunAsBudgetNotFailure() {
        let start = Date().addingTimeInterval(-600)
        let store = AgentStore(persistence: nil)
        var sch = Schedule(name: "nightly", prompt: "p", projectPath: "/tmp", spec: "hourly", now: start)
        var r = AgentRecord(title: "run", cwd: "/tmp", projectPath: "/tmp", createdAt: start)
        r.scheduleId = sch.id
        r.budget = AgentBudget(usd: 3)
        sch.log(.started, at: start, agent: r.id)
        store.schedules = [sch]
        let s = AgentSession.fixture(record: r, updates: [], working: true)
        store.load(fixtures: [s])
        s.handle(.usage(UsageInfo(used: 1, size: 10, cost: Cost(amount: 3.5, currency: "USD"))))
        store.recordScheduleOutcome(s, stop: .cancelled)
        #expect(store.schedules[0].events[0].outcome == .budget)
        #expect(store.schedules[0].failStreak == nil && store.schedules[0].enabled)
    }
}

@Suite(.serialized) @MainActor struct BudgetFilterTests {
    @Test func nearBudgetKeepsAgentsAtEightyPercentOrMore() {
        func agent(_ cost: Double, _ b: AgentBudget?) -> AgentSession {
            var r = AgentRecord(title: "t", cwd: "/tmp", projectPath: "/tmp")
            r.budget = b
            r.cost = cost
            return AgentSession(record: r)
        }
        let ok = agent(1, AgentBudget(usd: 10)), warn = agent(8.5, AgentBudget(usd: 10)), none = agent(50, nil)
        let f = OverviewFilters(nearBudget: true)
        #expect(!f.shows(ok) && f.shows(warn) && !f.shows(none))
        var g = f
        g.clear(hiding: ok)
        #expect(!g.nearBudget)
    }
}
