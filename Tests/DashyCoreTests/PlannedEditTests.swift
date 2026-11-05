import Foundation
import Testing
@testable import DashyCore

@MainActor
private func planned() -> (AgentStore, AgentSession) {
    let store = AgentStore(persistence: nil)
    var record = AgentRecord(title: "Fix flaky test", cwd: "/tmp/x", projectPath: "/tmp/x", model: "sonnet", mode: "auto")
    record.plannedPrompt = "original prompt"
    record.plannedEffort = "high"
    let s = AgentSession(record: record)
    store.load(fixtures: [s])
    return (store, s)
}

@Suite(.serialized) @MainActor struct PlannedEditTests {
    @Test func editsEveryField() {
        let (store, s) = planned()
        store.updatePlanned(s, title: "  New title ", prompt: "  new prompt\n", model: "opus", mode: "plan", effort: "low")
        #expect(s.record.title == "New title")
        #expect(s.record.plannedPrompt == "new prompt")
        #expect(s.record.model == "opus" && s.record.mode == "plan" && s.record.plannedEffort == "low")
    }

    @Test func touchesOnlyWhatIsPassed() {
        let (store, s) = planned()
        store.updatePlanned(s, model: "haiku")
        #expect(s.record.model == "haiku")
        #expect(s.record.title == "Fix flaky test" && s.record.plannedPrompt == "original prompt")
        #expect(s.record.mode == "auto" && s.record.plannedEffort == "high")
    }

    @Test func blankPromptAndTitleAreIgnored() {
        let (store, s) = planned()
        store.updatePlanned(s, title: "   ", prompt: "\n  ")
        #expect(s.record.title == "Fix flaky test" && s.record.plannedPrompt == "original prompt")
    }

    @Test func defaultEffortClearsIt() {
        let (store, s) = planned()
        store.updatePlanned(s, effort: "default")
        #expect(s.record.plannedEffort == nil)
    }

    @Test func startedAgentIsLeftAlone() {
        let (store, s) = planned()
        s.record.plannedPrompt = nil
        store.updatePlanned(s, title: "x", prompt: "y", model: "opus")
        #expect(s.record.title == "Fix flaky test" && s.record.plannedPrompt == nil && s.record.model == "sonnet")
    }
}
