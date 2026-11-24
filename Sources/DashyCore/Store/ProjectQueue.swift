import Foundation
import Observation

/// "Send when project is free": a message (or a planned agent's start) waits until no other agent in the same
/// checkout is busy, then goes out. Each checkout has one first-in, first-out queue, released one entry at a
/// time on the main actor, so two waiting agents never start together the way two `dashy-cli wait` scripts do.
///
/// - The checkout is the jj or git root of the agent's folder, so a sub-folder shares its repo's queue and an
///   isolated agent (its own workspace or worktree) has a queue of its own.
/// - Busy: Working, Starting, Needs you or Background, the queued agent itself included, plus the agent just
///   released until its turn has started.
/// - A queue survives a quit, but comes back held (`AfterFree.held`): the turns it waited on were cut short.
extension AgentStore {
    /// "1st", "2nd", "11th": a place in a queue.
    public nonisolated static func ordinal(_ n: Int) -> String {
        let suffix = (11...13).contains(n % 100) ? "th" : [1: "st", 2: "nd", 3: "rd"][n % 10] ?? "th"
        return "\(n)\(suffix)"
    }

    /// The jj or git root of the agent's folder; the folder itself outside a repository. From the filesystem only.
    public func checkoutRoot(_ s: AgentSession) -> String {
        let cwd = s.record.cwd
        if let r = checkoutRoots[cwd] { return r }
        let r = VCSDetector.root(of: cwd)?.root ?? (cwd as NSString).standardizingPath
        checkoutRoots[cwd] = r
        return r
    }

    /// Whether this agent keeps its checkout's queue waiting.
    func isQueueBusy(_ a: AgentSession) -> Bool {
        if starting.contains(a.id) { return true }
        switch a.state {
        case .working, .connecting, .needsYou, .background: return true
        case .error, .unread, .idle: return false
        }
    }

    /// The queued agents of `s`'s checkout, first in line first.
    public func queue(of s: AgentSession) -> [AgentSession] {
        let root = checkoutRoot(s)
        return agents.filter { $0.record.afterFree != nil && checkoutRoot($0) == root }
            .sorted { $0.record.afterFree!.queuedAt < $1.record.afterFree!.queuedAt }
    }

    /// Where a queued agent stands: its place (1 is next) and the agents it waits on now.
    public func queuePlace(_ s: AgentSession) -> (place: Int, waitingOn: [AgentSession])? {
        guard s.record.afterFree != nil else { return nil }
        let q = queue(of: s)
        guard let i = q.firstIndex(where: { $0.id == s.id }) else { return nil }
        let root = checkoutRoot(s)
        let busy = agents.filter { $0.id != s.id && checkoutRoot($0) == root && isQueueBusy($0) }
        return (i + 1, busy)
    }

    /// Queue a message on `s` until its checkout is free. A second one on the same agent joins the first.
    public func sendWhenFree(blocks: [ContentBlock], display: String, to s: AgentSession) {
        if let q = s.record.afterFree, let old = q.text {
            afterFreeBlocks[s.id] = (afterFreeBlocks[s.id] ?? [.text(old)]) + blocks
            s.record.afterFree?.text = old + "\n\n" + display
            s.record.afterFree?.held = nil
        } else {
            afterFreeBlocks[s.id] = blocks
            s.record.afterFree = AfterFree(text: display)
        }
        save()
        pumpQueue()
    }

    /// Queue a planned agent's start until its checkout is free.
    public func startWhenFree(_ s: AgentSession) {
        guard s.record.plannedPrompt != nil, s.record.afterFree == nil else { return }
        s.record.afterFree = AfterFree(text: nil)
        save()
        pumpQueue()
    }

    /// Take an agent out of its queue. Returns the held message (for the draft); nil for a planned start.
    @discardableResult
    public func cancelQueued(_ s: AgentSession) -> String? {
        guard let q = s.record.afterFree else { return nil }
        s.record.afterFree = nil
        afterFreeBlocks[s.id] = nil
        save()
        pumpQueue()
        return q.text
    }

    /// Send a queued message (or start a queued planned agent) now, busy or not.
    public func releaseQueued(_ s: AgentSession) {
        guard let q = s.record.afterFree else { return }
        let root = checkoutRoot(s)
        s.record.afterFree = nil
        let blocks = afterFreeBlocks.removeValue(forKey: s.id)
        if let text = q.text {
            queueReleased[root] = (s.id, Date())
            send(blocks: blocks ?? [.text(text)], display: text, to: s)
        } else if s.record.plannedPrompt != nil, s.status == .notStarted || s.status == .stopped {
            queueReleased[root] = (s.id, Date())
            startPlanned(s)
        }
        save()
    }

    /// Release the first entry of every checkout that is free. Called on each change the watch sees.
    func pumpQueue() {
        // A released agent counts as busy until its turn starts; one that never got there frees the queue
        // after a minute, or at once when it failed or went away.
        queueReleased = queueReleased.filter { _, r in
            guard let a = agents.first(where: { $0.id == r.id }), a.state != .error else { return false }
            return Date().timeIntervalSince(r.at) < 60
        }
        let queued = agents.filter { $0.record.afterFree != nil }
        guard !queued.isEmpty else { return }
        for (root, list) in Dictionary(grouping: queued, by: { checkoutRoot($0) }) {
            guard let head = list.min(by: { $0.record.afterFree!.queuedAt < $1.record.afterFree!.queuedAt }),
                  head.record.afterFree?.isHeld == false, queueReleased[root] == nil,
                  !agents.contains(where: { checkoutRoot($0) == root && isQueueBusy($0) }) else { continue }
            releaseQueued(head)
        }
        watchQueue()
    }

    /// Re-check the queues when any agent's state changes, while something is queued.
    func watchQueue() {
        guard !queueWatchArmed, agents.contains(where: { $0.record.afterFree != nil }) else { return }
        queueWatchArmed = true
        withObservationTracking {
            for a in agents {
                _ = a.state
                _ = a.record.afterFree
            }
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                queueWatchArmed = false
                pumpQueue()
                watchQueue()
            }
        }
    }

    /// The released agent's turn began: it shows as Working from now on.
    func queueTurnStarted(_ s: AgentSession) {
        queueReleased = queueReleased.filter { $0.value.id != s.id }
    }
}
