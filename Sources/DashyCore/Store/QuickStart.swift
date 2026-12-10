import Foundation

/// What ⌘⇧N's one-line prompt turns into: where the agent runs and with which settings. The prompt itself is
/// passed on as typed.
public struct QuickStartPlan: Equatable, Sendable {
    public var projectPath: String
    public var model: String?
    public var mode: String?
    public var effort: String?
    public var isolation: Isolation
    /// A few lines the helper found while looking (a pull request's size and files, say), added after the prompt.
    public var context: String?
    /// When the task says to run later ("tomorrow morning", "in 3 weeks"): the agent is planned and starts then.
    public var startAt: Date?

    public init(projectPath: String, model: String? = nil, mode: String? = nil, effort: String? = nil,
                isolation: Isolation = .sameDirectory, context: String? = nil, startAt: Date? = nil)
    {
        self.context = context
        self.startAt = startAt
        self.projectPath = projectPath
        self.model = model
        self.mode = mode
        self.effort = effort
        self.isolation = isolation
    }

    /// "opus · plan · high · new jj workspace", for the line under the field.
    public var summary: String {
        var parts = [(projectPath as NSString).lastPathComponent]
        if let model { parts.append(model) }
        if let mode, mode != "default" { parts.append(mode) }
        if let effort { parts.append(effort) }
        if isolation != .sameDirectory { parts.append(isolation.label.lowercased()) }
        return parts.joined(separator: " · ")
    }
}

/// A one-off helper that picks the folder, model and the rest for a typed line, so a task can start with no
/// forms. It runs as a hidden haiku session on the shared adapter (ACP; `AgentStore.quickAsk`), so nothing shows up as an agent.
public enum QuickStart {
    public struct Candidate: Equatable, Sendable {
        public var path: String
        /// `owner/repo` of each git remote, lowercased.
        public var slugs: [String]
        public var hasJJ: Bool
        public var hasGit: Bool
    }

    public enum Failure: Error, CustomStringConvertible {
        case noClaude
        case failed(String)
        case unreadable
        case noProject
        case timedOut

        public var description: String {
            switch self {
            case .noClaude: return "Couldn't find the claude CLI"
            case .failed(let m): return "The helper failed: \(m)"
            case .unreadable: return "The helper's answer wasn't usable"
            case .noProject: return "Couldn't tell which project this is for"
            case .timedOut: return "The helper took too long"
            }
        }
    }

    /// From the shared list (`AgentOptions`); "default" is left out of models and efforts, since a plan
    /// without a value already means the user's default.
    public static var models: [String] { models(for: .claude) }
    public static var modes: [String] { modes(for: .claude) }
    public static var efforts: [String] { efforts(for: .claude) }
    /// The same lists for the provider the new agent will run on (what its sessions reported; empty before any did).
    public static func models(for p: ProviderID) -> [String] { AgentOptions.shared.values(.model, for: p).filter { $0 != "default" } }
    public static func modes(for p: ProviderID) -> [String] { AgentOptions.shared.values(.mode, for: p) }
    public static func efforts(for p: ProviderID) -> [String] { AgentOptions.shared.values(.effort, for: p).filter { $0 != "default" } }

    // MARK: Candidates

    /// `recents` first, then the scan, without repeats.
    public static func candidates(recents: [String], scanned: [String]) -> [Candidate] {
        var seen = Set<String>()
        return (recents + scanned).filter { seen.insert($0).inserted }.compactMap { path in
            let fm = FileManager.default
            guard fm.fileExists(atPath: path) else { return nil }
            return Candidate(path: path, slugs: remoteSlugs(of: path), hasJJ: fm.fileExists(atPath: path + "/.jj"),
                             hasGit: fm.fileExists(atPath: path + "/.git"))
        }
    }

    /// The git config of a repo: `.git/config`, or the one jj keeps for a repo that isn't colocated.
    static func remoteSlugs(of path: String) -> [String] {
        let files = [path + "/.git/config", path + "/.jj/repo/store/git/config"]
        for f in files {
            guard let text = try? String(contentsOfFile: f, encoding: .utf8) else { continue }
            let slugs = text.split(whereSeparator: \.isNewline).compactMap { line -> String? in
                let t = line.trimmingCharacters(in: .whitespaces)
                guard t.hasPrefix("url") , let eq = t.firstIndex(of: "=") else { return nil }
                return slug(fromRemote: String(t[t.index(after: eq)...]).trimmingCharacters(in: .whitespaces))
            }
            if !slugs.isEmpty { return Array(Set(slugs)).sorted() }
        }
        return []
    }

    /// `owner/repo` from `https://github.com/o/r(.git)`, `git@github.com:o/r.git` or a web URL with a path after it.
    public static func slug(fromRemote url: String) -> String? {
        var s = url
        if let r = s.range(of: "://") { s = String(s[r.upperBound...]) }
        // host:owner/repo (scp style) or host/owner/repo
        guard let sep = s.firstIndex(where: { $0 == ":" || $0 == "/" }) else { return nil }
        let host = s[..<sep]
        guard host.contains(".") else { return nil }
        let parts = s[s.index(after: sep)...].split(separator: "/").map(String.init)
        guard parts.count >= 2, !parts[0].isEmpty else { return nil }
        var repo = parts[1]
        if repo.hasSuffix(".git") { repo.removeLast(4) }
        guard !repo.isEmpty else { return nil }
        return "\(parts[0])/\(repo)".lowercased()
    }

    /// The `owner/repo` of every GitHub-style URL in `text`.
    public static func slugs(in text: String) -> [String] {
        var out: [String] = []
        for word in text.split(whereSeparator: { $0.isWhitespace }) where word.contains("://") || word.contains("github.com") {
            let w = String(word).trimmingCharacters(in: CharacterSet(charactersIn: "<>()[]\"',."))
            if let s = slug(fromRemote: w), !out.contains(s) { out.append(s) }
        }
        return out
    }

    /// The candidates whose remote is one the text links to.
    public static func matches(for text: String, in candidates: [Candidate]) -> [Candidate] {
        let wanted = Set(slugs(in: text))
        guard !wanted.isEmpty else { return [] }
        return candidates.filter { !wanted.isDisjoint(with: $0.slugs) }
    }

    // MARK: Asking

    /// The user's own defaults (Settings), which the helper keeps unless the task gives a reason.
    public struct Defaults: Equatable, Sendable {
        public var model: String?
        public var mode: String?
        public var effort: String?
        public var isolation: Isolation
        public init(model: String? = nil, mode: String? = nil, effort: String? = nil, isolation: Isolation = .sameDirectory) {
            self.model = model; self.mode = mode; self.effort = effort; self.isolation = isolation
        }
        var description: String {
            "model \(model ?? "default"), mode \(mode ?? "default"), effort \(effort ?? "default"), "
                + "isolation \(isolation == .jjWorkspace ? "jj" : isolation == .gitWorktree ? "git" : "same")"
        }
    }

    /// The only commands the helper may run: read-only GitHub lookups.
    static let allowedTools = ["Bash(gh pr view:*)", "Bash(gh pr list:*)", "Bash(gh pr checks:*)", "Bash(gh issue view:*)",
                               "Bash(gh issue list:*)", "Bash(gh repo view:*)", "Bash(gh run list:*)", "Bash(gh run view:*)"]

    /// Read-only local lookups for questions about the machine or Dashy itself ("how many archived agents are
    /// there?"). Only for the answer path: an agent pick never needs them. Nothing here writes, deletes or runs
    /// user code (no `find`/`fd`, which can `-exec`).
    static let shellTools = [
        "Bash(dashy-cli agents:*)", "Bash(dashy-cli show:*)", "Bash(dashy-cli schedule ls:*)", "Bash(dashy-cli ping:*)",
        "Bash(ls:*)", "Bash(cat:*)", "Bash(head:*)", "Bash(tail:*)", "Bash(wc:*)", "Bash(rg:*)", "Bash(jq:*)",
        "Bash(sort:*)", "Bash(uniq:*)", "Bash(date:*)", "Bash(pwd:*)", "Bash(du:*)", "Bash(df:*)", "Bash(uname:*)",
        "Bash(sw_vers:*)", "Bash(which:*)", "Bash(pgrep:*)",
        "Bash(jj log:*)", "Bash(jj status:*)", "Bash(jj show:*)", "Bash(jj diff:*)", "Bash(jj bookmark list:*)",
        "Bash(git log:*)", "Bash(git status:*)", "Bash(git show:*)", "Bash(git diff:*)", "Bash(git branch:*)",
    ]

    /// What the helper returns: a plain answer shown in the panel, or the picks for an agent.
    public enum Outcome: Equatable, Sendable {
        case answer(String, sources: [String])
        case agent(QuickStartPlan)
    }

    /// Read-only web tools, for answers that may have changed (populations, prices, versions).
    static let webTools = ["WebSearch", "WebFetch"]

    static let decide = """
        First decide "kind". Reply {"kind": "answer", "answer": "<markdown>", "sources": ["<url or name>"]} when the \
        task is a question that a few quick lookups settle, and nothing has to be changed, written, run or studied in \
        depth. Four ways to look things up, a handful of calls in all: your own knowledge; WebSearch or WebFetch for \
        anything that may have changed (populations, prices, versions, news); read-only `gh` commands for GitHub \
        questions (`gh pr view <url> --json state,mergedAt,mergedBy,title,reviewDecision,statusCheckRollup`, `gh pr \
        checks`, `gh issue view`, `gh repo view`, `gh run list`); and read-only shell commands for questions about this \
        machine, its files, a repo or Dashy itself (`ls`, `cat`, `head`, `tail`, `wc`, `rg`, `jq`, `sort`, `uniq`, \
        `date`, `du`, `df`, `jj log|status|show|diff`, `git log|status|show|diff|branch`, and \
        `dashy-cli agents [--all] [--state archived|working|idle|done|needs-you|error] [--json]`, `dashy-cli show`, \
        `dashy-cli schedule ls`). You start in a temp folder, so use absolute paths or the repo list below, and \
        `cd <repo> && …` for jj and git. "How many archived agents are there?" is `dashy-cli agents --all --state \
        archived | wc -l`, an answer. Anything you can settle with a few such lookups and nothing changed is an \
        answer, even if it needs the shell. A question that has a pull request, issue or repo link in it \
        ("is this PR merged?", "what's the status of #123?", "did CI pass?") is an answer: look it up and say. List \
        what you used in sources. Keep the answer to a few sentences. Otherwise reply {"kind": "agent", ...} with the \
        fields below: it asks to change, write, run, review, investigate or debug something, or needs reading code or \
        several steps. When unsure, it is an agent.

        """

    static let answerOnly = """
        You are a full coding agent, but the user asked for the answer right here in a small panel. Do the work yourself \
        with any of your tools (read code, search, run read-only commands, fetch the web, use `gh`), but do not start a \
        new agent, session, worktree, jj workspace or branch, and leave the working tree as you found it unless the task \
        itself asks for a change. When done, reply with one JSON object and nothing else: \
        {"kind": "answer", "answer": "<markdown>", "sources": ["<url, file or name>"]}. Keep the answer short and list what \
        you used in sources.

        """

    static let agentOnly = "The user asked for an agent: reply with \"kind\": \"agent\" and the fields below, always.\n\n"

    static var instructions: String { instructions(for: .claude) }

    /// The routing prompt for a new agent on `provider`: its own models, modes and efforts. Claude's rubric names
    /// opus, sonnet and haiku; another provider's models are only listed, so the pick is by size and name.
    static func instructions(for provider: ProviderID) -> String {
        let models = models(for: provider), modes = modes(for: provider), efforts = efforts(for: provider)
        let claude = provider == .claude
        let modeValues = modes.isEmpty ? ["default"] : modes
        let modelRule = claude
            ? "model: opus for search-heavy or hard work (design, debugging, hunting through a big codebase, big refactors, reviews of large changes), sonnet for ordinary coding, haiku for lookups and small chores."
            : "model: only from the list, a larger one for hard work and a smaller one for lookups and small chores; default when unsure."
        let modeRule = claude
            ? "mode: plan if the task asks for a plan or design first; auto only if it says to just do it unattended."
            : "mode: plan if the task asks for a plan or design first and the list has it; otherwise default."
        let effortRule = efforts.isEmpty ? "effort: always default." :
            "effort: low for trivial chores, high for reviews and debugging, xhigh or max only if the task asks for deep thinking."
        return """
        You route a short task to a coding agent in Dashy. Reply with one JSON object and nothing else:
        {"kind": "agent", "project": "<path from the list>", "model": "\((models + ["default"]).joined(separator: "|"))", "mode": "\(modeValues.joined(separator: "|"))", \
        "effort": "\((efforts + ["default"]).joined(separator: "|"))", "isolation": "same|jj|git|default", "context": "<optional>", \
        "startAt": "<optional, YYYY-MM-DDTHH:MM>"}

        The user has defaults (given below). "default" keeps them, and that is the right answer unless the task gives \
        a reason to change one. Change only what the task calls for.

        project: copy one path from the list exactly. Prefer the "matches the link" repo, then a repo whose name or \
        owner/repo the task mentions, then the first repos listed (the most recent).
        \(modelRule)
        \(modeRule)
        \(effortRule)
        isolation: jj or git (matching the repo, only if it has that) when the task changes files and shouldn't disturb \
        the main checkout, such as reviewing a pull request or a branch.
        startAt: only when the task says to do it later ("tomorrow morning", "in 3 weeks", "Monday 9am", "check again in \
        an hour"). Work it out from the Now line, in the user's local time; morning is 09:00, afternoon 14:00 and evening \
        18:00 unless a time is given. Leave it out when the task has no such wish.
        context: at most three short lines for the agent that will do the task, only things you found out that help it \
        start (a pull request's branch, size and main files, the issue's gist). Leave it out if you found nothing.

        You may look something up before answering, but only a very little: at most two read-only `gh` commands \
        (`gh pr view <url> --json title,additions,deletions,changedFiles,headRefName`, `gh issue view`, `gh repo view`), just enough to pick the model and \
        write the context. Never investigate the code, and never run anything else. Skip the lookup when the task is \
        clear without it.
        """
    }

    /// The text the helper gets: the task, the defaults, the link match if any, and the repos it can pick from.
    static func input(text: String, defaults: Defaults = Defaults(), candidates: [Candidate], linked: [Candidate],
                      previous: (question: String, answer: String)? = nil, now: Date = Date()) -> String
    {
        var s = ""
        if let previous {
            s += "Earlier in this conversation (for follow-ups like \"and China?\"):\nQ: \(previous.question)\nA: \(previous.answer.prefix(800))\n\n"
        }
        s += "Task:\n\(text)\n\nNow: \(nowLine(now))\nUser defaults: \(defaults.description)\n\n"
        if !linked.isEmpty {
            s += "Repos matching the link in the task (matches the link):\n"
            s += linked.map { "- \($0.path)" }.joined(separator: "\n") + "\n\n"
        }
        s += "Repos (most recent first), as path | remotes | vcs:\n"
        for c in candidates.prefix(200) {
            let vcs = c.hasJJ ? "jj" : c.hasGit ? "git" : "-"
            s += "\(c.path) | \(c.slugs.joined(separator: ",")) | \(vcs)\n"
        }
        return s
    }

    /// "Fri 2026-11-27 11:40 (UTC+05:30)": the local time the helper resolves "tomorrow" against.
    static func nowLine(_ now: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE yyyy-MM-dd HH:mm"
        let zone = TimeZone.current.secondsFromGMT(for: now)
        let sign = zone < 0 ? "-" : "+"
        return "\(f.string(from: now)) (UTC\(sign)\(String(format: "%02d:%02d", abs(zone) / 3600, abs(zone) / 60 % 60)))"
    }

    /// "2026-11-28T09:00" as local time; nil unless it is a real time between a minute and five years from `now`.
    static func startTime(_ text: String?, now: Date) -> Date? {
        guard let text = text?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        guard let d = f.date(from: String(text.prefix(16))), d > now.addingTimeInterval(60),
              d < now.addingTimeInterval(5 * 365 * 86400) else { return nil }
        return d
    }

    /// An answer, or the picks for an agent. `forceAgent` ignores an answer the helper gave anyway; `forceAnswer`
    /// never starts an agent and takes a reply that isn't JSON as the answer itself.
    public static func outcome(_ reply: String, defaults: Defaults = Defaults(), candidates: [Candidate], linked: [Candidate],
                               forceAgent: Bool = false, forceAnswer: Bool = false, provider: ProviderID = .claude) throws -> Outcome
    {
        // A session can talk before the JSON ("Let me look that up…"): start at the last `{"kind"`.
        var raw = reply
        if let r = reply.range(of: #"\{\s*"kind""#, options: [.regularExpression, .backwards]) { raw = String(reply[r.lowerBound...]) }
        if !forceAgent, let open = raw.firstIndex(of: "{"), let close = raw.lastIndex(of: "}"), open < close,
           let json = try? JSONValue.parse(Data(raw[open ... close].utf8)), json["kind"]?.stringValue == "answer"
        {
            guard let answer = json["answer"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !answer.isEmpty
            else { throw Failure.unreadable }
            let sources = json["sources"]?.arrayValue?.compactMap(\.stringValue).filter { !$0.isEmpty } ?? []
            return .answer(answer, sources: Array(sources.prefix(4)))
        }
        if forceAnswer {
            let plain = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !plain.isEmpty else { throw Failure.unreadable }
            return .answer(plain, sources: [])
        }
        return .agent(try parse(raw, defaults: defaults, candidates: candidates, linked: linked, provider: provider))
    }

    /// Check the helper's answer against the real folders and settings. Anything it got wrong falls back to the
    /// default (or to the link match for the folder), so a sloppy answer still starts something sensible.
    public static func parse(_ raw: String, defaults: Defaults = Defaults(), candidates: [Candidate],
                             linked: [Candidate], now: Date = Date(), provider: ProviderID = .claude) throws -> QuickStartPlan
    {
        guard let open = raw.firstIndex(of: "{"), let close = raw.lastIndex(of: "}"), open < close,
              let json = try? JSONValue.parse(Data(raw[open ... close].utf8)) else { throw Failure.unreadable }
        let byPath = Dictionary(candidates.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        var chosen: Candidate?
        if let p = json["project"]?.stringValue {
            let expanded = (p as NSString).expandingTildeInPath
            chosen = byPath[expanded]
            if chosen == nil, FileManager.default.fileExists(atPath: expanded) {
                chosen = Candidate(path: expanded, slugs: [], hasJJ: FileManager.default.fileExists(atPath: expanded + "/.jj"),
                                   hasGit: FileManager.default.fileExists(atPath: expanded + "/.git"))
            }
        }
        if chosen == nil, linked.count == 1 { chosen = linked[0] }
        guard let project = chosen else { throw Failure.noProject }

        func pick(_ key: String, from allowed: [String]) -> String? {
            guard let v = json[key]?.stringValue, v != "default", allowed.contains(v) else { return nil }
            return v
        }
        var isolation = defaults.isolation
        switch json["isolation"]?.stringValue {
        case "same": isolation = .sameDirectory
        case "jj" where project.hasJJ: isolation = .jjWorkspace
        case "git" where project.hasGit && !project.hasJJ: isolation = .gitWorktree
        // jj is asked for on a repo that only has git, or the other way round: use what is there.
        case "jj" where project.hasGit, "git" where project.hasGit: isolation = .gitWorktree
        default: break
        }
        var context = json["context"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let c = context, c.isEmpty { context = nil }
        // Where it wasn't told to change anything, the plan carries no value, so the app's own default applies.
        return QuickStartPlan(projectPath: project.path, model: pick("model", from: models(for: provider)), mode: pick("mode", from: modes(for: provider)),
                              effort: pick("effort", from: efforts(for: provider)), isolation: isolation, context: context.map { String($0.prefix(600)) },
                              startAt: startTime(json["startAt"]?.stringValue, now: now))
    }

    /// Everything one helper run needs: its system prompt, the task text, the checking data and the session limits.
    public struct Prepared: Sendable {
        public var system: String
        public var input: String
        public var candidates: [Candidate]
        public var linked: [Candidate]
        public var defaults: Defaults
        public var forceAgent: Bool
        public var forceAnswer: Bool
        /// The provider the new agent will run on, so a plan is checked against its models and modes.
        public var agentProvider: ProviderID = .claude
        /// `_meta` for `session/new`: the system prompt and the tool limits.
        public var meta: JSONValue
    }

    public static func prepare(text: String, defaults: Defaults = Defaults(), recents: [String], scanned: [String],
                               forceAgent: Bool = false, forceAnswer: Bool = false,
                               previous: (question: String, answer: String)? = nil, provider: ProviderID = .claude) -> Prepared
    {
        let all = forceAnswer ? [] : candidates(recents: recents, scanned: scanned)
        let linked = matches(for: text, in: all)
        let system = forceAnswer ? answerOnly : (forceAgent ? agentOnly : decide) + instructions(for: provider)
        return Prepared(system: system, input: input(text: text, defaults: defaults, candidates: all, linked: linked, previous: previous),
                        candidates: all, linked: linked, defaults: defaults, forceAgent: forceAgent, forceAnswer: forceAnswer, agentProvider: provider,
                        meta: sessionMeta(system: system, forceAgent: forceAgent, forceAnswer: forceAnswer))
    }

    /// The first message for a provider with no `_meta` system prompt: the rules first, then the task. It also
    /// says to stay read-only, since only Claude's helper has its tools narrowed.
    static func plainInput(_ p: Prepared) -> String {
        p.system + "\nYou are read-only: do not edit files, run commands that change anything, or start other agents.\n\n" + p.input
    }

    /// The helper is an ordinary haiku session on the shared adapter, narrowed to Bash (read-only `gh` only) and,
    /// unless an agent was asked for, the web tools. It saves nothing and ignores the user's settings and hooks;
    /// anything else it asks for is refused (`AgentStore.quickAsk`).
    static func sessionMeta(system: String, forceAgent: Bool, forceAnswer: Bool = false) -> JSONValue {
        // ⌘⇧↩: no tool limits and the user's own settings; the system prompt is the only control.
        if forceAnswer {
            let options: JSONValue = ["settingSources": .array([.string("user")]), "persistSession": false]
            return ["systemPrompt": .string(system), "claudeCode": ["options": options]]
        }
        let tools = forceAgent ? ["Bash"] : ["Bash"] + webTools
        let allowed = allowedTools + (forceAgent ? [] : webTools + shellTools)
        let options: JSONValue = [
            "tools": .array(tools.map { .string($0) }),
            "allowedTools": .array(allowed.map { .string($0) }),
            "settingSources": .array([]),
            "persistSession": false,
            "maxBudgetUsd": 0.25,
        ]
        return ["systemPrompt": .string(system), "claudeCode": ["options": options]]
    }

    /// The answer text so far, from a reply that is still being written as `{"kind":"answer","answer":"…`. Nil
    /// until the answer starts, so the panel shows nothing for an agent outcome.
    public static func partialAnswer(in raw: String) -> String? {
        guard let key = raw.range(of: #""answer"\s*:\s*""#, options: .regularExpression) else { return nil }
        var out = ""
        var escaped = false
        var unicode: String?
        for c in raw[key.upperBound...] {
            if let u = unicode {
                let u2 = u + String(c)
                if u2.count == 4 {
                    if let v = UInt32(u2, radix: 16), let s = Unicode.Scalar(v) { out.unicodeScalars.append(s) }
                    unicode = nil
                } else { unicode = u2 }
            } else if escaped {
                escaped = false
                switch c {
                case "n": out.append("\n")
                case "t": out.append("\t")
                case "u": unicode = ""
                default: out.append(c)
                }
            } else if c == "\\" {
                escaped = true
            } else if c == "\"" {
                break
            } else {
                out.append(c)
            }
        }
        return out
    }
}
