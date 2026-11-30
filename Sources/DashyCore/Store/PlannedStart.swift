import Foundation

/// A planned agent with a start time. It is hidden like a snoozed agent (so it sits in Snoozed, later in Later) until
/// `startLead` before the time, then shows in Agents with a countdown, and at the time it starts through the project
/// queue (`startWhenFree`), so two late starts in one repo never run together. One that came due while Dashy was
/// closed starts at launch.
extension AgentStore {
    /// How long before its start a planned agent comes out of hiding.
    public nonisolated static let startLead: TimeInterval = 5 * 60

    /// Start a planned agent at `date`. Later than `startLead` from now it is hidden until then; sooner, it shows at once.
    public func setStartTime(_ s: AgentSession, at date: Date, now: Date = Date()) {
        guard s.record.plannedPrompt != nil, s.status == .notStarted || s.status == .stopped, !s.isSubagent else { return }
        s.record.plannedStartAt = date
        let showAt = date.addingTimeInterval(-Self.startLead)
        if showAt > now {
            snooze(s.id, until: .date(showAt))
        } else if s.record.isSnoozed {
            wake(s.id)
        }
        save()
        startSnoozeWatcher()
    }

    /// Forget the start time: the agent waits for you again, and comes back to Agents if it was hidden.
    public func clearStartTime(_ s: AgentSession) {
        guard s.record.plannedStartAt != nil else { return }
        s.record.plannedStartAt = nil
        if s.record.isSnoozed { wake(s.id) }
        save()
    }

    /// Start every planned agent whose time has come, the earliest first. Returns them, for tests.
    @discardableResult
    public func startDuePlanned(now: Date = Date()) -> [AgentSession] {
        let due = agents
            .filter { $0.record.plannedPrompt != nil && ($0.record.plannedStartAt ?? .distantFuture) <= now }
            .sorted { $0.record.plannedStartAt! < $1.record.plannedStartAt! }
        for s in due {
            s.record.plannedStartAt = nil
            if s.record.isSnoozed { wake(s.id) }
            // One with its own workspace has nothing to wait for in the repo's queue.
            if s.record.plannedIsolation != nil { startPlanned(s) } else { startWhenFree(s) }
        }
        if !due.isEmpty { save() }
        return due
    }

    /// The next time a planned agent should start, for the watcher's sleep.
    func nextPlannedStart() -> Date? {
        agents.filter { $0.record.plannedPrompt != nil }.compactMap(\.record.plannedStartAt).min()
    }
}
