import Foundation
import Testing
@testable import DashyCore

@MainActor
private func store(_ schedules: Schedule...) -> AgentStore {
    let s = AgentStore(persistence: nil)
    s.schedules = schedules
    return s
}

private func sched(_ name: String = "triage", spec: String = "weekdays 09:00") -> Schedule {
    Schedule(name: name, prompt: "look at PRs", projectPath: "/tmp", spec: spec, model: "opus", mode: "plan", effort: "high")
}

@Suite(.serialized) @MainActor struct UpdateScheduleTests {
    @Test func editsEveryProperty() {
        let a = sched()
        let s = store(a)
        let old = a.cursor
        let later = old.addingTimeInterval(3600)
        #expect(s.updateSchedule(a.id, ScheduleEdit(name: " nightly ", prompt: " new\n", spec: "daily 02:00", projectPath: "/private/tmp",
                                                    isolation: .gitWorktree, model: "haiku", mode: "auto", effort: "low", catchUp: true, enabled: false), now: later))
        let r = s.schedules[0]
        #expect(r.name == "nightly" && r.prompt == "new" && r.spec == "daily 02:00" && r.projectPath == "/private/tmp")
        #expect(r.isolation == .gitWorktree && r.model == "haiku" && r.mode == "auto" && r.effort == "low")
        #expect(r.catchUp && !r.enabled && r.cursor == later)
    }

    @Test func touchesOnlyWhatIsSet() {
        let a = sched()
        let s = store(a)
        s.updateSchedule(a.id, ScheduleEdit(model: "sonnet"))
        let r = s.schedules[0]
        #expect(r.model == "sonnet" && r.mode == "plan" && r.effort == "high" && r.name == "triage" && r.spec == "weekdays 09:00")
    }

    @Test func defaultClearsOverrides() {
        let a = sched()
        let s = store(a)
        s.updateSchedule(a.id, ScheduleEdit(model: "default", mode: "default", effort: "default"))
        #expect(s.schedules[0].model == nil && s.schedules[0].mode == nil && s.schedules[0].effort == nil)
    }

    @Test func badValuesKeepTheLastGoodOne() {
        let a = sched()
        let s = store(a)
        s.updateSchedule(a.id, ScheduleEdit(name: "  ", prompt: "\n", spec: "0 9 * *", projectPath: "/no/such/folder"))
        let r = s.schedules[0]
        #expect(r.name == "triage" && r.prompt == "look at PRs" && r.spec == "weekdays 09:00" && r.projectPath == "/tmp")
    }

    @Test func specOnlyMovesTheCursorWhenItChanges() {
        let a = sched()
        let s = store(a)
        let later = a.cursor.addingTimeInterval(600)
        s.updateSchedule(a.id, ScheduleEdit(spec: "weekdays 09:00", catchUp: true), now: later)
        #expect(s.schedules[0].cursor == a.cursor)
        s.updateSchedule(a.id, ScheduleEdit(spec: "every 30m"), now: later)
        #expect(s.schedules[0].cursor == later)
    }

    @Test func resumingCountsFromNow() {
        var a = sched()
        a.enabled = false
        let s = store(a)
        let later = a.cursor.addingTimeInterval(86400)
        s.updateSchedule(a.id, ScheduleEdit(enabled: true), now: later)
        #expect(s.schedules[0].enabled && s.schedules[0].cursor == later)
    }

    @Test func duplicateNamesGetANumber() {
        let a = sched("a"), b = sched("b")
        let s = store(a, b)
        s.updateSchedule(b.id, ScheduleEdit(name: "A"))
        #expect(s.schedules[1].name == "A-2")
        s.updateSchedule(b.id, ScheduleEdit(name: "b"))
        #expect(s.schedules[1].name == "b")
    }

    @Test func unknownScheduleIsReported() {
        #expect(!store().updateSchedule(UUID(), ScheduleEdit(name: "x")))
    }
}
