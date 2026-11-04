import Foundation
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
        guard case .asyncTaskSpawned(let id, _, let type, let desc, let canStop, _, _) = spawn else { Issue.record("not parsed"); return }
        #expect(id == "bbax3" && type == "shell" && desc == "Sleep for 120 seconds" && canStop)
        guard case .asyncTaskState(let sid, let state, _, _) = asyncUpdate("async_task_state_update", ["asyncTaskId": "bbax3", "state": "stopped"])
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

    @Test func backgroundWinsOverUnread() {
        let s = AgentSession.fixture(record: rec(), updates: [spawn], unread: true)
        #expect(s.state == .background)
    }

    @Test func aStateUpdateForAnUnknownTaskIsKept() {
        let s = AgentSession.fixture(record: rec(), updates: [asyncUpdate("async_task_state_update", ["asyncTaskId": "late", "state": "completed"])])
        #expect(s.state == .idle)
        #expect(s.sawAsyncTasks)
    }
}

@Suite struct LogBufferTests {
    @Test func splitsLinesAndHoldsBackTheUnfinishedOne() {
        var b = LogBuffer()
        b.append("one\ntw")
        #expect(b.lines.map(\.text) == ["one"])
        #expect(b.unfinished == "tw")
        b.append("o\nthree\n")
        #expect(b.lines.map(\.text) == ["one", "two", "three"])
        #expect(b.lines.map(\.id) == [1, 2, 3])
        #expect(b.unfinished == nil)
    }

    @Test func stripsEscapesAndKeepsTheLastRedraw() {
        var b = LogBuffer()
        b.append("\u{1B}[31mred text\u{1B}[0m\nprogress 10%\rprogress 100%\n")
        #expect(b.lines.map(\.text) == ["red text", "progress 100%"])
    }

    @Test func guessesLevelsFromWords() {
        var b = LogBuffer()
        b.append("GET /health 200\nWARN slow query\nERROR db: connection reset\nterror alert\n")
        #expect(b.lines.map(\.level) == [.plain, .warning, .error, .plain])
    }

    @Test func dropsTheOldestLinesButKeepsNumbering() {
        var b = LogBuffer(limit: 3)
        b.append((1...5).map { "l\($0)\n" }.joined())
        #expect(b.lines.map(\.text) == ["l3", "l4", "l5"])
        #expect(b.lines.map(\.id) == [3, 4, 5])
        #expect(b.total == 5)
    }

    @Test func readsAppendedBytesAndNoticesTruncation() throws {
        let path = NSTemporaryDirectory() + "dashy-logtail-\(UUID().uuidString).output"
        defer { try? FileManager.default.removeItem(atPath: path) }
        guard case .missing = LogTail.readNew(path: path, from: 0, first: true) else { Issue.record("expected missing"); return }
        try "héllo\n".write(toFile: path, atomically: true, encoding: .utf8)
        guard case .chunk(let a, let next) = LogTail.readNew(path: path, from: 0, first: true) else { Issue.record("expected chunk"); return }
        #expect(a == "héllo\n")
        guard case .unchanged = LogTail.readNew(path: path, from: next, first: false) else { Issue.record("expected unchanged"); return }
        let h = try #require(FileHandle(forWritingAtPath: path))
        try h.seekToEnd()
        try h.write(contentsOf: Data("wörld\n".utf8))
        try h.close()
        guard case .chunk(let b, _) = LogTail.readNew(path: path, from: next, first: false) else { Issue.record("expected chunk"); return }
        #expect(b == "wörld\n")
        try "x\n".write(toFile: path, atomically: true, encoding: .utf8)
        guard case .truncated = LogTail.readNew(path: path, from: next + 20, first: false) else { Issue.record("expected truncated"); return }
    }
}

@MainActor
@Suite struct BackgroundProcessTests {
    @Test func listsFinishedProcessesWithTheirOutputFile() {
        let s = AgentSession.fixture(record: rec(), updates: [
            asyncUpdate("async_task_spawned", ["asyncTaskId": "bbax3", "name": "dev", "taskType": "shell", "description": "make dev-server",
                                               "canStop": true, "outputFilePath": "/tmp/x/bbax3.output"]),
            asyncUpdate("async_task_state_update", ["asyncTaskId": "bbax3", "state": "stopped"]),
        ])
        #expect(s.backgroundTasks.isEmpty)
        let p = s.backgroundProcesses
        #expect(p.count == 1)
        #expect(p[0].id == "bbax3" && !p[0].isLive && p[0].stateLabel == "stopped")
        #expect(p[0].outputFilePath == "/tmp/x/bbax3.output")
        #expect(p[0].endedAt != nil)
    }
}

@MainActor
@Suite struct StoppedSessionBackgroundTests {
    @Test func aStoppedSessionHasNoBackgroundWork() {
        let s = AgentSession.fixture(record: rec(), updates: [asyncUpdate("async_task_spawned", [
            "asyncTaskId": "x1", "name": "Sleep", "taskType": "shell", "canStop": true,
        ])])
        #expect(!s.backgroundTasks.isEmpty)
        s.stop(closing: false)
        #expect(s.backgroundTasks.isEmpty && !s.hasBackgroundWork)
    }
}
