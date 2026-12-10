import Foundation

/// What the user set for one provider in Settings › Providers. Claude's path and defaults still live in the
/// old `AppSettings` fields (`adapterPath`, `claudePath`, `defaultModel`…), so nothing had to migrate.
public struct ProviderConfig: Codable, Sendable, Hashable, Identifiable {
    public var id: ProviderID
    public var kind: ProviderKind
    /// Shown instead of the kind's name (a custom agent needs one).
    public var name: String?
    /// The binary: opencode's path override, or a custom agent's command.
    public var command: String?
    public var arguments: [String]?
    public var environment: [String: String]?
    /// Nil = off for opencode and custom agents, on for Claude.
    public var enabled: Bool?
    public var defaultModel: String?
    public var defaultMode: String?
    public var defaultEffort: String?

    public init(id: ProviderID, kind: ProviderKind, name: String? = nil, command: String? = nil, arguments: [String]? = nil,
                environment: [String: String]? = nil, enabled: Bool? = nil, defaultModel: String? = nil,
                defaultMode: String? = nil, defaultEffort: String? = nil)
    {
        self.id = id
        self.kind = kind
        self.name = name
        self.command = command
        self.arguments = arguments
        self.environment = environment
        self.enabled = enabled
        self.defaultModel = defaultModel
        self.defaultMode = defaultMode
        self.defaultEffort = defaultEffort
    }
}

/// The model, mode and effort a new agent starts with on one provider. Nil leaves the provider's own default.
public struct ProviderDefaults: Sendable, Hashable {
    public var model: String?
    public var mode: String?
    public var effort: String?
    public init(model: String? = nil, mode: String? = nil, effort: String? = nil) {
        self.model = model
        self.mode = mode
        self.effort = effort
    }
}

extension AppSettings {
    /// The config stored for `id`, if any.
    public func providerConfig(_ id: ProviderID) -> ProviderConfig? {
        (providerConfigs ?? []).first { $0.id == id }
    }

    /// Every provider dashy knows: the built-ins first, then the user's custom agents.
    public var allProviders: [Provider] {
        var out: [Provider] = [provider(.claude)!, provider(.opencode)!]
        for c in providerConfigs ?? [] where c.id != .claude && c.id != .opencode {
            if let p = provider(c.id) { out.append(p) }
        }
        return out
    }

    public func isEnabled(_ id: ProviderID) -> Bool {
        if id == .claude { return true }
        return providerConfig(id)?.enabled ?? false
    }

    /// The providers that can start an agent. Claude is always one.
    public var enabledProviders: [Provider] { allProviders.filter { isEnabled($0.id) } }

    /// More than one provider is on: only then does the UI show provider tokens, badges and filters.
    public var hasMultipleProviders: Bool { enabledProviders.count > 1 }

    /// The provider for `id`, with the user's command and arguments applied. Nil for an unknown custom id.
    public func provider(_ id: ProviderID) -> Provider? {
        let cfg = providerConfig(id)
        switch id {
        case .claude:
            var p = Provider.claude
            p.command = adapterPath
            return p
        case .opencode:
            var p = Provider.opencode
            if let c = cfg {
                p.command = c.command
                if let a = c.arguments { p.arguments = a }
                p.environment = c.environment ?? [:]
            }
            return p
        default:
            guard let c = cfg, c.kind == .custom else { return nil }
            return Provider(id: c.id, kind: .custom, name: c.name, command: c.command, arguments: c.arguments ?? [],
                            environment: c.environment ?? [:])
        }
    }

    /// The provider a new agent uses when none is named. A default that is off or gone falls back to Claude.
    public var defaultProviderID: ProviderID {
        let id = ProviderID.resolve(defaultProvider)
        return isEnabled(id) && provider(id) != nil ? id : .claude
    }

    /// The provider the ⌘K quick helper runs on (Claude when unset, off or gone).
    public var quickProviderID: ProviderID {
        let id = ProviderID.resolve(quickAgentProvider)
        return isEnabled(id) && provider(id) != nil ? id : .claude
    }

    /// What a new agent on `id` starts with. Claude's lives in the original fields.
    public func defaults(for id: ProviderID) -> ProviderDefaults {
        if id == .claude { return ProviderDefaults(model: defaultModel, mode: defaultMode, effort: defaultEffort) }
        let c = providerConfig(id)
        return ProviderDefaults(model: c?.defaultModel, mode: c?.defaultMode ?? Self.unsetMode(for: id), effort: c?.defaultEffort)
    }

    /// The mode an agent starts in when no default was chosen: Accept edits for Claude (the callers keep their own
    /// fallback) and for OpenCode, where it is Dashy's level of the same name. Another agent's own default is nil.
    public static func unsetMode(for id: ProviderID) -> String? {
        id == .claude ? "acceptEdits" : id == .opencode ? OpenCodeModes.defaultModeID : nil
    }

    public mutating func setDefaults(_ d: ProviderDefaults, for id: ProviderID) {
        if id == .claude {
            defaultModel = d.model
            defaultMode = d.mode
            defaultEffort = d.effort
            return
        }
        updateConfig(id) { c in
            c.defaultModel = d.model
            c.defaultMode = d.mode
            c.defaultEffort = d.effort
        }
    }

    public func starredModels(for id: ProviderID) -> [String] { starredModels?[id.rawValue] ?? [] }
    public func recentModels(for id: ProviderID) -> [String] { recentModels?[id.rawValue] ?? [] }

    public mutating func toggleStar(_ model: String, for id: ProviderID) {
        var all = starredModels ?? [:]
        var list = all[id.rawValue] ?? []
        if let i = list.firstIndex(of: model) { list.remove(at: i) } else { list.insert(model, at: 0) }
        all[id.rawValue] = list.isEmpty ? nil : list
        starredModels = all.isEmpty ? nil : all
    }

    /// Remember a model that was just picked (newest first, the last 8). "default" is never a recent.
    public mutating func noteRecentModel(_ model: String, for id: ProviderID) {
        guard model != "default", !model.isEmpty else { return }
        var all = recentModels ?? [:]
        var list = (all[id.rawValue] ?? []).filter { $0 != model }
        list.insert(model, at: 0)
        all[id.rawValue] = Array(list.prefix(8))
        recentModels = all
    }

    /// Edit the stored config for `id`, creating it (for opencode) when there is none.
    public mutating func updateConfig(_ id: ProviderID, _ edit: (inout ProviderConfig) -> Void) {
        var list = providerConfigs ?? []
        if let i = list.firstIndex(where: { $0.id == id }) {
            edit(&list[i])
        } else {
            var c = ProviderConfig(id: id, kind: id == .opencode ? .opencode : id == .claude ? .claude : .custom)
            edit(&c)
            list.append(c)
        }
        providerConfigs = list
    }
}
