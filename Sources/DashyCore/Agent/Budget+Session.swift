import Foundation

/// Budget enforcement for one agent. Dollars are checked each time the adapter reports usage (after a model
/// cycle), so a run can overshoot by one cycle; time is checked by a timer while the agent works and cancels the
/// turn at the next tick. Both are soft: nothing kills a tool call that is already running.
extension AgentSession {
    /// Seconds of work so far: finished turns plus the one running now.
    public var workSeconds: Double {
        (record.workSeconds ?? 0) + (turnStartedAt.map { max(0, Date().timeIntervalSince($0)) } ?? 0)
    }

    /// Where the agent stands against its budget; nil without one.
    public var budgetReading: AgentBudget.Reading? {
        cardRecord.budget?.reading(spent: totalCost, workSeconds: workSeconds)
    }

    /// At 80% of a cap or past it.
    public var isNearBudget: Bool { (budgetReading?.level ?? .ok) >= .warn }

    /// Add the finished turn's time to the record. Call before `turnStartedAt` is cleared.
    func foldWorkTime() {
        guard let start = turnStartedAt else { return }
        record.workSeconds = (record.workSeconds ?? 0) + max(0, Date().timeIntervalSince(start))
    }

    /// Set, change or (with nil or an empty budget) clear the cap. A new cap starts armed, whatever tripped before.
    public func setBudget(_ b: AgentBudget?) {
        guard !isSubagent else { return }
        if let b, !b.isEmpty {
            var nb = b
            nb.hit = nil
            record.budget = nb
        } else {
            record.budget = nil
        }
        onRecordChange?(self)
        ensureBudgetTimer()
        checkBudget()
    }

    /// Raise the caps by the given amounts (the "+ $5" and "+ 10m" buttons). Only a limit that is set grows.
    public func raiseBudget(usd: Double? = nil, minutes: Int? = nil) {
        guard var b = record.budget else { return }
        if let usd, let u = b.usd { b.usd = u + usd }
        if let minutes, let m = b.minutes { b.minutes = m + minutes }
        // Still over after the raise (it was over by more): grant the step on top of what is spent instead.
        if b.reading(spent: cost, workSeconds: workSeconds)?.level == .tripped { b.rearm(spent: cost, workSeconds: workSeconds) }
        b.hit = nil
        record.budget = b
        onRecordChange?(self)
        ensureBudgetTimer()
    }

    /// A message to an agent whose cap is reached continues it: each reached cap grows by its allowance.
    func rearmBudgetIfTripped() {
        guard var b = record.budget, b.reading(spent: cost, workSeconds: workSeconds)?.level == .tripped else { return }
        b.rearm(spent: cost, workSeconds: workSeconds)
        record.budget = b
    }

    /// Stop the run if a cap is reached. Fires once: `hit` stays set until the cap is raised or re-armed.
    func checkBudget() {
        guard !isSubagent, !isReplaying, !buildingFixture, var b = cardRecord.budget, b.hit == nil,
              let r = b.reading(spent: totalCost, workSeconds: workSeconds), r.level == .tripped, isWorking else { return }
        let text = b.hitText(spent: totalCost, workSeconds: workSeconds)
        b.hit = text
        let tripped = b
        updateCard { $0.budget = tripped }
        cancel()
        appendEntry(TranscriptEntry(kind: .notice(severity: "warning"), text: "Budget reached: \(text). The run was stopped.", turn: turn))
        onRecordChange?(self)
        onBudgetTrip?(self, text)
    }

    /// Keep a timer running while an agent with a time cap works; it ends by itself when the work does.
    func ensureBudgetTimer() {
        guard record.budget?.minutes != nil, isWorking, budgetTimer == nil else { return }
        budgetTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, !Task.isCancelled else { return }
                self.checkBudget()
                if !self.isWorking || self.record.budget?.minutes == nil {
                    self.budgetTimer = nil
                    return
                }
            }
        }
    }
}
