import Foundation

public enum Isolation: String, Codable, Sendable, CaseIterable, Identifiable {
    case sameDirectory
    case jjWorkspace
    case gitWorktree
    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .sameDirectory: return "Same directory"
        case .jjWorkspace: return "New jj workspace"
        case .gitWorktree: return "New git worktree"
        }
    }
}

/// "Send when project is free": what an agent waits to send until its checkout's other agents have stopped.
public struct AfterFree: Codable, Sendable, Hashable {
    /// Order in the project's queue (first in, first out).
    public var queuedAt: Date
    /// The message as shown in the chat; nil for a planned agent, which starts with its `plannedPrompt`.
    public var text: String?
    /// Kept across a quit but not released by itself: the turns it waited on were cut short, so it waits for
    /// Send now or Cancel.
    public var held: Bool?

    public init(queuedAt: Date = Date(), text: String?, held: Bool? = nil) {
        self.queuedAt = queuedAt
        self.text = text
        self.held = held
    }

    public var isHeld: Bool { held == true }
}

/// What dashy persists about an agent. Transcripts stay in ~/.claude.
public struct AgentRecord: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var sessionId: String?
    public var title: String
    /// Directory the agent runs in (workspace/worktree path when isolated).
    public var cwd: String
    /// The project the user picked (repo root for isolated agents).
    public var projectPath: String
    public var isolation: Isolation
    public var workspaceName: String?
    public var createdAt: Date
    public var lastActivityAt: Date
    public var archived: Bool
    /// When it was archived, for ordering the archive. Older archives don't have it.
    public var archivedAt: Date?
    /// The provider this card runs on (`ProviderID` raw value). Nil = Claude, so cards from before providers keep
    /// working. It never changes for a card: session ids, forks and rewinds are provider-local.
    public var provider: String?
    public var model: String?
    public var mode: String?
    /// The effort chosen for the running agent (a planned one keeps it in `plannedEffort` until it starts). Nil
    /// leaves the session's own default. Model, mode and effort are put back on every session the agent
    /// opens (`AgentSession.adopt`), since a loaded or forked session starts on the adapter's defaults.
    public var effort: String?
    /// VCS state at each turn start, indexed by turn number.
    public var turnSnapshots: [Int: String]
    /// Cumulative cost reported by the adapter.
    public var cost: Double?
    /// The cumulative cost when each turn last reported usage, for the Session tab's cost-per-turn chart.
    public var turnCosts: [Int: Double]?
    /// A planned agent: the prompt (and effort) to send when the user starts it. Nil once started.
    public var plannedPrompt: String?
    public var plannedEffort: String?
    /// A planned agent that starts by itself at this time (PlannedStart.swift). Nil once it has started or when it waits for you.
    public var plannedStartAt: Date?
    /// A planned agent that runs in its own workspace or worktree: made when it starts, not when it is planned, so a
    /// plan that waits for days doesn't leave a workspace behind on an old base. Nil once made, or when it runs in place.
    public var plannedIsolation: Isolation?
    /// The schedule that started this agent.
    public var scheduleId: UUID?
    /// Kept for coming back to. A bookmark survives archiving, so a chat can be closed and still found.
    public var bookmarked: Bool?
    /// Shown in the Pinned section above the rest of Overview. Archiving clears it.
    public var pinned: Bool?
    /// Focus mode: the chat shows only the conversation, with each turn's tool calls and thoughts folded into one summary line.
    public var focus: Bool?
    /// A free-form label shown on the card; its colour comes from a hash of the text.
    public var tag: String?
    /// A summary from "Summarize from here" that the agent hasn't seen yet. It goes in front of the next prompt.
    public var pendingSummary: String?
    /// Directories added to this agent's review by hand, on top of the ones it touched.
    public var reviewDirectories: [String]?
    /// Widgets the agent put up through the `dashy` MCP tools, shown in its Widgets tab.
    public var widgets: [AgentWidget]?
    /// The live status line the agent set (`set_status`).
    public var statusLine: AgentStatusLine?
    /// Compactions of this agent's conversation, oldest first, kept so they can be undone.
    public var compactions: [CompactionMark]?
    /// Set by "Don't compact this agent": the idle trigger skips it.
    public var noIdleCompaction: Bool?
    /// Hidden from Agents until this time (or, with `snoozedUntilMessage`, until the agent next needs you or finishes a turn).
    public var snoozedUntil: Date?
    public var snoozedUntilMessage: Bool?
    /// Snoozed until the agent finishes its turn; a permission request or question does not wake it.
    public var snoozedUntilDone: Bool?
    /// A message (or a planned agent's start) waiting until no other agent in the same checkout is busy. See ProjectQueue.swift.
    public var afterFree: AfterFree?
    /// The cap on spend and working time, if the user set one (or the schedule that started this agent did).
    public var budget: AgentBudget?
    /// Time spent in turns, folded in when each turn ends. The running turn adds to it live (`AgentSession.workSeconds`).
    public var workSeconds: Double?
    /// The card's conversation versions: every rewind, edit, summary, compaction undo and fork inside the card keeps
    /// what was cut as a version of its own (see `AgentVersion`). Empty until the first branch.
    public var versions: [AgentVersion]?
    /// Set on a card made by forking another card, so it can say so and link back.
    public var forkedFrom: ForkOrigin?
    /// Saved /btw side chats, newest first (`SideChat`).
    public var sideChats: [SideChatRecord]?

    public init(id: UUID = UUID(), sessionId: String? = nil, title: String, cwd: String, projectPath: String,
                isolation: Isolation = .sameDirectory, workspaceName: String? = nil, createdAt: Date = Date(),
                model: String? = nil, mode: String? = nil)
    {
        self.id = id
        self.sessionId = sessionId
        self.title = title
        self.cwd = cwd
        self.projectPath = projectPath
        self.isolation = isolation
        self.workspaceName = workspaceName
        self.createdAt = createdAt
        lastActivityAt = createdAt
        archived = false
        self.model = model
        self.mode = mode
        turnSnapshots = [:]
    }

    /// How many recent turns keep their snapshot while the agent is open (`pruneTurnSnapshots`).
    public static let keptTurnSnapshots = 20

    /// Drop old turn snapshots, which otherwise pile up in `state.json` (for git, one line per untracked file
    /// per turn). The first turn's is always kept: it marks where the session started (Review's base).
    public mutating func pruneTurnSnapshots(keepLast n: Int = AgentRecord.keptTurnSnapshots) {
        turnSnapshots = Self.pruned(turnSnapshots, keepLast: n)
    }

    /// The first turn's snapshot and those of the last `n` turns.
    public static func pruned(_ snaps: [Int: String], keepLast n: Int = AgentRecord.keptTurnSnapshots) -> [Int: String] {
        guard let first = snaps.keys.min(), snaps.count > n + 1 else { return snaps }
        let keep = Set(snaps.keys.sorted().suffix(n)).union([first])
        return snaps.filter { keep.contains($0.key) }
    }

    /// The provider this card runs on (Claude when none is stored).
    public var providerID: ProviderID { ProviderID.resolve(provider) }
    public var isBookmarked: Bool { bookmarked == true }
    public var isPinned: Bool { pinned == true }
    public var isFocus: Bool { focus == true }
    public var isSnoozed: Bool { snoozedUntil != nil || snoozedUntilMessage == true || snoozedUntilDone == true }
    public var projectName: String { URL(fileURLWithPath: projectPath).lastPathComponent }
    public var directoryName: String { URL(fileURLWithPath: cwd).lastPathComponent }
}
