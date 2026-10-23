import Foundation

extension AgentStore {
    /// Check the schedules every 20 seconds while the app runs. The first pass happens right away, which is
    /// where schedules marked `catchUp` run for a time missed while the app was closed.
    public func startScheduler() {
        schedulerTask?.cancel()
        schedulerTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.runDueSchedules()
                try? await Task.sleep(for: .seconds(20))
            }
        }
    }

    /// A run later than this after its time counts as missed (the app was closed or asleep).
    static let scheduleGrace: TimeInterval = 5 * 60

    /// Start every schedule that is due. Returns the agents it started.
    @discardableResult
    public func runDueSchedules(now: Date = Date()) async -> [AgentSession] {
        var started: [AgentSession] = []
        for id in schedules.map(\.id) {
            guard let i = schedules.firstIndex(where: { $0.id == id }), schedules[i].enabled,
                  let due = schedules[i].nextRun(), due <= now else { continue }
            if now.timeIntervalSince(due) > Self.scheduleGrace, !schedules[i].catchUp {
                schedules[i].cursor = now
                let why = "Dashy wasn't running at \(Self.clock(due))"
                schedules[i].lastResult = "skipped: \(why)"
                schedules[i].log(.skipped, at: due, note: why)
                continue
            }
            if let s = await runSchedule(id, now: now) { started.append(s) }
        }
        return started
    }

    private static func clock(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "EEE HH:mm"
        return f.string(from: d)
    }

    /// Start one schedule's agent now, unless its previous run is still going.
    @discardableResult
    public func runSchedule(_ id: UUID, now: Date = Date(), force: Bool = false, modeOverride: String? = nil) async -> AgentSession? {
        guard let i = schedules.firstIndex(where: { $0.id == id }) else { return nil }
        let sch = schedules[i]
        schedules[i].cursor = now
        if !force, let prev = agent(sch.lastAgentId), prev.state == .working || prev.state == .needsYou || prev.state == .connecting {
            let why = "the previous run is still \(prev.state == .needsYou ? "waiting for you" : "going")"
            schedules[i].lastResult = "skipped: \(why)"
            schedules[i].log(.skipped, at: now, note: why)
            return nil
        }
        let f = DateFormatter()
        f.dateFormat = "MMM d HH:mm"
        let before = selectedId
        lastError = nil
        let req = NewAgentRequest(prompt: sch.prompt, projectPath: sch.projectPath, isolation: sch.isolation, mode: modeOverride ?? sch.mode,
                                  model: sch.model, effort: sch.effort, title: "\(sch.name) · \(f.string(from: now))")
        let s = await create(req)
        if before != nil, agent(before) != nil { selectedId = before }
        guard let j = schedules.firstIndex(where: { $0.id == id }) else { return s }
        schedules[j].lastRunAt = now
        if let s {
            s.record.scheduleId = id
            schedules[j].lastAgentId = s.id
            schedules[j].lastResult = "started"
            schedules[j].log(.started, at: now, agent: s.id)
            save()
        } else {
            let why = lastError ?? "couldn't start"
            schedules[j].lastResult = "failed: \(why)"
            schedules[j].log(.failed, at: now, note: why)
        }
        return s
    }
}

/// One run of a schedule: the agent it started, whether still active or archived.
public struct ScheduleRun: Identifiable, Sendable {
    public var id: UUID
    public var title: String
    /// `AgentState` label for active agents, "Archived" otherwise.
    public var state: String
    public var startedAt: Date
    public var cost: Double
    public var archived: Bool
}

extension AgentStore {
    /// Every agent a schedule has started that Dashy still has (active or archived), newest first.
    /// Deleting an archived agent removes it from this history.
    public func runs(of scheduleId: UUID) -> [ScheduleRun] {
        let live = agents.filter { $0.record.scheduleId == scheduleId }.map {
            ScheduleRun(id: $0.id, title: $0.title, state: ControlHandler.stateName($0), startedAt: $0.record.createdAt,
                        cost: $0.cost, archived: false)
        }
        let old = archived.filter { $0.scheduleId == scheduleId }.map {
            ScheduleRun(id: $0.id, title: $0.title, state: "archived", startedAt: $0.createdAt, cost: $0.cost ?? 0, archived: true)
        }
        return (live + old).sorted { $0.startedAt > $1.startedAt }
    }
}

extension AgentStore {
    /// The name of the schedule an agent was started by, if it still exists.
    public func scheduleName(_ id: UUID?) -> String? {
        guard let id else { return nil }
        return schedules.first { $0.id == id }?.name
    }
}
