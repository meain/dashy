import Foundation

extension AgentStore {
    /// Check the schedules every 20 seconds while the app runs. The first pass happens a few seconds after
    /// launch, which is where schedules marked `catchUp` run for a time missed while the app was closed. The
    /// pause gives the user time to log in after a boot before catch-up agents start.
    public func startScheduler(initialDelay: Duration = .seconds(5)) {
        schedulerTask?.cancel()
        schedulerTask = Task { [weak self] in
            try? await Task.sleep(for: initialDelay)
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
    public func runSchedule(_ id: UUID, now: Date = Date(), force: Bool = false) async -> AgentSession? {
        guard let i = schedules.firstIndex(where: { $0.id == id }) else { return nil }
        let sch = schedules[i]
        schedules[i].cursor = now
        if !force, let prev = agent(sch.lastAgentId), prev.state == .working || prev.state == .needsYou || prev.state == .connecting {
            let waiting = prev.state == .needsYou
            let why = "the previous run is still \(waiting ? "waiting for you" : "going")"
            // Tell once per blocked run, not at every tick it keeps blocking.
            let told = sch.events.contains { $0.kind == .skipped && $0.agentId == prev.id && $0.note == why }
            schedules[i].lastResult = "skipped: \(why)"
            schedules[i].log(.skipped, at: now, agent: prev.id, note: why)
            if waiting, !told {
                onScheduleAlert?(id, prev, "\(sch.name): run skipped", "The previous run is still waiting for you. Answer it so the next run can start.")
            }
            return nil
        }
        let f = DateFormatter()
        f.dateFormat = "MMM d HH:mm"
        lastError = nil
        let req = NewAgentRequest(prompt: sch.prompt, projectPath: sch.projectPath, isolation: sch.isolation, mode: sch.mode,
                                  model: sch.model, effort: sch.effort, title: "\(sch.name) · \(f.string(from: now))",
                                  budget: sch.runBudget, provider: sch.providerID.rawValue)
        let s = await create(req, keepSelection: true)
        guard let j = schedules.firstIndex(where: { $0.id == id }) else { return s }
        schedules[j].lastRunAt = now
        if let s {
            s.setScheduleId(id)
            schedules[j].lastAgentId = s.id
            schedules[j].lastResult = "started"
            schedules[j].log(.started, at: now, agent: s.id)
            schedules[j].failStreak = nil
            save()
        } else {
            let why = lastError ?? "couldn't start"
            schedules[j].lastResult = "failed: \(why)"
            schedules[j].log(.failed, at: now, note: why)
            // A manual run reports its error to whoever pressed it; only timer runs notify and count towards a pause.
            if !force { scheduledRunFailed(j, why) }
        }
        return s
    }

    /// Timer runs that fail in a row before the schedule pauses itself.
    public static let schedulePauseAfter = 3

    /// Notify about a failed timer run, and pause the schedule after `schedulePauseAfter` in a row. The pause is the
    /// ordinary one (`enabled = false`), so Resume in the pane or `schedule resume` turns it back on.
    private func scheduledRunFailed(_ j: Int, _ why: String) {
        let streak = (schedules[j].failStreak ?? 0) + 1
        let name = schedules[j].name
        if streak >= Self.schedulePauseAfter {
            schedules[j].enabled = false
            // Start counting again after a resume, so one more failure doesn't pause it straight away.
            schedules[j].failStreak = nil
            schedules[j].lastResult = "failed: \(why) (paused after \(streak) in a row)"
            onScheduleAlert?(schedules[j].id, nil, "\(name): paused",
                             "Paused after \(streak) failed runs in a row. Last error: \(why). Fix it, then resume the schedule.")
        } else {
            schedules[j].failStreak = streak
            onScheduleAlert?(schedules[j].id, nil, "\(name): run failed", why)
        }
        save()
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
        let live = agents.filter { $0.scheduleId == scheduleId }.map {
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
    /// Write a scheduled run's outcome onto its `started` event. Called when a turn ends (`archiving` false)
    /// and when the agent is archived, before it is stopped (`archiving` true). Does nothing for agents no
    /// schedule started.
    public func recordScheduleOutcome(_ s: AgentSession, stop: StopReason? = nil, archiving: Bool = false, now: Date = Date()) {
        guard let sid = s.scheduleId, let i = schedules.firstIndex(where: { $0.id == sid }) else { return }
        var outcome: ScheduleEvent.Outcome
        switch s.state {
        case .needsYou: outcome = .needsYou
        case .error: outcome = .error
        // Archived while still going: it never finished.
        case .working, .connecting: outcome = archiving ? .stopped : .done
        case .unread, .idle, .background:
            if archiving {
                // Settled: what its last turn end said stands (a stopped turn stays stopped).
                outcome = schedules[i].events.last { $0.kind == .started && $0.agentId == s.id }?.outcome ?? .done
            } else {
                outcome = stop == .cancelled ? .stopped : .done
            }
        }
        // A cap that stopped the run says so, whatever state it settled in.
        if s.record.budget?.hit != nil { outcome = .budget }
        // At archive time, keep the turn's end unless the run was cut off mid-turn.
        let cutOff = s.state == .working || s.state == .connecting
        let ended: Date? = archiving && !cutOff ? nil : now
        let cost = s.cost
        schedules[i].recordOutcome(agent: s.id, outcome: outcome, cost: cost > 0 ? cost : nil, endedAt: ended, now: now)
    }

    /// A scheduled run asked for an answer or approval.
    public func noteScheduleAskedYou(_ s: AgentSession) {
        guard let sid = s.scheduleId, let i = schedules.firstIndex(where: { $0.id == sid }) else { return }
        schedules[i].noteAskedYou(agent: s.id)
    }
}

extension AgentStore {
    /// The name of the schedule an agent was started by, if it still exists.
    public func scheduleName(_ id: UUID?) -> String? {
        guard let id else { return nil }
        return schedules.first { $0.id == id }?.name
    }
}
