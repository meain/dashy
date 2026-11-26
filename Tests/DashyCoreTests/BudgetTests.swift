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
