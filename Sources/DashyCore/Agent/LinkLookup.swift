import Foundation

/// What a lookup found out about a link: the title the page gave it and, for PRs and tickets, their state.
public struct LinkMeta: Codable, Sendable, Hashable {
    public var title: String?
    public var status: String?
    /// "gh", "jira", "confluence" or "web".
    public var source: String
    public var fetchedAt: Date
    /// The lookup found nothing (CLI missing, no access, login page). Retried after a while or on request.
    public var failed: Bool

    public init(title: String?, status: String? = nil, source: String, fetchedAt: Date = Date(), failed: Bool = false) {
        self.title = title
        self.status = status
        self.source = source
        self.fetchedAt = fetchedAt
        self.failed = failed
    }
}

/// What the lookups may use, from Settings.
public struct LinkLookupConfig: Sendable, Equatable {
    public var ghPath: String?
    public var jiraPath: String?
    /// Host of the Jira site (`acme.atlassian.net`); empty = any host with a `/browse/KEY-1` link.
    public var jiraSite: String
    public var confluencePath: String?
    public var web: Bool

    public init(ghPath: String? = nil, jiraPath: String? = nil, jiraSite: String = "",
                confluencePath: String? = nil, web: Bool = true) {
        self.ghPath = ghPath
        self.jiraPath = jiraPath
        self.jiraSite = jiraSite
        self.confluencePath = confluencePath
        self.web = web
    }
}

public enum LinkLookup {
    public enum Kind: Sendable, Equatable {
        case githubPull, githubIssue
        case jira(key: String)
        case confluence(id: String)
        case teams
        case web
    }

    /// Which tool can answer for `url`.
    public static func kind(of url: String, jiraSite: String = "") -> Kind {
        guard let u = URL(string: url), let host = u.host?.lowercased() else { return .web }
        let parts = u.pathComponents.filter { $0 != "/" }
        if host == "github.com", parts.count >= 4 {
            if parts[2] == "pull", Int(parts[3]) != nil { return .githubPull }
            if parts[2] == "issues", Int(parts[3]) != nil { return .githubIssue }
        }
        let site = jiraSite.trimmingCharacters(in: .whitespaces).lowercased()
        if site.isEmpty || host == site, parts.count >= 2, parts[0] == "browse",
           parts[1].range(of: #"^[A-Z][A-Z0-9]+-\d+$"#, options: .regularExpression) != nil
        {
            return .jira(key: parts[1])
        }
        // https://acme.atlassian.net/wiki/spaces/DP/pages/123/Title (or .../folder/123)
        if isTeams(url) { return .teams }
        if host.hasSuffix(".atlassian.net"), parts.count >= 5, parts[0] == "wiki", parts[1] == "spaces",
           ["pages", "folder"].contains(parts[3]), Int(parts[4]) != nil
        {
            return .confluence(id: parts[4])
        }
        return .web
    }

    /// A Teams deep link (`https://teams.microsoft.com/l/message/...`, `/l/channel/`, `/l/chat/`, `/l/meetup-join/`).
    public static func isTeams(_ url: String) -> Bool {
        guard let u = URL(string: url), let host = u.host?.lowercased(),
              host == "teams.microsoft.com" || host == "teams.live.com" else { return false }
        return u.path.hasPrefix("/l/")
    }

    /// What to hand to the system when a link is clicked: Teams, Zoom (`/j/<id>`) and Slack client links open their app, not a browser tab.
    public static func openTarget(_ url: String) -> String {
        if isTeams(url), let r = url.range(of: "https://"), r.lowerBound == url.startIndex {
            return "msteams://" + url[r.upperBound...]
        }
        guard let u = URL(string: url), let host = u.host?.lowercased() else { return url }
        let parts = u.pathComponents.filter { $0 != "/" }
        // https://acme.zoom.us/j/123456789?pwd=x → zoommtg://acme.zoom.us/join?confno=123456789&pwd=x
        if host == "zoom.us" || host.hasSuffix(".zoom.us"), parts.count == 2, parts[0] == "j",
           parts[1].allSatisfy(\.isNumber)
        {
            var c = URLComponents()
            c.scheme = "zoommtg"
            c.host = host
            c.path = "/join"
            let pwd = URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "pwd" }?.value
            c.queryItems = [URLQueryItem(name: "confno", value: parts[1])] + (pwd.map { [URLQueryItem(name: "pwd", value: $0)] } ?? [])
            return c.string ?? url
        }
        // https://app.slack.com/client/T123/C456 → slack://channel?team=T123&id=C456
        if host == "app.slack.com", parts.count >= 3, parts[0] == "client" {
            return "slack://channel?team=\(parts[1])&id=\(parts[2])"
        }
        return url
    }

    /// A transcript title that says little: the link's own label, a bare number or key, or a word like "here".
    public static func isWeakTitle(_ title: String, url: String) -> Bool {
        let t = title.trimmingCharacters(in: .whitespaces)
        if t.caseInsensitiveCompare(LinkClassifier.label(url)) == .orderedSame { return true }
        if t.count <= 24, !t.contains(where: \.isWhitespace) { return true }
        return ["pull request", "pr", "issue", "ticket", "link", "this pr", "this issue", "here"].contains(t.lowercased())
    }

    /// Whether a transcript title makes a lookup unnecessary: only PRs and tickets still want one, for their state.
    public static func wantsLookup(_ url: String, hasTitle: Bool, config: LinkLookupConfig) -> Bool {
        switch kind(of: url, jiraSite: config.jiraSite) {
        case .githubPull, .githubIssue: return config.ghPath != nil
        case .jira: return config.jiraPath != nil
        case .confluence: return config.confluencePath != nil
        case .teams: return false
        case .web: return config.web && !hasTitle
        }
    }

    public static func fetch(_ url: String, config: LinkLookupConfig) async -> LinkMeta {
        let failure = LinkMeta(title: nil, source: "web", failed: true)
        switch kind(of: url, jiraSite: config.jiraSite) {
        case .githubPull, .githubIssue:
            let sub = kind(of: url) == .githubPull ? "pr" : "issue"
            guard let gh = config.ghPath,
                  let out = try? await Shell.run(gh, [sub, "view", url, "--json", "title,state"], cwd: NSTemporaryDirectory()),
                  let meta = parseGitHub(out) else { return LinkMeta(title: nil, source: "gh", failed: true) }
            return meta
        case let .jira(key):
            guard let jira = config.jiraPath,
                  let out = try? await Shell.run(jira, ["issue", "view", key, "--raw"], cwd: NSTemporaryDirectory()),
                  let meta = parseJira(out, key: key) else { return LinkMeta(title: nil, source: "jira", failed: true) }
            return meta
        case let .confluence(id):
            guard let confluence = config.confluencePath,
                  let out = try? await Shell.run(confluence, ["--json", "info", id], cwd: NSTemporaryDirectory()),
                  let meta = parseConfluence(out) else { return LinkMeta(title: nil, source: "confluence", failed: true) }
            return meta
        case .teams:
            return failure
        case .web:
            guard config.web, let title = await webTitle(url) else { return failure }
            return LinkMeta(title: title, source: "web")
        }
    }

    // MARK: Parsing

    /// `gh pr view --json title,state` → "Open" / "Merged" / "Closed".
    public static func parseGitHub(_ json: String) -> LinkMeta? {
        guard let o = object(json), let title = o["title"] as? String, !title.isEmpty else { return nil }
        let state = (o["state"] as? String).map { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }
        return LinkMeta(title: title, status: state, source: "gh")
    }

    /// `jira issue view --raw`: `fields.summary` and `fields.status.name`; the title reads "KEY summary".
    public static func parseJira(_ json: String, key: String) -> LinkMeta? {
        guard let fields = object(json)?["fields"] as? [String: Any], let summary = fields["summary"] as? String,
              !summary.isEmpty else { return nil }
        let status = (fields["status"] as? [String: Any])?["name"] as? String
        return LinkMeta(title: "\(key) \(summary)", status: status, source: "jira")
    }

    /// `confluence --json info <id>`: the page `title`; no status, since pages have none worth a chip.
    public static func parseConfluence(_ json: String) -> LinkMeta? {
        // The CLI may print notices before the JSON; start at the first brace.
        guard let start = json.firstIndex(of: "{"), let o = object(String(json[start...])),
              let title = o["title"] as? String, !title.isEmpty else { return nil }
        return LinkMeta(title: title, source: "confluence")
    }

    /// The page's `<title>`, tidied, unless it looks like a sign-in page.
    public static func parseTitle(html: String) -> String? {
        guard let r = html.range(of: #"<title[^>]*>[\s\S]*?</title>"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        var t = String(html[r]).replacingOccurrences(of: #"</?title[^>]*>"#, with: "", options: [.regularExpression, .caseInsensitive])
        for (entity, char) in [("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&#x27;", "'"), ("&nbsp;", " ")] {
            t = t.replacingOccurrences(of: entity, with: char)
        }
        t = t.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !t.isEmpty, !looksLikeSignIn(t) else { return nil }
        return String(t.prefix(200))
    }

    static func looksLikeSignIn(_ title: String) -> Bool {
        let t = title.lowercased()
        return ["sign in", "sign-in", "log in", "log-in", "login", "single sign", "authenticat", "access denied", "forbidden", "page not found", "just a moment"]
            .contains { t.contains($0) }
    }

    private static func object(_ json: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
    }

    private static func webTitle(_ url: String) async -> String? {
        guard let u = URL(string: url) else { return nil }
        var req = URLRequest(url: u, timeoutInterval: 8)
        req.setValue("text/html", forHTTPHeaderField: "Accept")
        guard let (bytes, response) = try? await URLSession.shared.bytes(for: req),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false else { return nil }
        var data = Data()
        do {
            for try await b in bytes {
                data.append(b)
                if data.count >= 200_000 { break }
            }
        } catch { return nil }
        return parseTitle(html: String(decoding: data, as: UTF8.self))
    }
}
