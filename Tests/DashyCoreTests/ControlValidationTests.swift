import Foundation
import Testing
@testable import DashyCore

private func date(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

/// A plain file in /tmp, to check a file isn't taken for a project folder.
private func tempFile() -> String {
    let p = "/tmp/dashy-notadir-\(UUID().uuidString.prefix(8))"
    FileManager.default.createFile(atPath: p, contents: Data("x".utf8))
    return p
}

@Suite(.serialized) @MainActor struct ControlValidationTests {
    @Test func optionsAreCheckedAgainstTheLinkLists() throws {
        #expect(try ControlHandler.option("model", ["model": "opus"]) == "opus")
        #expect(try ControlHandler.option("mode", ["mode": "acceptEdits"]) == "acceptEdits")
        #expect(try ControlHandler.option("effort", ["effort": "xhigh"]) == "xhigh")
        #expect(try ControlHandler.option("model", [:]) == nil)
        do {
            _ = try ControlHandler.option("model", ["model": "opuss"])
            Issue.record("expected an unknown-model error")
        } catch let e as ControlError {
            #expect(e.message.contains("opuss") && e.message.contains("haiku") && e.message.contains("sonnet"))
        }
        #expect(throws: ControlError.self) { try ControlHandler.option("mode", ["mode": "yolo"]) }
        #expect(throws: ControlError.self) { try ControlHandler.option("effort", ["effort": "huge"]) }
    }

    @Test func startRejectsBadOptionsAndFileProjects() async throws {
        let store = AgentStore(persistence: nil)
        let h = ControlHandler(store: store)
        await #expect(throws: ControlError.self) { _ = try await h.handle("start", ["prompt": "x", "project": "/tmp", "model": "opuss"]) }
        await #expect(throws: ControlError.self) { _ = try await h.handle("start", ["prompt": "x", "project": "/tmp", "mode": "nope"]) }
        await #expect(throws: ControlError.self) { _ = try await h.handle("start", ["prompt": "x", "project": "/tmp", "effort": "nope"]) }
        let file = tempFile()
        defer { try? FileManager.default.removeItem(atPath: file) }
        do {
            _ = try await h.handle("start", ["prompt": "x", "project": .string(file)])
            Issue.record("expected a no-such-directory error")
        } catch let e as ControlError {
            #expect(e.message.contains("No such directory"))
        }
        #expect(store.agents.isEmpty)
    }

    @Test func scheduleAddAndEditValidate() async throws {
        let store = AgentStore(persistence: nil)
        let h = ControlHandler(store: store)
        let file = tempFile()
        defer { try? FileManager.default.removeItem(atPath: file) }
        await #expect(throws: ControlError.self) {
            _ = try await h.handle("schedule.add", ["name": "a", "prompt": "p", "project": "/tmp", "when": "hourly", "model": "opuss"])
        }
        await #expect(throws: ControlError.self) {
            _ = try await h.handle("schedule.add", ["name": "a", "prompt": "p", "project": .string(file), "when": "hourly"])
        }
        #expect(store.schedules.isEmpty)
        _ = try await h.handle("schedule.add", ["name": "a", "prompt": "p", "project": "/tmp", "when": "hourly", "model": "sonnet", "effort": "default"])
        #expect(store.schedules[0].model == "sonnet" && store.schedules[0].effort == nil)
        await #expect(throws: ControlError.self) { _ = try await h.handle("schedule.edit", ["name": "a", "mode": "bogus"]) }
        await #expect(throws: ControlError.self) { _ = try await h.handle("schedule.edit", ["name": "a", "project": .string(file)]) }
        #expect(store.schedules[0].mode == nil && store.schedules[0].projectPath == "/tmp")
        _ = try await h.handle("schedule.edit", ["name": "a", "model": "default", "mode": "plan"])
        #expect(store.schedules[0].model == nil && store.schedules[0].mode == "plan")
    }
}

@Suite(.serialized) @MainActor struct SchedulerAlertTests {
    /// A due timer run whose project doesn't exist fails to start every time.
    private func broken(_ now: Date) -> Schedule {
        Schedule(name: "broken", prompt: "p", projectPath: "/nonexistent-dir", spec: "every 1h", isolation: .jjWorkspace, now: now)
    }

    @Test func failedRunsNotifyAndPauseAfterThree() async {
        let store = AgentStore(persistence: nil)
        let now = date("2026-10-22T00:00:00Z")
        store.schedules = [broken(now)]
        var alerts: [(String, String)] = []
        store.onScheduleAlert = { sid, s, title, body in
            #expect(sid == store.schedules[0].id && s == nil)
            alerts.append((title, body))
        }
        for k in 1...2 { _ = await store.runDueSchedules(now: now.addingTimeInterval(Double(k) * 3600 + 30)) }
        #expect(alerts.count == 2 && alerts.allSatisfy { $0.0 == "broken: run failed" })
        #expect(store.schedules[0].enabled && store.schedules[0].failStreak == 2)

        _ = await store.runDueSchedules(now: now.addingTimeInterval(3 * 3600 + 30))
        #expect(alerts.count == 3 && alerts[2].0 == "broken: paused" && alerts[2].1.contains("3 failed runs in a row"))
        #expect(!store.schedules[0].enabled && store.schedules[0].failStreak == nil)
        #expect(store.schedules[0].lastResult?.hasPrefix("failed") == true)

        // Paused: nothing more runs or notifies.
        _ = await store.runDueSchedules(now: now.addingTimeInterval(4 * 3600 + 30))
        #expect(alerts.count == 3)

        // Resuming the ordinary way brings it back, and the count starts over: one more failure doesn't re-pause.
        let resumedAt = now.addingTimeInterval(5 * 3600)
        store.updateSchedule(store.schedules[0].id, ScheduleEdit(enabled: true), now: resumedAt)
        _ = await store.runDueSchedules(now: resumedAt.addingTimeInterval(3600 + 30))
        #expect(store.schedules[0].enabled && store.schedules[0].failStreak == 1)
        #expect(alerts.last?.0 == "broken: run failed")
    }

    @Test func manualRunFailureNeitherNotifiesNorCounts() async {
        let store = AgentStore(persistence: nil)
        let now = date("2026-10-22T00:00:00Z")
        store.schedules = [broken(now)]
        var alerts = 0
        store.onScheduleAlert = { _, _, _, _ in alerts += 1 }
        for _ in 0..<4 { _ = await store.runSchedule(store.schedules[0].id, now: now, force: true) }
        #expect(alerts == 0 && store.schedules[0].enabled && store.schedules[0].failStreak == nil)
        #expect(store.schedules[0].events.map(\.kind) == [.failed, .failed, .failed, .failed])
    }

    @Test func skipBehindAWaitingRunNotifiesOnce() async {
        let store = AgentStore(persistence: nil)
        let now = date("2026-10-22T00:00:00Z")
        let prev = AgentSession(record: AgentRecord(title: "broken · earlier", cwd: "/tmp", projectPath: "/tmp"))
        store.load(fixtures: [prev])
        var sch = broken(now)
        sch.lastAgentId = prev.id
        store.schedules = [sch]
        prev.addFixturePending(.url(message: "Sign in", url: "https://example.com"))
        #expect(prev.state == .needsYou)
        var alerts: [(AgentSession?, String)] = []
        store.onScheduleAlert = { _, s, title, _ in alerts.append((s, title)) }
        for k in 1...3 { _ = await store.runDueSchedules(now: now.addingTimeInterval(Double(k) * 3600 + 30)) }
        #expect(store.schedules[0].events.map(\.kind) == [.skipped, .skipped, .skipped])
        #expect(alerts.count == 1 && alerts[0].0 === prev && alerts[0].1 == "broken: run skipped")
    }
}

@MainActor
@Suite struct ProviderControlTests {
    @Test func providerArgIsCheckedAgainstSettings() throws {
        var s = AppSettings()
        #expect(try ControlHandler.provider(["x": 1], s) == nil)
        #expect(try ControlHandler.provider(["provider": "claude"], s) == .claude)
        #expect(throws: ControlError.self) { try ControlHandler.provider(["provider": "opencode"], s) }
        #expect(throws: ControlError.self) { try ControlHandler.provider(["provider": "nope"], s) }
        s.updateConfig(.opencode) { $0.enabled = true }
        #expect(try ControlHandler.provider(["provider": "opencode"], s) == .opencode)
    }

    @Test func optionsAreCheckedAgainstTheProvider() throws {
        let o = AgentOptions(file: nil)
        // Nothing reported yet: another provider's model is taken as given, an effort it doesn't have is refused.
        #expect(try ControlHandler.option("model", ["model": "openai/gpt-5.5"], options: o, provider: .opencode) == "openai/gpt-5.5")
        o.absorb([SessionConfigOption(json: ["id": "model", "name": "m", "category": "model", "currentValue": "a/b",
                                             "options": [["value": "a/b", "name": "A"]]])!], provider: .opencode)
        #expect(throws: ControlError.self) { try ControlHandler.option("model", ["model": "sonnet"], options: o, provider: .opencode) }
        #expect(try ControlHandler.option("model", ["model": "a/b"], options: o, provider: .opencode) == "a/b")
        #expect(throws: ControlError.self) { try ControlHandler.option("effort", ["effort": "high"], options: o, provider: .opencode) }
        #expect(try ControlHandler.option("model", ["model": "sonnet"], options: o) == "sonnet")
    }

    @Test func linksCarryTheProviderAndSkipClaudeValueChecks() throws {
        let l = LinkNew(prompt: "p", mode: "build", model: "openai/gpt-5.5", provider: "opencode")
        let url = try LinkRouter.url(for: .new(l))
        #expect(try LinkRouter.parse(url) == .new(l))
        #expect(throws: LinkError.self) { _ = try LinkRouter.url(for: .new(LinkNew(prompt: "p", model: "openai/gpt-5.5"))) }
    }
}
