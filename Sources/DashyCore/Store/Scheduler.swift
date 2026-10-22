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
                schedules[i].lastResult = "skipped: Dashy wasn't running at \(Self.clock(due))"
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
    public func runSchedule(_ id: UUID, now: Date = Date(), force: Bool = false) async -> AgentSession? {
        guard let i = schedules.firstIndex(where: { $0.id == id }) else { return nil }
        let sch = schedules[i]
        schedules[i].cursor = now
        if !force, let prev = agent(sch.lastAgentId), prev.state == .working || prev.state == .needsYou || prev.state == .connecting {
            schedules[i].lastResult = "skipped: the previous run is still \(prev.state == .needsYou ? "waiting for you" : "going")"
            return nil
        }
        let f = DateFormatter()
        f.dateFormat = "MMM d HH:mm"
        let before = selectedId
        lastError = nil
        let req = NewAgentRequest(prompt: sch.prompt, projectPath: sch.projectPath, isolation: sch.isolation, mode: sch.mode,
                                  model: sch.model, effort: sch.effort, title: "\(sch.name) · \(f.string(from: now))")
        let s = await create(req)
        if before != nil, agent(before) != nil { selectedId = before }
        guard let j = schedules.firstIndex(where: { $0.id == id }) else { return s }
        schedules[j].lastRunAt = now
        if let s {
            s.record.scheduleId = id
            schedules[j].lastAgentId = s.id
            schedules[j].lastResult = "started"
            save()
        } else {
            schedules[j].lastResult = "failed: \(lastError ?? "couldn't start")"
        }
        return s
    }
}
