import Foundation

/// Which agent a card runs on. Nil everywhere in persisted data means Claude, so old files keep working.
public struct ProviderID: RawRepresentable, Hashable, Codable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }

    public var description: String { rawValue }

    public static let claude: ProviderID = "claude"
    public static let opencode: ProviderID = "opencode"

    /// A stored id (nil for a record from before providers) as a provider id.
    public static func resolve(_ stored: String?) -> ProviderID {
        guard let stored, !stored.isEmpty else { return .claude }
        return ProviderID(stored)
    }

    /// The form to persist: nil for Claude, so files stay readable by code that doesn't know providers.
    public var stored: String? { self == .claude ? nil : rawValue }
}

public enum ProviderKind: String, Codable, Sendable, CaseIterable {
    case claude, opencode, custom

    public var displayName: String {
        switch self {
        case .claude: "Claude Code"
        case .opencode: "OpenCode"
        case .custom: "Custom agent"
        }
    }
}

/// What dashy may rely on a provider for. Anything false is hidden in the UI rather than shown broken.
public struct ProviderFeatures: Codable, Sendable, Hashable {
    /// Subagent threads, background tasks and their Stop (the adapter's `subagent_*` and `async_task_*` updates).
    public var subagents: Bool
    public var backgroundTasks: Bool
    /// ScheduleWakeup / cron detection.
    public var wakeups: Bool
    /// Claude's prompt cache: idle compaction and the 1-hour cache setting.
    public var idleCompaction: Bool
    /// The plan-approval flow (ExitPlanMode and its options).
    public var planApproval: Bool
    /// Session logs dashy can read for previews, stats and the cache clock.
    public var sessionLog: Bool
    /// Forking at a chosen message (`_meta.jetbrains.air.fork`) and `_session/rename`. Rewind and "summarize from here"
    /// need the cut; a provider without it can still fork at the end of the conversation.
    public var claudeExtensions: Bool
    /// Unknown, non-UUID session ids are subagents of the working agent (the Claude adapter's habit).
    public var subagentFallback: Bool
    /// Per-session project env travels in `_meta.claudeCode.options.env`.
    public var sessionEnv: Bool
    /// The adapter queues a prompt sent during a running turn.
    public var promptQueueing: Bool
    /// A skill and instructions delivered as a Claude plugin and `customInstructions`.
    public var plugin: Bool
    /// `/compact` as a prompt and the `compaction_update` reports that mark and undo it.
    public var compaction: Bool
    /// Models, modes and effort with Claude's names, and the `ANTHROPIC_API_KEY` stripped from its env.
    public var claudeEnv: Bool

    public static let claude = ProviderFeatures(subagents: true, backgroundTasks: true, wakeups: true, idleCompaction: true,
                                                planApproval: true, sessionLog: true, claudeExtensions: true,
                                                subagentFallback: true, sessionEnv: true, promptQueueing: true,
                                                plugin: true, compaction: true, claudeEnv: true)
    /// Plain ACP: nothing Claude-specific, and no assumption that a second prompt is queued.
    public static let plain = ProviderFeatures(subagents: false, backgroundTasks: false, wakeups: false, idleCompaction: false,
                                               planApproval: false, sessionLog: false, claudeExtensions: false,
                                               subagentFallback: false, sessionEnv: false, promptQueueing: false,
                                               plugin: false, compaction: false, claudeEnv: false)

    /// The features of a provider id before its runtime exists: Claude's, or the plain set.
    public static func assumed(for id: ProviderID) -> ProviderFeatures { id == .claude ? .claude : .plain }
}

/// One agent dashy can run: how to launch it and which features it has. Built from a kind plus the user's
/// `ProviderConfig` (path, arguments), so a custom ACP command is the same shape as the built-ins.
public struct Provider: Sendable, Hashable, Identifiable {
    public var id: ProviderID
    public var kind: ProviderKind
    public var name: String
    public var features: ProviderFeatures
    /// The binary to run, when the user set one (a custom command, or a path override for a built-in).
    public var command: String?
    /// Arguments after the command. opencode needs `acp`; Claude's adapter takes none.
    public var arguments: [String]
    public var environment: [String: String]

    public init(id: ProviderID, kind: ProviderKind, name: String? = nil, features: ProviderFeatures? = nil,
                command: String? = nil, arguments: [String]? = nil, environment: [String: String] = [:])
    {
        self.id = id
        self.kind = kind
        self.name = name ?? kind.displayName
        self.features = features ?? Self.defaultFeatures(kind)
        self.command = command
        self.arguments = arguments ?? Self.defaultArguments(kind)
        self.environment = environment
    }

    public static let claude = Provider(id: .claude, kind: .claude)
    public static let opencode = Provider(id: .opencode, kind: .opencode)

    public static func defaultFeatures(_ kind: ProviderKind) -> ProviderFeatures {
        kind == .claude ? .claude : .plain
    }

    public static func defaultArguments(_ kind: ProviderKind) -> [String] {
        kind == .opencode ? ["acp"] : []
    }

    public var isClaude: Bool { kind == .claude }

    /// The name of the agent in running text ("Message OpenCode…"): the provider's own name.
    public var agentName: String { name }
}
