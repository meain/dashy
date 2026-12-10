import Foundation

/// A card's versions run side by side. Each version is a Claude session of its own; exactly one of the card's
/// `AgentSession`s is in `agents` (the one on screen) and the others that are running live in `versionSessions`,
/// still routed their own traffic by the runtime. Showing another version swaps which one is in `agents`; one that
/// is working, waiting for you or running something in the background is kept (detached), the rest are closed
/// and loaded again from their log when you come back.
///
/// Card-level fields (title, tag, pins, budget, the versions list, compaction marks) have one writer: the session on
/// screen. A detached session reads and writes them through it (`AgentSession.updateCard`).
extension AgentStore {
    // MARK: Detached sessions

    /// What the card's sessions that aren't on screen are doing, in no order.
    public func detachedSessions(of card: UUID) -> [AgentSession] {
        versionSessions[card].map { Array($0.values) } ?? []
    }

    /// A version's activity: the card's session when it is on screen, else the detached one; nil when it isn't running.
    public func activity(of versionId: String, in card: AgentSession) -> VersionActivity? {
        if card.ownVersion?.id == versionId { return card.activity }
        return versionSessions[card.id]?[versionId]?.activity
    }

    /// What every version of the card is doing, most urgent first, for the header icon.
    public func versionsActivity(of card: AgentSession) -> VersionActivity {
        VersionActivity.combined(detachedSessions(of: card.id).map(\.activity))
    }

    /// Put a prepared session in the side table (snapshot fixtures).
    public func installDetachedForFixture(_ s: AgentSession, version: String) {
        markDetached(s)
        versionSessions[s.id, default: [:]][version] = s
    }

    func markDetached(_ s: AgentSession) {
        let id = s.id
        s.cardRecordProvider = { [weak self] in self?.agent(id)?.record }
        s.cardUpdater = { [weak self] body in self?.agent(id)?.updateCard(body) }
    }

    func markOnScreen(_ s: AgentSession) {
        s.cardRecordProvider = nil
        s.cardUpdater = nil
    }

    /// Stop and forget the card's detached sessions (the card was archived).
    func dropVersionSessions(of card: UUID) {
        for d in versionSessions[card]?.values ?? [:].values { d.stop(closing: true) }
        versionSessions[card] = nil
    }

    func otherVersionsCost(of s: AgentSession?) -> Double {
        guard let s else { return 0 }
        let detached = versionSessions[s.id] ?? [:]
        let onScreen = agent(s.id)
        var total = 0.0
        for d in detached.values where d !== s { total += d.cost }
        if let onScreen, onScreen !== s { total += onScreen.cost }
        var live = Set(detached.values.compactMap(\.sessionId))
        if let sid = s.sessionId { live.insert(sid) }
        if let sid = onScreen?.sessionId { live.insert(sid) }
        total += (onScreen ?? s).record.savedCostOfOtherVersions(excluding: live)
        return total
    }

    // MARK: Swapping

    /// Put `incoming` on screen for its card in place of `outgoing`. The outgoing session is kept running when
    /// `keepOutgoing` is set (a detached version), else closed.
    func putOnScreen(_ incoming: AgentSession, replacing outgoing: AgentSession, keepOutgoing: Bool) {
        guard incoming !== outgoing, let i = agents.firstIndex(where: { $0 === outgoing }) else { return }
        let card = outgoing.id
        outgoing.record.ensureCurrentVersion()
        let leaving = outgoing.record.currentVersion
        outgoing.record.noteLeavingCurrentVersion(turns: outgoing.entries.filter { $0.kind == .user }.count, cost: outgoing.cost)
        incoming.record = incoming.record.takingCardFields(from: outgoing.record)
        markOnScreen(incoming)
        wire(incoming)
        if let vid = incoming.ownVersion?.id {
            versionSessions[card]?[vid] = nil
            if versionSessions[card]?.isEmpty == true { versionSessions[card] = nil }
        }
        agents[i] = incoming
        if keepOutgoing, let vid = leaving?.id {
            markDetached(outgoing)
            versionSessions[card, default: [:]][vid] = outgoing
        } else {
            outgoing.stop(closing: true)
        }
        incoming.markRead()
        onForegroundSwap?(outgoing, incoming)
        save()
    }

    // MARK: Branching

    /// A new version of the card, as a new session: forked from the saved conversation (or fresh when nothing precedes
    /// the cut), loaded off screen, then put on screen. The version you leave is recorded and, if it is busy, keeps
    /// running. Nothing about it is stopped, so this works while the agent is working.
    @discardableResult
    func branch(_ f: AgentSession, plan: AgentSession.BranchPlan) async throws -> AgentSession {
        guard let old = f.record.sessionId, f.status == .ready else {
            throw ACPError(code: ACPError.invalidParams, message: "Can't branch right now")
        }
        let rt = try await ensureHost(f.record.providerID)
        f.setBranching(true)
        defer { f.setBranching(false) }
        var r = f.record
        r.cost = nil
        r.turnCosts = nil
        r.turnSnapshots = [:]
        r.pendingSummary = nil
        if let fp = plan.forkPoint {
            let tools = await rt.sessionTools(for: f)
            let forked = try await rt.client.forkSession(id: old, cwd: f.record.cwd, messageId: fp, title: f.record.title, tools: tools,
                                                    claudeExtensions: rt.provider.features.claudeExtensions)
            // The adapter opens the copy; close it so the normal resume path can load it into the new session object.
            rt.closeSession(forked.sessionId, subagents: [])
            await rt.awaitClosed(forked.sessionId)
            r.sessionId = forked.sessionId
        } else {
            r.sessionId = nil
        }
        let n = makeSession(r)
        n.adoptsSessionTitle = false
        await start(n, initialPrompt: nil, effort: nil)
        guard n.status == .ready, let newId = n.record.sessionId else {
            var why = "it didn't start"
            if case .failed(let m) = n.status { why = m }
            n.stop(closing: true)
            throw ACPError(code: ACPError.internalError, message: "Couldn't start the new version: \(why)")
        }
        n.syncTurnFromTranscript()
        // A rewind or an edit replaces the version: the new session takes its place and the cut one becomes its fork.
        let replaces = plan.kind == .rewind || plan.kind == .edit
        if replaces {
            f.record.recordReplacement(from: old, to: newId, kind: plan.kind, leavingTurns: plan.leavingTurns)
        } else {
            let forkName = f.claudeForkName(for: plan.kind)
            f.record.recordBranch(from: old, to: newId, kind: plan.kind, leavingTurns: plan.leavingTurns,
                                  label: forkName, labelSource: forkName == nil ? nil : .fixed)
        }
        putOnScreen(n, replacing: f, keepOutgoing: !replaces && f.isActiveForParallel)
        return n
    }

    /// Go back to an earlier message as a new version of the card (see `AgentSession.branchPlan`), resuming the
    /// agent first if it isn't running. Returns the text of your message that was cut, for the box. Look the card up
    /// again afterwards: a different session is on screen now.
    public func rewind(_ s: AgentSession, at entryId: String, kind: AgentVersion.Kind? = nil) async throws -> String? {
        let f = agent(s.id) ?? s
        let entry = try await startedEntry(f, entryId)
        let plan = try f.branchPlan(at: entry, kind: kind)
        try await branch(f, plan: plan)
        return plan.cutText
    }

    /// A new version at the end of the conversation: the same history, a line of its own.
    public func branchAtEnd(_ s: AgentSession) async throws {
        let f = agent(s.id) ?? s
        if f.status == .notStarted || f.status == .stopped { await start(f, initialPrompt: nil, effort: nil) }
        try await branch(f, plan: try f.branchPlan(at: nil))
    }

    /// Replace everything after an agent message with a summary the agent writes: the agent writes it here, the
    /// card branches at the message and the summary goes on the new version. The full conversation stays as a version.
    public func summarize(_ s: AgentSession, from entryId: String) async throws {
        let f = agent(s.id) ?? s
        let entry = try await startedEntry(f, entryId)
        let (reply, users) = try await f.requestSummary(from: entry)
        let n = try await branch(f, plan: try f.branchPlan(at: entry, kind: .summary))
        n.applySummary(reply: reply, userMessages: users)
    }

    // MARK: Switching

    /// Show another version of the card. A version that is running is put back on screen as it is; one that isn't
    /// is loaded from its session log (starting the agent first when it is paused). The one you leave keeps running
    /// if it is busy.
    public func switchVersion(_ s: AgentSession, id: String) async throws {
        let f = agent(s.id) ?? s
        if let reason = f.switchBlockedReason(id) { throw ACPError(code: ACPError.invalidParams, message: reason) }
        guard let v = f.record.versions?.first(where: { $0.id == id }) else { return }
        let keep = f.isActiveForParallel
        if let d = versionSessions[f.id]?[id] {
            putOnScreen(d, replacing: f, keepOutgoing: keep)
            return
        }
        // Claude's session log is the only record dashy can check; another provider's loads or fails on its own.
        guard !f.features.sessionLog || SessionLog.file(sessionId: v.sessionId, cwd: f.record.cwd) != nil else {
            f.updateCard { $0.updateVersion(id) { $0.gone = true } }
            throw ACPError(code: ACPError.invalidParams, message: "Claude Code no longer has that version's session log, so it can't be opened")
        }
        f.setBranching(true)
        defer { f.setBranching(false) }
        var r = f.record
        r.sessionId = v.sessionId
        r.cost = v.cost
        r.turnCosts = nil
        r.turnSnapshots = [:]
        r.pendingSummary = nil
        let n = makeSession(r)
        n.adoptsSessionTitle = false
        await start(n, initialPrompt: nil, effort: nil)
        guard n.status == .ready else {
            f.updateCard { $0.updateVersion(id) { $0.gone = true } }
            n.stop(closing: true)
            throw ACPError(code: ACPError.invalidParams, message: "That version couldn't be loaded, so it was marked as unavailable")
        }
        n.syncTurnFromTranscript()
        putOnScreen(n, replacing: f, keepOutgoing: keep)
    }

    // MARK: Compaction undo and redo

    /// Undo a compaction (the latest one when `id` is nil): a new version with the full history from before it, the
    /// compacted one kept next to it. Resumes the agent first if it isn't running.
    public func undoCompaction(_ s: AgentSession, id: String? = nil) async throws {
        let f = agent(s.id) ?? s
        if f.status == .notStarted || f.status == .stopped { await start(f, initialPrompt: nil, effort: nil) }
        guard let id = id ?? f.cardRecord.compactions?.last(where: { $0.canUndo })?.id else {
            throw ACPError(code: ACPError.invalidParams, message: "No compaction to undo")
        }
        guard f.canUndoCompaction(id), let mark = f.compactionMark(id), let forkPoint = mark.lastMessageId else {
            throw ACPError(code: ACPError.invalidParams, message: "Can't undo this compaction right now")
        }
        let old = f.record.sessionId
        let plan = AgentSession.BranchPlan(forkPoint: forkPoint, leavingTurns: f.entries.filter { $0.kind == .user }.count,
                                           kind: .compaction, cutText: nil)
        let n = try await branch(f, plan: plan)
        let restored = n.record.sessionId
        let turn = n.turn
        // Compactions before this one now live in the restored session.
        n.updateCard { r in
            r.compactions = r.compactions?.map { m in
                var m = m
                if m.id == id { m.restoredSessionId = restored; m.restoredAtTurn = turn }
                else if m.sessionId == old, m.at < mark.at { m.sessionId = restored ?? m.sessionId }
                return m
            }
        }
        n.appendRestoredRow(for: id)
    }

    /// Redo the compaction that was just undone: back to the compacted version.
    public func redoCompaction(_ s: AgentSession, id: String? = nil) async throws {
        let f = agent(s.id) ?? s
        guard let id = id ?? f.cardRecord.compactions?.last(where: \.isRestored)?.id else {
            throw ACPError(code: ACPError.invalidParams, message: "No undone compaction to redo")
        }
        guard f.canRedoCompaction(id), let mark = f.compactionMark(id),
              let version = f.cardRecord.versions?.first(where: { $0.sessionId == mark.sessionId })
        else { throw ACPError(code: ACPError.invalidParams, message: "Can't redo this compaction right now") }
        let current = f.record.sessionId
        try await switchVersion(f, id: version.id)
        guard let n = agent(f.id) else { return }
        let target = mark.sessionId
        n.updateCard { r in
            r.compactions = r.compactions?.map { m in
                var m = m
                if m.id == id { m.restoredSessionId = nil; m.restoredAtTurn = nil }
                else if m.sessionId == current, m.at < mark.at { m.sessionId = target }
                return m
            }
        }
    }
}
