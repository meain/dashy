import Testing
@testable import DashyCore

@Suite struct BackgroundTasksTests {
    @Test func subagentStatusFromState() {
        #expect(SubagentStatus(state: "running") == .running)
        #expect(SubagentStatus(state: nil) == .running)
        #expect(SubagentStatus(state: "completed") == .done)
        #expect(SubagentStatus(state: "failed") == .failed)
    }
}
