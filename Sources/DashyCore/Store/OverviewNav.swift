import Foundation

/// Overview's State, Project and Tag pills and the ⇧⌘F text. No UI, so the rules can be tested.
public struct OverviewFilters: Equatable, Sendable {
    public var state: AgentStore.Group?
    public var project: String?
    public var tag: String?
    public var text: String

    public init(state: AgentStore.Group? = nil, project: String? = nil, tag: String? = nil, text: String = "") {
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
            && a.matches(query: text)
    }

    /// Drop the filters that hide the agent and keep the rest, so showing it changes as little as possible.
    @MainActor
    public mutating func clear(hiding a: AgentSession, stateApplies: Bool = true) {
        if stateApplies, let s = state, AgentStore.group(for: a.state) != s { state = nil }
        if let p = project, a.record.projectPath != p { project = nil }
        if let t = tag, a.record.tag != t { tag = nil }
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
}

/// A global hotkey chord, as Carbon modifier masks.
public enum HotKeyChord {
    public static let command: UInt32 = 0x0100, shift: UInt32 = 0x0200, option: UInt32 = 0x0800, control: UInt32 = 0x1000

    /// A global hotkey fires in every app, so it needs ⌘, ⌃ or ⌥: a bare key or ⇧ alone would take over typing.
    public static func isUsable(modifiers: UInt32) -> Bool {
        modifiers & (command | option | control) != 0
    }
}
