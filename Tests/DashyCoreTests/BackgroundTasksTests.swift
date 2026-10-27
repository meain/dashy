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

private func asyncUpdate(_ kind: String, _ fields: [String: JSONValue]) -> SessionUpdate {
    var v: JSONValue = ["sessionUpdate": .string(kind)]
    for (k, f) in fields { v = v.setting(k, f) }
    return SessionUpdate(json: v)
}

@MainActor
@Suite struct AsyncTaskTests {
    private let spawn = asyncUpdate("async_task_spawned", [
        "asyncTaskId": "bbax3", "name": "Sleep", "taskType": "shell", "description": "Sleep for 120 seconds",
        "canStop": true,
    ])

    @Test func parsesTheAdapterUpdates() {
        guard case .asyncTaskSpawned(let id, _, let type, let desc, let canStop, _) = spawn else { Issue.record("not parsed"); return }
        #expect(id == "bbax3" && type == "shell" && desc == "Sleep for 120 seconds" && canStop)
        guard case .asyncTaskState(let sid, let state, _) = asyncUpdate("async_task_state_update", ["asyncTaskId": "bbax3", "state": "stopped"])
        else { Issue.record("not parsed"); return }
        #expect(sid == "bbax3" && state == "stopped")
    }

    @Test func aRunningShellMakesAnIdleAgentBackground() {
        let s = AgentSession.fixture(record: rec(), updates: [spawn])
        #expect(s.state == .background)
        let item = s.backgroundTasks.first
        #expect(item?.kind == .shell && item?.canStop == true && item?.asyncTaskId == "bbax3")
    }

    @Test func aFinishedShellLeavesTheList() {
        let s = AgentSession.fixture(record: rec(), updates: [
            spawn, asyncUpdate("async_task_state_update", ["asyncTaskId": "bbax3", "state": "stopped"]),
        ])
        #expect(s.state == .idle)
        #expect(s.backgroundTasks.isEmpty)
    }

    @Test func aWorkingAgentStaysWorking() {
        let s = AgentSession.fixture(record: rec(), updates: [spawn], working: true)
        #expect(s.state == .working)
    }

    @Test func unreadWinsOverBackground() {
        let s = AgentSession.fixture(record: rec(), updates: [spawn], unread: true)
        #expect(s.state == .unread)
    }

    @Test func aStateUpdateForAnUnknownTaskIsKept() {
        let s = AgentSession.fixture(record: rec(), updates: [asyncUpdate("async_task_state_update", ["asyncTaskId": "late", "state": "completed"])])
        #expect(s.state == .idle)
        #expect(s.sawAsyncTasks)
    }
}
