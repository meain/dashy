import Foundation
import os

private let log = Logger(subsystem: "dev.meain.dashy", category: "idle-compaction")

extension AgentStore {
    /// Check every 30 seconds whether an idle agent's prompt cache is about to expire (see `IdleCompaction`).
    public func startIdleCompaction() {
        idleCompactionTask?.cancel()
        idleCompactionTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                self?.idleCompactionTick()
            }
        }
    }

    /// Compact every agent whose time has come. Returns them, for tests.
    @discardableResult
    public func idleCompactionTick(now: Date = Date()) -> [AgentSession] {
        var fired: [AgentSession] = []
        for s in agents where !s.isSubagent {
            guard s.idleCompactionVerdict(now: now) == .fire else { continue }
            // One try per idle period, whether or not it works.
            s.noteIdleAttempt()
            guard s.compact(trigger: .idle) else { continue }
            log.info("compacting \(s.title, privacy: .public), context \(s.usage?.used ?? 0), cache \(Int(s.cacheTTL ?? 0))s")
            fired.append(s)
        }
        return fired
    }

    /// Read the cache lifetime and the time of the last response from the session log, off the main thread.
    func refreshCacheClock(_ s: AgentSession) {
        guard let sid = s.record.sessionId, !s.isSubagent, s.features.idleCompaction else { return }
        let cwd = s.record.cwd
        Task.detached(priority: .utility) {
            guard let clock = SessionLog.cacheClock(sessionId: sid, cwd: cwd) else { return }
            await MainActor.run { if s.record.sessionId == sid { s.setCacheClock(clock) } }
        }
    }
}
