import Foundation

/// What a `dashy://` link asks for. Links never act on their own: `new` pre-fills the New Agent sheet and
/// `send` puts the text in the agent's composer, so you press ↩ yourself.
public enum LinkAction: Equatable, Sendable {
    case new(LinkNew)
    case send(agent: String, text: String)
    case open(agent: String, tab: String?)
    /// The ⇧⌘N quick agent: the helper picks folder, model and the rest from the text, and a card waits for Start.
    case quick(prompt: String)
}

/// The fields of a `dashy://new` link. Everything is optional except the prompt.
public struct LinkNew: Equatable, Sendable {
    public var prompt: String
    public var project: String?
    public var isolation: Isolation?
    public var mode: String?
    public var model: String?
    public var effort: String?
    public var title: String?
    public var tag: String?
    /// The provider to run on (`ProviderID` raw value); nil = the default provider.
    public var provider: String?

    public init(prompt: String, project: String? = nil, isolation: Isolation? = nil, mode: String? = nil,
                model: String? = nil, effort: String? = nil, title: String? = nil, tag: String? = nil, provider: String? = nil) {
        self.prompt = prompt; self.project = project; self.isolation = isolation
        self.mode = mode; self.model = model; self.effort = effort; self.title = title; self.tag = tag; self.provider = provider
    }
}

public struct LinkError: Error, CustomStringConvertible, Sendable {
    public var description: String
    public init(_ d: String) { description = d }
}

public enum LinkRouter {
    /// `dashy` for the release app, `dashy-debug` for Dashy Debug (so the two never fight over links).
    public static let schemes: Set<String> = ["dashy", "dashy-debug"]
    public static let maxText = 8000
    public static let maxField = 500

    /// From the shared list (`AgentOptions`), so a model the adapter reported is accepted too.
    static var modes: Set<String> { Set(AgentOptions.shared.values(.mode).filter { !PermissionLevel.isFullAccess($0, on: .claude) }) }
    static var models: Set<String> { Set(AgentOptions.shared.values(.model)) }
    static var efforts: Set<String> { Set(AgentOptions.shared.values(.effort)) }
    static let tabs: Set<String> = ["thread", "widgets", "files"]

    public static func parse(_ url: URL) throws -> LinkAction {
        guard let scheme = url.scheme?.lowercased(), schemes.contains(scheme) else { throw LinkError("Not a Dashy link") }
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw LinkError("Malformed link") }
        var q: [String: String] = [:]
        for item in comps.queryItems ?? [] where q[item.name] == nil { q[item.name] = item.value ?? "" }

        func text(_ key: String, limit: Int = maxField) throws -> String? {
            guard let v = q[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { return nil }
            guard v.count <= limit else { throw LinkError("“\(key)” is too long (\(limit) characters at most)") }
            return v
        }
        func choice(_ key: String, _ allowed: Set<String>) throws -> String? {
            guard let v = try text(key) else { return nil }
            guard allowed.contains(v) else {
                throw LinkError("Unknown \(key) “\(v)” (\(allowed.sorted().joined(separator: ", ")))")
            }
            return v
        }

        switch (comps.host ?? "").lowercased() {
        case "new":
            guard let prompt = try text("prompt", limit: maxText) else { throw LinkError("This link has no prompt") }
            var iso: Isolation?
            switch try text("isolation") {
            case nil: iso = nil
            case "same", "sameDirectory": iso = .sameDirectory
            case "jj", "jjWorkspace": iso = .jjWorkspace
            case "git", "gitWorktree": iso = .gitWorktree
            case let other?: throw LinkError("Unknown isolation “\(other)” (same, jj, git)")
            }
            // Another provider has its own lists, which the app checks when it fills the sheet in.
            let provider = try text("provider")
            let other = provider.map { ProviderID.resolve($0) != .claude } ?? false
            func pick(_ key: String, _ allowed: Set<String>) throws -> String? { other ? try text(key) : try choice(key, allowed) }
            return .new(LinkNew(prompt: prompt, project: try text("project"), isolation: iso,
                                mode: try pick("mode", modes), model: try pick("model", models),
                                effort: try pick("effort", efforts), title: try text("title"), tag: try text("tag"),
                                provider: provider))
        case "send":
            guard let agent = try text("agent") else { throw LinkError("This link has no agent") }
            guard let body = try text("text", limit: maxText) else { throw LinkError("This link has no text") }
            return .send(agent: agent, text: body)
        case "open":
            guard let agent = try text("agent") else { throw LinkError("This link has no agent") }
            return .open(agent: agent, tab: try choice("tab", tabs))
        case "quick":
            guard let prompt = try text("prompt", limit: maxText) else { throw LinkError("This link has no prompt") }
            return .quick(prompt: prompt)
        case "pair":
            throw LinkError("Pairing links are for the Android app")
        case "agent":
            throw LinkError("To jump to an agent use dashy://open?agent=<id, id prefix or title> (optional &tab=thread|widgets|files)")
        case let other:
            throw LinkError("Unknown link action “\(other)” (new, quick, send, open)")
        }
    }

    /// The link for an action, with every value percent-encoded (`/`, `&`, `%` and spaces included). The result
    /// always parses back to the same action; anything `parse` would refuse is refused here too.
    public static func url(for action: LinkAction, scheme: String = "dashy") throws -> URL {
        var host: String
        var items: [(String, String)]
        switch action {
        case .new(let l):
            host = "new"
            items = [("provider", l.provider), ("project", l.project), ("isolation", l.isolation.map(isolationName)), ("mode", l.mode),
                     ("model", l.model), ("effort", l.effort), ("title", l.title), ("tag", l.tag), ("prompt", l.prompt)]
                .compactMap { k, v in v.map { (k, $0) } }
        case .send(let agent, let text):
            host = "send"
            items = [("agent", agent), ("text", text)]
        case .open(let agent, let tab):
            host = "open"
            items = [("agent", agent)] + (tab.map { [("tab", $0)] } ?? [])
        case .quick(let prompt):
            host = "quick"
            items = [("prompt", prompt)]
        }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let query = items.map { k, v in "\(k)=\(v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v)" }.joined(separator: "&")
        guard let url = URL(string: "\(scheme)://\(host)?\(query)") else { throw LinkError("Couldn't build a link") }
        let back = try parse(url)
        guard back == action else { throw LinkError("A value was trimmed or empty; check the arguments") }
        return url
    }

    private static func isolationName(_ i: Isolation) -> String {
        switch i {
        case .sameDirectory: "same"
        case .jjWorkspace: "jj"
        case .gitWorktree: "git"
        }
    }

    /// An agent by full id, id prefix (4+ characters), exact title or unique part of a title.
    public static func match(_ ref: String, in agents: [(id: UUID, title: String)]) throws -> UUID {
        if let id = UUID(uuidString: ref), agents.contains(where: { $0.id == id }) { return id }
        let lower = ref.lowercased()
        var hits = lower.count >= 4 ? agents.filter { $0.id.uuidString.lowercased().hasPrefix(lower) } : []
        if hits.isEmpty { hits = agents.filter { $0.title.lowercased() == lower } }
        if hits.isEmpty { hits = agents.filter { $0.title.lowercased().contains(lower) } }
        switch hits.count {
        case 0: throw LinkError("No agent matches \"\(ref)\"")
        case 1: return hits[0].id
        default:
            let names = hits.map { "\($0.id.uuidString.prefix(8)) \($0.title)" }.joined(separator: ", ")
            throw LinkError("\"\(ref)\" matches \(hits.count) agents: \(names)")
        }
    }
}
