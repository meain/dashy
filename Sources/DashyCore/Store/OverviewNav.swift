import Foundation

/// Overview's State, Project and Tag pills and the ⇧⌘F text. No UI, so the rules can be tested.
public struct OverviewFilters: Equatable, Sendable {
    public var state: AgentStore.Group?
    public var project: String?
    public var tag: String?
    /// Only agents on this provider (nil = any).
    public var provider: ProviderID?
    public var text: String
    /// Only agents at 80% of a budget cap or past it.
    public var nearBudget: Bool

    public init(state: AgentStore.Group? = nil, project: String? = nil, tag: String? = nil, text: String = "", nearBudget: Bool = false,
                provider: ProviderID? = nil) {
        self.provider = provider
        self.nearBudget = nearBudget
        self.state = state
        self.project = project
        self.tag = tag
        self.text = text
    }

    /// Whether a tab lists the agent. Only the Agents tab has a State pill, so the others pass `stateApplies: false`.
    @MainActor
    public func shows(_ a: AgentSession, stateApplies: Bool = true) -> Bool {
        (!stateApplies || state == nil || AgentStore.group(for: a.state) == state)
            && (project == nil || a.record.projectPath == project)
            && (tag == nil || a.record.tag == tag)
            && (provider == nil || a.record.providerID == provider)
            && (!nearBudget || a.isNearBudget)
            && a.matches(query: text)
    }

    /// Drop the filters that hide the agent and keep the rest, so showing it changes as little as possible.
    @MainActor
    public mutating func clear(hiding a: AgentSession, stateApplies: Bool = true) {
        if stateApplies, let s = state, AgentStore.group(for: a.state) != s { state = nil }
        if let p = project, a.record.projectPath != p { project = nil }
        if let t = tag, a.record.tag != t { tag = nil }
        if let p = provider, a.record.providerID != p { provider = nil }
        if nearBudget, !a.isNearBudget { nearBudget = false }
        if !a.matches(query: text) { text = "" }
    }
}

public enum OverviewNav {
    /// The card to highlight once the list changed: the highlighted one while it is still listed, else the first
    /// (nil for an empty list). The pane shows the highlighted card and ⌘W, ⌘D and pin act on it, so it has to be listed.
    public static func cursor(_ cursor: UUID?, listed: [UUID]) -> UUID? {
        if let cursor, listed.contains(cursor) { return cursor }
        return listed.first
    }

    /// Whether you can see an agent's chat: in a window of its own, full-window, or in the open right pane.
    public static func isShowing(_ id: UUID, expanded: UUID?, paneOpen: Bool, selected: UUID?, popped: Set<UUID>) -> Bool {
        if popped.contains(id) { return true }
        if let expanded { return expanded == id }
        return paneOpen && selected == id
    }

    /// The agents that count as waiting on you (a pending request or an error), in the store's order. The header
    /// count, ⌘J, the State pill, the menu bar and the switcher all use `AgentStore.group(for:)`.
    @MainActor
    public static func needingYou(_ agents: [AgentSession]) -> [AgentSession] {
        agents.filter { !$0.isSubagent && AgentStore.group(for: $0.state) == .needsYou }
    }

    /// ⌘J: the agent after `selected` among those waiting on you, wrapping around; the first when it isn't one of them.
    public static func next(after selected: UUID?, in waiting: [UUID]) -> UUID? {
        guard !waiting.isEmpty else { return nil }
        guard let i = waiting.firstIndex(where: { $0 == selected }) else { return waiting[0] }
        return waiting[(i + 1) % waiting.count]
    }

    /// Agents that finished a turn you haven't looked at yet, the one waiting longest first (ties keep the store's
    /// order). ⌘J walks these once nothing is waiting on you, and the header's "N done" counts them. Subagents and
    /// snoozed agents are left out: a snoozed agent is one you asked not to see yet.
    @MainActor
    public static func unread(_ agents: [AgentSession]) -> [AgentSession] {
        agents.enumerated()
            .filter { !$0.element.isSubagent && !$0.element.record.isSnoozed && $0.element.state == .unread }
            .sorted { ($0.element.record.lastActivityAt, $0.offset) < ($1.element.record.lastActivityAt, $1.offset) }
            .map(\.element)
    }

    /// ⌘J's target: the next agent waiting on you, or, when none is, the next finished one you haven't read.
    public static func nextJump(after selected: UUID?, waiting: [UUID], unread: [UUID]) -> UUID? {
        next(after: selected, in: waiting) ?? next(after: selected, in: unread)
    }

    public enum Step: Sendable { case left, right, up, down }

    /// ⌘[ / ⌘] (`by`: the previous or next card, in order) and ⌘1–9 (`nth`, counting from 1) over a tab's cards.
    public enum Jump: Equatable, Sendable { case by(Int), nth(Int) }

    /// Where a jump lands among `total` cards from `index`. `by` clamps at either end and starts on the first card
    /// when nothing is highlighted; `nth` past the last card goes nowhere. Nil when there is nowhere to go.
    public static func jump(_ index: Int?, _ jump: Jump, total: Int) -> Int? {
        guard total > 0 else { return nil }
        switch jump {
        case .nth(let n): return n >= 1 && n <= total ? n - 1 : nil
        case .by(let d):
            guard let index, index >= 0, index < total else { return 0 }
            return max(0, min(total - 1, index + d))
        }
    }

    /// Arrow keys over cards laid out in consecutive grids (Pinned then Agents; active then archived bookmarks), each
    /// `sections[i]` cards long and `columns` wide, with `index` counting across all of them. Left and right step
    /// through the cards in order. Up and down keep the column, crossing into the row of the grid above or below at
    /// the edges; down onto a short last row lands on its last card. Up on the top row goes to the first card and down
    /// on the bottom row to the last. Nil when there are no cards; the first card when nothing is highlighted yet.
    public static func move(_ index: Int?, _ step: Step, sections: [Int], columns: Int) -> Int? {
        let total = sections.reduce(0, +)
        guard total > 0 else { return nil }
        guard let index, index >= 0, index < total else { return 0 }
        let cols = max(1, columns)
        switch step {
        case .left: return max(0, index - 1)
        case .right: return min(total - 1, index + 1)
        case .up, .down: break
        }
        // The grid the card is in, where that grid starts, and the card's place in it.
        var s = 0, start = 0
        while index >= start + sections[s] { start += sections[s]; s += 1 }
        let local = index - start, count = sections[s], col = local % cols
        if step == .down {
            if local + cols < count { return start + local + cols }
            if local / cols < (count - 1) / cols { return start + count - 1 }
            // The next grid with cards: its first row, same column (or its last card when that row is short).
            // Empty grids in between hold no cards, so that grid starts right after this one.
            var t = s + 1
            while t < sections.count, sections[t] == 0 { t += 1 }
            guard t < sections.count else { return total - 1 }
            return start + count + min(col, sections[t] - 1)
        }
        if local - cols >= 0 { return start + local - cols }
        var t = s - 1
        while t >= 0, sections[t] == 0 { t -= 1 }
        guard t >= 0 else { return 0 }
        let prevStart = sections[0 ..< t].reduce(0, +), prevCount = sections[t]
        return prevStart + min(prevCount - 1, (prevCount - 1) / cols * cols + col)
    }
}

/// A global hotkey chord, as Carbon modifier masks.
public enum HotKeyChord {
    public static let command: UInt32 = 0x0100, shift: UInt32 = 0x0200, option: UInt32 = 0x0800, control: UInt32 = 0x1000

    /// A global hotkey fires in every app, so it needs ⌘, ⌃ or ⌥: a bare key or ⇧ alone would take over typing.
    public static func isUsable(modifiers: UInt32) -> Bool {
        modifiers & (command | option | control) != 0
    }
}

/// When the "Done" notification is held back.
public enum DoneNotifyPolicy {
    /// Never for the chat you are looking at; while Dashy is frontmost only if `allowFocused` is on.
    public static func suppress(watching: Bool, appActive: Bool, allowFocused: Bool) -> Bool {
        watching || (appActive && !allowFocused)
    }
}
