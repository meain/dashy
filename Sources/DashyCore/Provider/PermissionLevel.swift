import Foundation

/// How much an agent may do before it asks, in Dashy's own words. Every provider is mapped onto these (Claude's
/// permission modes, OpenCode's `dashy-*` agents), so the sheet, Settings and the CLI speak one vocabulary and a
/// level survives switching agent. The record keeps the provider's own mode id; this is the translation.
public enum PermissionLevel: String, CaseIterable, Sendable {
    case manual, acceptEdits, plan, fullAccess, auto

    public var label: String {
        switch self {
        case .manual: "Manual"
        case .acceptEdits: "Accept edits"
        case .plan: "Plan"
        case .fullAccess: "Full access"
        case .auto: "Auto"
        }
    }

    /// The word the CLI takes in `--mode`, besides the provider's own id.
    public var alias: String {
        switch self {
        case .manual: "manual"
        case .acceptEdits: "accept-edits"
        case .plan: "plan"
        case .fullAccess: "full-access"
        case .auto: "auto"
        }
    }

    /// The level that never asks. Only the Mac's own UI may pick it: a phone, a link or another agent (through the
    /// CLI or the MCP tools) could otherwise start an agent with more rights than it has itself.
    public var macOnly: Bool { self == .fullAccess }

    /// The mode id this level has on `provider`; nil when that agent has no such level (Auto exists on Claude only,
    /// and an agent Dashy knows nothing about has none of them).
    public func modeId(for provider: ProviderID) -> String? {
        switch provider {
        case .claude:
            switch self {
            case .manual: return "default"
            case .acceptEdits: return "acceptEdits"
            case .plan: return "plan"
            case .fullAccess: return "bypassPermissions"
            case .auto: return "auto"
            }
        case .opencode:
            switch self {
            case .manual: return OpenCodeModes.manual.id
            case .acceptEdits: return OpenCodeModes.acceptEdits.id
            case .plan: return OpenCodeModes.planID
            case .fullAccess: return OpenCodeModes.fullAccess.id
            case .auto: return nil
            }
        default: return nil
        }
    }

    /// The level a mode id stands for on `provider`, nil for one that is the agent's own (OpenCode's `build`).
    public static func level(of modeId: String?, on provider: ProviderID) -> PermissionLevel? {
        guard let modeId else { return nil }
        return allCases.first { $0.modeId(for: provider) == modeId }
    }

    /// A `--mode` value as the provider's mode id: its own id stays, a level's alias ("accept-edits",
    /// "full-access") turns into that provider's id, and nil means the alias names a level this agent lacks.
    public static func resolve(_ value: String, on provider: ProviderID) -> (id: String?, level: PermissionLevel?) {
        // Another agent's modes are its own: a "plan" there may mean anything, so nothing is translated.
        guard provider == .claude || provider == .opencode else { return (value, nil) }
        if let l = level(of: value, on: provider) { return (value, l) }
        if let l = allCases.first(where: { $0.alias == value }) { return (l.modeId(for: provider), l) }
        return (value, nil)
    }

    /// Whether `modeId` is the never-asks level on `provider`.
    public static func isFullAccess(_ modeId: String, on provider: ProviderID) -> Bool {
        level(of: modeId, on: provider) == .fullAccess
    }

    /// The same level on another agent, or `fallback` when it has none (or the mode was the agent's own).
    public static func translate(_ modeId: String?, from: ProviderID, to: ProviderID, fallback: String?) -> String? {
        level(of: modeId, on: from).flatMap { $0.modeId(for: to) } ?? fallback
    }
}
