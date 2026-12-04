import Foundation

/// What the small compaction chip on an agent card says: the idle countdown, "compacting", then
/// "compacted · Undo" (or "restored · Redo") until the next message. Shared by the Mac card and the phone's card.
public enum CompactionChipState: Equatable, Sendable {
    case compacting
    /// Idle compaction will run at this time (the card shows a countdown in its last `IdleCompaction.countdownWindow`).
    case soon(at: Date)
    case undo(id: String)
    case redo(id: String)
}

extension AgentSession {
    /// The chip for this agent now, or nil. `window` is how close to the idle compaction the countdown starts
    /// (nil: whenever it is scheduled, for a client that counts down on its own clock). Needs the countdown setting.
    @MainActor
    public func compactionChip(now: Date = Date(), window: TimeInterval? = IdleCompaction.countdownWindow) -> CompactionChipState? {
        if isCompacting { return .compacting }
        let card = cardRecord
        if let mark = card.compactions?.last {
            // A compaction only shows until the next message: a silent one doesn't move `lastActivityAt`, a message does.
            if mark.isRestored {
                if canRedoCompaction(mark.id) { return .redo(id: mark.id) }
            } else if mark.at > card.lastActivityAt, canUndoCompaction(mark.id) {
                return .undo(id: mark.id)
            }
        }
        if idleCompactionConfig().countdown, case .wait(let at) = idleCompactionVerdict(now: now),
           window.map({ at.timeIntervalSince(now) <= $0 }) ?? true
        {
            return .soon(at: at)
        }
        return nil
    }
}
