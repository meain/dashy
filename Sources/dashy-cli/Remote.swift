import DashyCore
import Foundation

// Remote control of the running Dashy app. See `dashy-cli help`.

let remoteHelp = """
dashy-cli — control the running Dashy app

  agents [--all] [--state STATE] [--schedule NAME] [--bookmarked]   list agents (--all adds archived)
  show AGENT [--tail N]                   status, pending requests and the last N messages
  new "prompt" [--project DIR] [--isolation same|jj|git] [--model M] [--mode MODE]
      [--effort E] [--title T] [--attach PATH]... [--plan] [--wait [--timeout SECONDS]]
                                          start an agent (--plan creates it without starting; --attach adds a file path to the message, repeatable)
                                          model: \(AgentOptions.shared.values(.model).joined(separator: " ")); mode: \(AgentOptions.shared.values(.mode).joined(separator: " ")); effort: \(AgentOptions.shared.values(.effort).joined(separator: " "))
  new --resume SESSION_ID ["prompt"] [--project DIR] [...]   continue a Claude Code session as a new agent (run it from, or pass, the project the session ran in; the prompt is optional)
  send AGENT "text" [--attach PATH]... [--interrupt] [--wait [--timeout SECONDS]]  message an agent (starts it if needed; an archived one needs unarchive first)
  wait AGENT [--timeout SECONDS]          block until it finishes, needs you, or times out (default 600 s, 0 waits forever)
                                          --wait on new, send and fork does the same wait, with the same --timeout and exit codes
  approve AGENT [--always] [--request ID] [--option ID]   allow a pending permission
  deny AGENT [--request ID]               reject a pending permission
  stop AGENT                              cancel the running turn
  begin AGENT [--plan]                    start a planned agent (--plan: in plan mode)
  set AGENT [--model M] [--mode MODE] [--effort E]   change them on the agent (starts it if needed; a planned agent keeps them for its start)
  rename AGENT "title"                    change the title
  rewind AGENT [--entry ID | --turn N]    cut the conversation back, files untouched: before a user message (default: the last one, whose text is printed) or after an agent message; ids are in show --json
  summarize AGENT (--entry ID | --turn N) replace everything after an agent message (or turn N's last reply) with a summary the agent writes
  unarchive AGENT                         bring an archived agent back
  note list [--query Q] [--language EXT] [--archived|--active]   the notes drawer's notes
  note read ID  |  note create "text" [--language EXT]  |  note delete ID  |  note pin ID [--off]  |  note archive ID [--off]
  note edit ID (--text T | --find F --replace R | --append A) [--language EXT]   replace all, swap one unique piece, or add to the end
                                          ID is a note id or a unique prefix of 3+ characters; delete moves the file to the notes .trash
  link new "prompt" [--project DIR] [--isolation same|jj|git] [--mode M] [--model M] [--effort E] [--title T]
  link quick "prompt"  |  link send AGENT "text"  |  link open AGENT [--tab thread|widgets|files]
                                          print a dashy:// URL (encoded; the app needn't be running). new pre-fills the New Agent sheet, quick opens the ⇧⌘N quick-agent panel with the text filled in (↩ lets the helper pick the folder), send fills the agent's message box; none acts until you press the key
  remote [pair]                           phone remote: status, or a fresh pairing code and link
  board [ls] [--unread] [--all] [--limit N]   the message board: entries background agents posted (--all adds done ones)
  board show ID                           an entry in full, with its thread
  board reply ID "text"                   reply on an entry: wakes the agent that posted it, from the archive if needed (a deleted one gets a new agent)
  board done ID [--off]  |  board unread ID  |  board rm ID  |  board fork ID ["text"]
                                          mark done (--off reopens), mark unread, delete, or start a new agent from the entry
  bookmark AGENT [--off]                  keep a chat findable: a bookmark survives archiving
  pin AGENT [--off]                       show it in the Pinned section at the top of Overview
  env AGENT [--allow|--reload|--skip]   direnv environment: state, run direnv allow, reload it, or skip direnv for the project
  tag AGENT ["text"]                    label shown on the card, coloured by its hash; no text removes it
  archive AGENT [--remove-workspace]
  delete AGENT [--remove-workspace]       permanently remove an archived agent (archive it first)
  fork AGENT ["prompt"] [--title T] [--wait [--timeout SECONDS]]   copy the conversation into a new agent, optionally sending a prompt
  compact AGENT [--undo|--redo|--list]   compact the conversation now (starts the agent if needed); --undo brings the full history back in a new session, --redo goes back to the compacted one, --list shows the compactions
  btw AGENT "question" ["follow-up" ...]       side question(s) answered by a throwaway fork; nothing reaches the agent
  schedule add NAME --when "every 30m|hourly|daily 09:00|weekdays 09:00|0 9 * * 1-5" --project DIR "prompt"
      [--isolation ..] [--model ..] [--mode ..] [--effort ..] [--catch-up]   run a prompt on a timer, as a new agent each time
  schedule edit NAME|ID [--name N] [--prompt P] [--when SPEC] [--project DIR] [--isolation ..] [--model ..] [--mode ..]
      [--effort ..] [--catch-up|--no-catch-up]   change only what you pass; "default" clears model, mode or effort
  schedule ls | runs REF | rm REF | run REF | pause REF | resume REF
  ping                                   is Dashy up?
  mcp                                    MCP server on stdio for one agent (needs DASHY_AGENT_ID; Dashy starts it for its agents)
  help | --help | -h                     this text (also what a bare dashy-cli prints)

AGENT is an id, an id prefix (4+ characters) or part of the title. A "-" for prompt or text reads stdin.
--json prints the raw result on stdout. Errors and usage always go to stderr as plain text (stdout stays empty).
A flag the command doesn't take is an error, not ignored.
Exit codes, with or without --json: 0 done, 1 failed, 2 usage (unknown command or flag), 3 needs you, 4 timed out.

Dev harness (these start their own adapter and real sessions, apart from preview; none touches the running app):
  handshake | list | prompt "text" | resume SESSION_ID "text" | session "text" | quickask "text" | preview SESSION_ID
  store | shared | rewind | summarize (without an AGENT) | compactcheck | control
      [--cwd DIR] [--model M] [--mode MODE] [--permission allow|deny|cancel] [--answer first|skip|cancel] [--trace] [--stop-background]
States: needs-you error working starting done background idle planned archived.
"""

struct RemoteArgs {
    var positional: [String] = []
    var flags: [String: String] = [:]
    var switches: Set<String> = []
    var attachments: [String] = []
    /// Every flag name given, switch or not, in the order typed.
    var given: [String] = []

    /// Flags that take no value. A name missing here is read as `--name VALUE` and swallows the next argument.
    static let switchNames: Set<String> = ["all", "json", "plan", "wait", "interrupt", "always", "remove-workspace", "catch-up", "no-catch-up", "off", "bookmarked", "allow", "reload", "skip", "unread", "undo", "redo", "list", "help", "archived", "active"]

    /// The flags a remote command reads, besides `--json`. `link`, `board`, `note` and `schedule` depend on their first word.
    static func allowedFlags(_ cmd: String, _ positional: [String]) -> Set<String> {
        let sub = positional.first ?? ""
        switch cmd {
        case "agents": return ["all", "state", "schedule", "bookmarked"]
        case "show": return ["tail"]
        case "new": return ["project", "isolation", "model", "mode", "effort", "title", "attach", "plan", "wait", "timeout", "resume"]
        case "set": return ["model", "mode", "effort"]
        case "rewind", "summarize": return ["entry", "turn"]
        case "unarchive", "rename": return []
        case "note":
            switch sub {
            case "list", "ls", "": return ["query", "language", "archived", "active"]
            case "create": return ["language"]
            case "edit": return ["text", "find", "replace", "append", "language"]
            case "pin", "archive": return ["off"]
            default: return []
            }
        case "send": return ["attach", "interrupt", "wait", "timeout"]
        case "wait": return ["timeout"]
        case "approve": return ["always", "request", "option"]
        case "deny": return ["request"]
        case "begin": return ["plan"]
        case "archive", "delete": return ["remove-workspace"]
        case "fork": return ["title", "wait", "timeout"]
        case "compact": return ["undo", "redo", "list"]
        case "bookmark", "pin": return ["off"]
        case "env": return ["allow", "reload", "skip"]
        case "link":
            switch sub {
            case "new": return ["project", "isolation", "mode", "model", "effort", "title"]
            case "open": return ["tab"]
            default: return []
            }
        case "board":
            switch sub {
            case "done": return ["off"]
            case "show", "reply", "unread", "rm", "fork": return []
            default: return ["unread", "all", "limit"]
            }
        case "schedule":
            let common: Set<String> = ["when", "every", "cron", "project", "isolation", "model", "mode", "effort", "catch-up"]
            switch sub {
            case "add": return common
            case "edit": return common.union(["name", "prompt", "no-catch-up"])
            default: return []
            }
        default: return []
        }
    }

    /// The flags given that `cmd` doesn't read, in the order typed.
    func unknownFlags(for cmd: String) -> [String] {
        let allowed = Self.allowedFlags(cmd, positional).union(["json"])
        return given.filter { !allowed.contains($0) }
    }

    init(_ args: [String]) {
        var i = 0
        while i < args.count {
            let a = args[i]
            if a.hasPrefix("--"), a.count > 2 {
                let name = String(a.dropFirst(2))
                if !given.contains(name) { given.append(name) }
                if Self.switchNames.contains(name) {
                    switches.insert(name)
                } else {
                    i += 1
                    let v = i < args.count ? args[i] : ""
                    flags[name] = v
                    if name == "attach" { attachments.append(v) }
                }
            } else {
                positional.append(a)
            }
            i += 1
        }
    }

    func flag(_ n: String) -> String? { flags[n] }
    func has(_ n: String) -> Bool { switches.contains(n) }

    /// Every --attach PATH, as absolute paths (the app's working directory isn't ours).
    var attachmentPaths: JSONValue {
        .array(attachments.map { .string(URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).standardized.path) })
    }
}

func readText(_ s: String) -> String {
    guard s == "-" else { return s }
    return String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

func printJSON(_ v: JSONValue) {
    let e = JSONEncoder()
    e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    if let d = try? e.encode(v) { out(String(decoding: d, as: UTF8.self)) }
}

func short(_ id: String?) -> String { String((id ?? "").prefix(8)) }

func oneLine(_ s: String?, _ n: Int) -> String {
    let t = (s ?? "").replacingOccurrences(of: "\n", with: " ")
    return t.count > n ? String(t.prefix(n - 1)) + "…" : t
}

func money(_ v: JSONValue?) -> String { String(format: "$%.2f", v?.doubleValue ?? 0) }

private func printAgents(_ list: [JSONValue]) {
    if list.isEmpty { out("no agents"); return }
    for a in list {
        let state = (a["state"]?.stringValue ?? "").padding(toLength: 9, withPad: " ", startingAt: 0)
        let project = URL(fileURLWithPath: a["project"]?.stringValue ?? "").lastPathComponent.padding(toLength: 16, withPad: " ", startingAt: 0)
        out("\(short(a["id"]?.stringValue))  \(state) \(money(a["cost"]).padding(toLength: 6, withPad: " ", startingAt: 0)) \(project) \(oneLine(a["title"]?.stringValue, 60))")
    }
}

private func printPending(_ r: JSONValue?) {
    for p in r?.arrayValue ?? [] {
        out("pending [\(short(p["id"]?.stringValue))] \(p["kind"]?.stringValue ?? ""): \(p["summary"]?.stringValue ?? "")")
        for o in p["options"]?.arrayValue ?? [] { out("  option \(o["id"]?.stringValue ?? ""): \(o["name"]?.stringValue ?? "") (\(o["kind"]?.stringValue ?? ""))") }
        for q in p["questions"]?.arrayValue ?? [] {
            out("  question: \(q["question"]?.stringValue ?? "")")
            for o in q["options"]?.arrayValue ?? [] { out("    - \(o.stringValue ?? "")") }
        }
    }
}

private func printAgent(_ a: JSONValue) {
    out("\(short(a["id"]?.stringValue))  \(a["state"]?.stringValue ?? "")  \(a["title"]?.stringValue ?? "")")
    if a["bookmarked"]?.boolValue == true { out("bookmarked") }
    if a["pinned"]?.boolValue == true { out("pinned") }
    if let t = a["tag"]?.stringValue { out("tag: \(t)") }
    out("project: \(a["project"]?.stringValue ?? "")  cwd: \(a["cwd"]?.stringValue ?? "")")
    out("model: \(a["model"]?.stringValue ?? "-")  mode: \(a["mode"]?.stringValue ?? "-")  turn: \(a["turn"]?.intValue ?? 0)  cost: \(money(a["cost"]))")
    if let e = a["error"]?.stringValue { out("error: \(e)") }
    if let e = a["env"]?.stringValue, e != "off" { out("env: \(e)") }
    if let p = a["plannedPrompt"]?.stringValue { out("planned: \(p)") }
    let files = a["changedFiles"]?.arrayValue ?? []
    if !files.isEmpty { out("changed: \(files.compactMap(\.stringValue).joined(separator: ", "))") }
    printPending(a["pendingRequests"])
    for m in a["transcript"]?.arrayValue ?? [] {
        out("\n[\(m["role"]?.stringValue ?? "")] \(m["text"]?.stringValue ?? "")")
    }
}

/// The exit code for a `wait` reason, the same with or without `--json`.
func waitExitCode(_ reason: String) -> Int32 {
    switch reason {
    case "needs-you": return 3
    case "timeout": return 4
    case "error": return 1
    default: return 0
    }
}

/// The result of `wait`: what happened, then the agent's last reply (or the raw result with `--json`).
private func printWait(_ r: JSONValue, json: Bool) -> Int32 {
    let reason = r["reason"]?.stringValue ?? ""
    if json { printJSON(r); return waitExitCode(reason) }
    out("\(reason): \(r["title"]?.stringValue ?? "") (\(r["state"]?.stringValue ?? ""), \(money(r["cost"])))")
    printPending(r["pendingRequests"])
    if let m = r["lastMessage"]?.stringValue { out("\n" + m) }
    return waitExitCode(reason)
}

/// `wait` on an agent id, with `--timeout` passed through (the app's default is 600 seconds).
private func waitFor(_ id: String, _ a: RemoteArgs, json: Bool) async throws -> Int32 {
    var args: JSONValue = ["agent": .string(id)]
    if let t = a.flag("timeout").flatMap(Double.init) { args = args.setting("timeout", .double(t)) }
    return printWait(try await ControlClient.call("wait", args), json: json)
}

func runRemote(_ argv: [String]) async -> Int32? {
    guard let cmd = argv.first else { return nil }
    if cmd == "mcp" {
        // The adapter runs this per agent session; stdout is the MCP stream, so print nothing else.
        guard let id = ProcessInfo.processInfo.environment["DASHY_AGENT_ID"], !id.isEmpty else {
            FileHandle.standardError.write(Data("dashy-cli mcp: DASHY_AGENT_ID is not set (the app sets it)\n".utf8))
            return 2
        }
        await MCPServer(agentId: id).run()
        return 0
    }
    let known: Set<String> = ["agents", "show", "new", "send", "wait", "approve", "deny", "stop", "begin", "archive", "delete", "fork", "compact", "btw", "bookmark", "pin", "tag", "env", "schedule", "remote", "link", "ping", "help", "board",
                              "unarchive", "rename", "set", "rewind", "summarize", "note"]
    guard known.contains(cmd) else { return nil }
    let a = RemoteArgs(Array(argv.dropFirst()))
    // `rewind` and `summarize` without an agent are the dev harness checks of the same name (make e2e).
    // Any of the remote command's own flags means the remote one, so a forgotten AGENT is a usage error,
    // not a real adapter run.
    if cmd == "rewind" || cmd == "summarize", a.positional.isEmpty,
       !a.given.contains(where: ["entry", "turn", "json", "help"].contains) { return nil }
    let json = a.has("json")
    // `-h` only when it is the whole rest of the line, so a message that is "-h" still goes through.
    if a.has("help") || Array(argv.dropFirst()) == ["-h"] { out(remoteHelp); return 0 }
    // A flag the command doesn't read is a typo, not something to ignore: `archive X --remove-worktree`
    // would archive without removing anything.
    let unknown = a.unknownFlags(for: cmd)
    if !unknown.isEmpty {
        let allowed = RemoteArgs.allowedFlags(cmd, a.positional).sorted() + ["json"]
        errOut("dashy-cli \(cmd): unknown flag\(unknown.count == 1 ? "" : "s") \(unknown.map { "--" + $0 }.joined(separator: ", ")) (it takes \(allowed.map { "--" + $0 }.joined(separator: ", "))). See dashy-cli help.")
        return 2
    }

    func usage(_ s: String) -> Int32 { errOut("usage: dashy-cli \(s)"); return 2 }
    func agentRef() -> String? { a.positional.first }
    // A --timeout that isn't a number would otherwise be dropped for the 600 s default.
    if let t = a.flag("timeout"), Double(t) == nil {
        errOut("dashy-cli \(cmd): --timeout takes a number of seconds, got \"\(t)\"")
        return 2
    }
    if a.flag("timeout") != nil, cmd != "wait", !a.has("wait") {
        errOut("dashy-cli \(cmd): --timeout only applies with --wait")
        return 2
    }
    if let t = a.flag("turn"), Int(t) == nil {
        errOut("dashy-cli \(cmd): --turn takes a turn number, got \"\(t)\"")
        return 2
    }

    do {
        switch cmd {
        case "help":
            out(remoteHelp)
        case "link":
            // Builds a dashy:// URL; the app doesn't need to be running.
            let scheme = DashyPaths.isDebugInstance ? "dashy-debug" : "dashy"
            let action: LinkAction
            switch a.positional.first {
            case "new" where a.positional.count == 2:
                let project = a.flag("project").map { ($0 as NSString).expandingTildeInPath }
                let iso = a.flag("isolation")
                action = .new(LinkNew(prompt: readText(a.positional[1]).trimmingCharacters(in: .whitespacesAndNewlines), project: project,
                                      isolation: iso.flatMap { ["same": Isolation.sameDirectory, "jj": .jjWorkspace, "git": .gitWorktree][$0] },
                                      mode: a.flag("mode"), model: a.flag("model"), effort: a.flag("effort"), title: a.flag("title")))
                if let iso, !["same", "jj", "git"].contains(iso) { return usage("link new: isolation is same, jj or git") }
            case "quick" where a.positional.count == 2:
                action = .quick(prompt: readText(a.positional[1]).trimmingCharacters(in: .whitespacesAndNewlines))
            case "send" where a.positional.count == 3:
                action = .send(agent: a.positional[1], text: readText(a.positional[2]).trimmingCharacters(in: .whitespacesAndNewlines))
            case "open" where a.positional.count == 2:
                action = .open(agent: a.positional[1], tab: a.flag("tab"))
            default:
                return usage("link new \"prompt\" [--project DIR] [--isolation same|jj|git] [--mode M] [--model M] [--effort E] [--title T]\n       dashy-cli link quick \"prompt\"\n       dashy-cli link send AGENT \"text\"\n       dashy-cli link open AGENT [--tab thread|widgets|files]")
            }
            out(try LinkRouter.url(for: action, scheme: scheme).absoluteString)
        case "ping":
            let r = try await ControlClient.call("ping")
            out("Dashy is up (pid \(r["pid"]?.intValue ?? 0), \(r["agents"]?.intValue ?? 0) agents)")
        case "agents":
            var args: JSONValue = ["all": .bool(a.has("all"))]
            if let s = a.flag("state") { args = args.setting("state", .string(s)) }
            if let s = a.flag("schedule") { args = args.setting("schedule", .string(s)) }
            if a.has("bookmarked") { args = args.setting("bookmarked", .bool(true)) }
            let r = try await ControlClient.call("agents", args)
            if json { printJSON(r) } else { printAgents(r.arrayValue ?? []) }
        case "show":
            guard let ref = agentRef() else { return usage("show AGENT [--tail N]") }
            var args: JSONValue = ["agent": .string(ref)]
            if let t = a.flag("tail").flatMap(Int.init) { args = args.setting("tail", .int(t)) }
            let r = try await ControlClient.call("show", args)
            if json { printJSON(r) } else { printAgent(r) }
        case "new":
            let resume = a.flag("resume")
            let newUsage = "new \"prompt\" [--project DIR] [--isolation same|jj|git] [--model M] [--mode MODE] [--attach PATH]... [--plan] [--wait]\n       dashy-cli new --resume SESSION_ID [\"prompt\"] [--project DIR] [...]"
            guard a.positional.count == 1 || (resume != nil && a.positional.isEmpty) else { return usage(newUsage) }
            if let resume, resume.isEmpty || a.has("plan") { return usage(newUsage) }
            var args: JSONValue = ["prompt": .string(a.positional.first.map(readText) ?? ""), "attachments": a.attachmentPaths,
                                   "project": .string(((a.flag("project") ?? FileManager.default.currentDirectoryPath) as NSString).expandingTildeInPath),
                                   "plan": .bool(a.has("plan"))]
            for k in ["isolation", "model", "mode", "effort", "title", "resume"] { if let v = a.flag(k) { args = args.setting(k, .string(v)) } }
            let r = try await ControlClient.call("start", args)
            if json && !a.has("wait") { printJSON(r); return 0 }
            if !json { out("started \(short(r["id"]?.stringValue)) \(r["title"]?.stringValue ?? "")") }
            if a.has("wait"), let id = r["id"]?.stringValue { return try await waitFor(id, a, json: json) }
        case "send":
            guard a.positional.count == 2 else { return usage("send AGENT \"text\" [--attach PATH]... [--interrupt] [--wait [--timeout SECONDS]]") }
            let r = try await ControlClient.call("send", ["agent": .string(a.positional[0]), "text": .string(readText(a.positional[1])),
                                                          "attachments": a.attachmentPaths, "interrupt": .bool(a.has("interrupt"))])
            if !a.has("wait") {
                if json { printJSON(r) } else { out("sent to \(short(r["id"]?.stringValue)) \(r["title"]?.stringValue ?? "")") }
                return 0
            }
            // The id send resolved, not the typed reference: a retitle mid-turn could make that miss.
            return try await waitFor(r["id"]?.stringValue ?? a.positional[0], a, json: json)
        case "wait":
            guard let ref = agentRef() else { return usage("wait AGENT [--timeout SECONDS]") }
            return try await waitFor(ref, a, json: json)
        case "btw":
            guard a.positional.count >= 2 else { return usage("btw AGENT \"question\" [\"follow-up\" ...]") }
            let qs = a.positional.dropFirst().map { JSONValue.string(readText($0)) }
            let r = try await ControlClient.call("btw", ["agent": .string(a.positional[0]), "questions": .array(Array(qs))])
            if json { printJSON(r); return 0 }
            for t in r["turns"]?.arrayValue ?? [] {
                out("Q: \(t["question"]?.stringValue ?? "")")
                out(t["error"]?.stringValue.map { "error: \($0)" } ?? t["answer"]?.stringValue ?? "")
            }
            return 0
        case "fork":
            guard (1...2).contains(a.positional.count) else { return usage("fork AGENT [\"prompt\"] [--title T] [--wait]") }
            var args: JSONValue = ["agent": .string(a.positional[0])]
            if a.positional.count == 2 { args = args.setting("prompt", .string(readText(a.positional[1]))) }
            if let t = a.flag("title") { args = args.setting("title", .string(t)) }
            let r = try await ControlClient.call("fork", args)
            if json && !a.has("wait") { printJSON(r); return 0 }
            if !json { out("forked to \(short(r["id"]?.stringValue)) \(r["title"]?.stringValue ?? "")") }
            if a.has("wait"), let id = r["id"]?.stringValue { return try await waitFor(id, a, json: json) }
        case "remote":
            let r = try await ControlClient.call(a.positional.first == "pair" ? "remote-pair" : "remote-status")
            if json { printJSON(r); return 0 }
            out(r["running"]?.boolValue == true ? "remote on, port \(r["port"]?.intValue ?? 0)" : "remote off\(r["error"]?.stringValue.map { ": \($0)" } ?? "")")
            for u in r["urls"]?.arrayValue ?? [] { out("  \(u.stringValue ?? "")") }
            if let i = r["iroh"] {
                out(i["online"]?.boolValue == true ? "iroh online, endpoint \(i["id"]?.stringValue ?? "")" : "iroh \(i["error"]?.stringValue ?? "starting")")
            }
            if let c = r["code"]?.stringValue {
                out("pair code \(c) (5 minutes)")
                out("pair link \(r["link"]?.stringValue ?? "")")
                if let l = r["irohLink"]?.stringValue { out("iroh link \(l)") }
            }
            for d in r["devices"]?.arrayValue ?? [] { out("  phone \(d["name"]?.stringValue ?? "") \(d["connected"]?.boolValue == true ? "connected" : "")") }
        case "env":
            guard let ref = agentRef() else { return usage("env AGENT [--allow|--reload|--skip]") }
            var args: JSONValue = ["agent": .string(ref)]
            for k in ["allow", "reload", "skip"] where a.has(k) { args = args.setting("action", .string(k)) }
            let r = try await ControlClient.call("env", args)
            if json { printJSON(r) } else { out("env: \(r["env"]?.stringValue ?? "off")  state: \(r["state"]?.stringValue ?? "")") }
        case "board":
            let verbs: Set<String> = ["ls", "show", "reply", "done", "unread", "rm", "fork"]
            let verb = a.positional.first.flatMap { verbs.contains($0) ? $0 : nil } ?? "ls"
            let rest = verbs.contains(a.positional.first ?? "") ? Array(a.positional.dropFirst()) : a.positional
            let boardUsage = "board [ls] [--unread] [--all]  |  board show ID  |  board reply ID \"text\"  |  board done ID [--off]  |  board unread ID  |  board rm ID  |  board fork ID [\"text\"]"
            func id() -> String? { rest.first }
            switch verb {
            case "ls":
                var args: JSONValue = ["limit": .int(a.flag("limit").flatMap(Int.init) ?? 50)]
                if a.has("unread") { args = args.setting("status", "unread") }
                let r = try await ControlClient.call("board.ls", args)
                let list = (r.arrayValue ?? []).filter { a.has("all") || $0["status"]?.stringValue != "done" }
                if json { printJSON(.array(list)); break }
                if list.isEmpty { out("nothing on the board"); break }
                for e in list {
                    let n = e["replies"]?.intValue ?? 0
                    out("\(e["id"]?.stringValue ?? "")  \((e["status"]?.stringValue ?? "").padding(toLength: 6, withPad: " ", startingAt: 0)) \((e["kind"]?.stringValue ?? "").padding(toLength: 8, withPad: " ", startingAt: 0)) \(oneLine(e["title"]?.stringValue, 60))  [\(oneLine(e["source"]?.stringValue, 24))]\(n > 0 ? "  \(n) repl\(n == 1 ? "y" : "ies")" : "")")
                }
            case "show":
                guard let ref = id() else { return usage(boardUsage) }
                let e = try await ControlClient.call("board.read", ["id": .string(ref)])
                if json { printJSON(e); break }
                out("\(e["id"]?.stringValue ?? "")  \(e["status"]?.stringValue ?? "")  \(e["kind"]?.stringValue ?? "")  \(e["title"]?.stringValue ?? "")")
                out("from \(e["source"]?.stringValue ?? "") at \(e["posted"]?.stringValue ?? "")")
                for l in e["links"]?.arrayValue ?? [] { out("link: \(l.stringValue ?? "")") }
                out("")
                out(e["body"]?.stringValue ?? "")
                for t in e["thread"]?.arrayValue ?? [] { out("\n[\(t["author"]?.stringValue ?? "")] \(t["text"]?.stringValue ?? "")") }
            case "reply":
                guard rest.count == 2 else { return usage(boardUsage) }
                let r = try await ControlClient.call("board.say", ["id": .string(rest[0]), "text": .string(readText(rest[1]))])
                if json { printJSON(r) } else { out("replied on \"\(r["title"]?.stringValue ?? "")\" (\(r["woke"]?.stringValue ?? "agent") will answer)") }
            case "done", "unread":
                guard let ref = id() else { return usage(boardUsage) }
                var args: JSONValue = ["id": .string(ref)]
                args = verb == "done" ? args.setting("done", .bool(!a.has("off"))).setting("unread", false) : args.setting("unread", true)
                let r = try await ControlClient.call("board.mark", args)
                if json { printJSON(r) } else { out("\(verb == "done" ? (a.has("off") ? "reopened" : "done") : "unread"): \(r["title"]?.stringValue ?? "")") }
            case "rm":
                guard let ref = id() else { return usage(boardUsage) }
                let r = try await ControlClient.call("board.delete", ["id": .string(ref)])
                if json { printJSON(r) } else { out("deleted \(r["deleted"]?.stringValue ?? "")") }
            default:
                guard let ref = id() else { return usage(boardUsage) }
                var args: JSONValue = ["id": .string(ref)]
                if rest.count > 1 { args = args.setting("text", .string(readText(rest[1]))) }
                let r = try await ControlClient.call("board.fork", args)
                if json { printJSON(r) } else { out("started a new agent from \"\(r["title"]?.stringValue ?? "")\"") }
            }
        case "bookmark":
            guard let ref = agentRef() else { return usage("bookmark AGENT [--off]") }
            let r = try await ControlClient.call("bookmark", ["agent": .string(ref), "on": .bool(!a.has("off"))])
            if json { printJSON(r) } else { out("\(a.has("off") ? "removed bookmark from" : "bookmarked") \(r["title"]?.stringValue ?? "")") }
        case "pin":
            guard let ref = agentRef() else { return usage("pin AGENT [--off]") }
            let r = try await ControlClient.call("pin", ["agent": .string(ref), "on": .bool(!a.has("off"))])
            if json { printJSON(r) } else { out("\(a.has("off") ? "unpinned" : "pinned") \(r["title"]?.stringValue ?? "")") }
        case "tag":
            guard (1...2).contains(a.positional.count) else { return usage("tag AGENT [\"text\"]   (no text removes the tag)") }
            let text = a.positional.count == 2 ? a.positional[1] : ""
            let r = try await ControlClient.call("tag", ["agent": .string(a.positional[0]), "tag": .string(text)])
            if json { printJSON(r) } else { out("\(text.isEmpty ? "removed tag from" : "tagged") \(r["title"]?.stringValue ?? "")") }
        case "compact":
            guard let ref = agentRef() else { return usage("compact AGENT [--undo|--redo|--list]") }
            let action = a.has("undo") ? "undo" : a.has("redo") ? "redo" : a.has("list") ? "list" : "now"
            let r = try await ControlClient.call("compact", ["agent": .string(ref), "action": .string(action)])
            if json { printJSON(r); return 0 }
            func line(_ m: JSONValue) -> String {
                let sizes = CompactionText.sizes(before: m["tokensBefore"]?.intValue, after: m["tokensAfter"]?.intValue) ?? "?"
                let flags = [m["canUndo"]?.boolValue == true ? "undo" : nil, m["canRedo"]?.boolValue == true ? "redo" : nil].compactMap { $0 }
                return "\(short(m["id"]?.stringValue)) \(m["trigger"]?.stringValue ?? "") \(sizes)\(flags.isEmpty ? "" : "  [\(flags.joined(separator: ", "))]")"
            }
            if action == "list" {
                for m in r["compactions"]?.arrayValue ?? [] { out(line(m)) }
            } else if action == "now", let m = r["compaction"] {
                out("compacted: \(line(m))")
            } else {
                out("\(action) done\((r["compactions"]?.arrayValue?.last).map { ": " + line($0) } ?? "")")
            }
        case "unarchive":
            guard a.positional.count == 1 else { return usage("unarchive AGENT") }
            let r = try await ControlClient.call("unarchive", ["agent": .string(a.positional[0])])
            if json { printJSON(r) } else { out("unarchived \(short(r["id"]?.stringValue)) \(r["title"]?.stringValue ?? "")") }
        case "rename":
            guard a.positional.count == 2 else { return usage("rename AGENT \"title\"") }
            let r = try await ControlClient.call("rename", ["agent": .string(a.positional[0]), "title": .string(readText(a.positional[1]))])
            if json { printJSON(r) } else { out("renamed \(short(r["id"]?.stringValue)) to \(r["title"]?.stringValue ?? "")") }
        case "set":
            let setUsage = "set AGENT [--model M] [--mode MODE] [--effort E]"
            guard a.positional.count == 1 else { return usage(setUsage) }
            var args: JSONValue = ["agent": .string(a.positional[0])]
            for k in ["model", "mode", "effort"] { if let v = a.flag(k) { args = args.setting(k, .string(v)) } }
            guard args.objectValue?.count ?? 0 > 1 else { return usage(setUsage + "   (give at least one)") }
            let r = try await ControlClient.call("set", args)
            if json { printJSON(r); return 0 }
            out("set \(short(r["id"]?.stringValue)) \(r["title"]?.stringValue ?? ""): model \(r["model"]?.stringValue ?? "-")  mode \(r["mode"]?.stringValue ?? "-")\(r["effort"]?.stringValue.map { "  effort \($0)" } ?? "")")
        case "rewind", "summarize":
            let targetUsage = cmd == "rewind" ? "rewind AGENT [--entry ID | --turn N]" : "summarize AGENT (--entry ID | --turn N)"
            guard a.positional.count == 1, !(a.flag("entry") != nil && a.flag("turn") != nil) else { return usage(targetUsage) }
            if cmd == "summarize", a.flag("entry") == nil, a.flag("turn") == nil { return usage(targetUsage) }
            var args: JSONValue = ["agent": .string(a.positional[0])]
            if let e = a.flag("entry") { args = args.setting("entry", .string(e)) }
            if let t = a.flag("turn").flatMap(Int.init) { args = args.setting("turn", .int(t)) }
            let r = try await ControlClient.call(cmd, args)
            if json { printJSON(r); return 0 }
            if cmd == "summarize" { out("summarized \(short(r["id"]?.stringValue)) \(r["title"]?.stringValue ?? "")"); return 0 }
            out("rewound \(short(r["id"]?.stringValue)) \(r["title"]?.stringValue ?? "") to turn \(r["turn"]?.intValue ?? 0)")
            if let t = r["text"]?.stringValue, !t.isEmpty { out("\nthe cut message (not sent again):\n\(t)") }
        case "note":
            return await runNoteRemote(a)
        case "approve", "deny", "stop", "begin", "archive", "delete":
            guard let ref = agentRef() else { return usage("\(cmd) AGENT") }
            var args: JSONValue = ["agent": .string(ref), "always": .bool(a.has("always")), "removeWorkspace": .bool(a.has("remove-workspace"))]
            if let v = a.flag("request") { args = args.setting("request", .string(v)) }
            if let v = a.flag("option") { args = args.setting("option", .string(v)) }
            if cmd == "begin", a.has("plan") { args = args.setting("mode", .string("plan")) }
            let r = try await ControlClient.call(cmd, args)
            if json { printJSON(r) } else { out("\(cmd): \(r["title"]?.stringValue ?? r["deleted"]?.stringValue ?? r["archived"]?.stringValue ?? "ok")") }
        case "schedule":
            return await runScheduleRemote(a)
        default:
            return nil
        }
    } catch {
        errOut("error: \((error as? ControlError)?.message ?? "\(error)")")
        return 1
    }
    return 0
}

/// `note list|read|create|edit|delete|pin|archive`: the notes drawer, over the same control commands the
/// phone and the `note_*` MCP tools use (`note.ls`, `note.read`, `note.add`, `note.edit`, `note.rm`, `note.pin`, `note.archive`).
func runNoteRemote(_ a: RemoteArgs) async -> Int32 {
    func usage() -> Int32 {
        errOut("usage: dashy-cli note list [--query Q] [--language EXT] [--archived|--active]\n       dashy-cli note read ID  |  note create \"text\" [--language EXT]  |  note delete ID\n       dashy-cli note edit ID (--text T | --find F --replace R | --append A) [--language EXT]\n       dashy-cli note pin ID [--off]  |  note archive ID [--off]")
        return 2
    }
    let json = a.has("json")
    let rest = Array(a.positional.dropFirst())
    func one() -> String? { rest.count == 1 ? rest[0] : nil }
    do {
        switch a.positional.first ?? "list" {
        case "list", "ls":
            guard rest.isEmpty, !(a.has("archived") && a.has("active")) else { return usage() }
            var args: JSONValue = [:]
            for k in ["query", "language"] { if let v = a.flag(k) { args = args.setting(k, .string(v)) } }
            if a.has("archived") { args = args.setting("state", "archived") }
            if a.has("active") { args = args.setting("state", "active") }
            let r = try await ControlClient.call("note.ls", args)
            if json { printJSON(r); return 0 }
            let list = r.arrayValue ?? []
            if list.isEmpty { out("no notes"); return 0 }
            for n in list {
                let marks = [n["pinned"]?.boolValue == true ? "pinned" : nil, n["archived"]?.boolValue == true ? "archived" : nil].compactMap { $0 }
                out("\((n["id"]?.stringValue ?? "").padding(toLength: 14, withPad: " ", startingAt: 0)) \((n["language"]?.stringValue ?? "").padding(toLength: 5, withPad: " ", startingAt: 0)) \(oneLine(n["title"]?.stringValue, 60))\(marks.isEmpty ? "" : "  [\(marks.joined(separator: ", "))]")")
            }
        case "read", "show":
            guard let id = one() else { return usage() }
            let r = try await ControlClient.call("note.read", ["id": .string(id)])
            if json { printJSON(r) } else { out(r["text"]?.stringValue ?? "") }
        case "create":
            guard let text = one() else { return usage() }
            var args: JSONValue = ["text": .string(readText(text))]
            if let l = a.flag("language") { args = args.setting("language", .string(l)) }
            let r = try await ControlClient.call("note.add", args)
            if json { printJSON(r) } else { out("created note \(r["id"]?.stringValue ?? "") \(r["title"]?.stringValue ?? "")") }
        case "edit":
            guard let id = one() else { return usage() }
            let picks = [a.flag("text") != nil, a.flag("find") != nil, a.flag("append") != nil].filter { $0 }.count
            guard picks <= 1, (a.flag("find") == nil) == (a.flag("replace") == nil), picks == 1 || a.flag("language") != nil else { return usage() }
            var args: JSONValue = ["id": .string(id)]
            for k in ["text", "find", "replace", "append"] { if let v = a.flag(k) { args = args.setting(k, .string(readText(v))) } }
            if let l = a.flag("language") { args = args.setting("language", .string(l)) }
            let r = try await ControlClient.call("note.edit", args)
            if json { printJSON(r) } else { out("updated note \(r["id"]?.stringValue ?? "") \(r["title"]?.stringValue ?? "")") }
        case "delete", "rm":
            guard let id = one() else { return usage() }
            let r = try await ControlClient.call("note.rm", ["id": .string(id)])
            if json { printJSON(r) } else { out("deleted note \(r["deleted"]?.stringValue ?? "") (moved to the notes .trash)") }
        case "pin", "archive":
            guard let id = one() else { return usage() }
            let verb = a.positional[0]
            let r = try await ControlClient.call("note.\(verb)", ["id": .string(id), "on": .bool(!a.has("off"))])
            if json { printJSON(r) } else { out("\(a.has("off") ? "un" : "")\(verb == "pin" ? "pinned" : "archived") note \(r["id"]?.stringValue ?? "")") }
        default:
            return usage()
        }
    } catch {
        errOut("error: \((error as? ControlError)?.message ?? "\(error)")")
        return 1
    }
    return 0
}

func runScheduleRemote(_ a: RemoteArgs) async -> Int32 {
    func usage() -> Int32 {
        errOut("usage:dashy-cli schedule add NAME --when SPEC --project DIR \"prompt\" [--isolation same|jj|git] [--model M] [--mode MODE] [--effort E] [--catch-up]\n       dashy-cli schedule edit NAME|ID [--name N] [--prompt P] [--when SPEC] [--project DIR] [--isolation ..] [--model ..] [--mode ..] [--effort ..] [--catch-up|--no-catch-up]\n       dashy-cli schedule ls | runs REF | rm REF | run REF | pause REF | resume REF\nSPEC: \"every 30m\", \"hourly\", \"daily 09:00\", \"weekdays 09:00\" or cron like \"0 9 * * 1-5\" (L = last day of month, 5L = last Friday, 5#1 = first Friday; also --every 30m / --cron EXPR)")
        return 2
    }
    guard let sub = a.positional.first else { return usage() }
    let json = a.has("json")
    do {
        switch sub {
        case "ls":
            let r = try await ControlClient.call("schedule.ls")
            if json { printJSON(r); return 0 }
            let list = r.arrayValue ?? []
            if list.isEmpty { out("no schedules"); return 0 }
            for s in list {
                let state = s["enabled"]?.boolValue == true ? "on " : "off"
                out("\(short(s["id"]?.stringValue))  \(state) \((s["name"]?.stringValue ?? "").padding(toLength: 20, withPad: " ", startingAt: 0)) \((s["spec"]?.stringValue ?? "").padding(toLength: 16, withPad: " ", startingAt: 0)) next \(s["next"]?.stringValue ?? "-")  last: \(s["lastResult"]?.stringValue ?? "never")")
            }
        case "add":
            guard a.positional.count == 3 else { return usage() }
            let when = a.flag("when") ?? a.flag("every").map { "every \($0)" } ?? a.flag("cron")
            guard let when else { errOut("error: give --when, --every or --cron"); return 2 }
            var args: JSONValue = ["name": .string(a.positional[1]), "prompt": .string(readText(a.positional[2])), "when": .string(when),
                                   "project": .string(((a.flag("project") ?? FileManager.default.currentDirectoryPath) as NSString).expandingTildeInPath),
                                   "catchUp": .bool(a.has("catch-up"))]
            for k in ["isolation", "model", "mode", "effort"] { if let v = a.flag(k) { args = args.setting(k, .string(v)) } }
            let r = try await ControlClient.call("schedule.add", args)
            if json { printJSON(r) } else { out("scheduled \(r["name"]?.stringValue ?? ""): \(r["spec"]?.stringValue ?? ""), next \(r["next"]?.stringValue ?? "-")") }
        case "edit":
            guard a.positional.count == 2 else { return usage() }
            var args: JSONValue = ["name": .string(a.positional[1])]
            if let when = a.flag("when") ?? a.flag("every").map({ "every \($0)" }) ?? a.flag("cron") { args = args.setting("when", .string(when)) }
            if let p = a.flag("prompt") { args = args.setting("prompt", .string(readText(p))) }
            if let n = a.flag("name") { args = args.setting("newName", .string(n)) }
            if let p = a.flag("project") { args = args.setting("project", .string((p as NSString).expandingTildeInPath)) }
            for k in ["isolation", "model", "mode", "effort"] { if let v = a.flag(k) { args = args.setting(k, .string(v)) } }
            if a.has("catch-up") { args = args.setting("catchUp", .bool(true)) }
            if a.has("no-catch-up") { args = args.setting("catchUp", .bool(false)) }
            guard args.objectValue?.count ?? 0 > 1 else { errOut("error: nothing to change"); return 2 }
            let r = try await ControlClient.call("schedule.edit", args)
            if json { printJSON(r) } else { out("updated \(r["name"]?.stringValue ?? ""): \(r["spec"]?.stringValue ?? ""), next \(r["next"]?.stringValue ?? "-")") }
        case "runs":
            guard a.positional.count == 2 else { return usage() }
            let r = try await ControlClient.call("schedule.runs", ["name": .string(a.positional[1])])
            if json { printJSON(r); return 0 }
            let list = r.arrayValue ?? []
            if list.isEmpty { out("no runs yet"); return 0 }
            for run in list {
                out("\(short(run["id"]?.stringValue))  \((run["state"]?.stringValue ?? "").padding(toLength: 9, withPad: " ", startingAt: 0)) \((run["started"]?.stringValue ?? "").padding(toLength: 21, withPad: " ", startingAt: 0)) \(money(run["cost"]).padding(toLength: 6, withPad: " ", startingAt: 0)) \(oneLine(run["title"]?.stringValue, 50))")
            }
        case "rm", "run", "pause", "resume":
            guard a.positional.count == 2 else { return usage() }
            let r = try await ControlClient.call("schedule.\(sub)", ["name": .string(a.positional[1])])
            if json { printJSON(r); return 0 }
            switch sub {
            case "rm": out("removed \(r["removed"]?.stringValue ?? "")")
            case "run": out("started \(short(r["id"]?.stringValue)) \(r["title"]?.stringValue ?? "")")
            default: out("\(sub)d \(r["name"]?.stringValue ?? ""), next \(r["next"]?.stringValue ?? "-")")
            }
        default:
            return usage()
        }
    } catch {
        errOut("error: \((error as? ControlError)?.message ?? "\(error)")")
        return 1
    }
    return 0
}

/// End-to-end check of the control socket with a real agent: start, wait, send, approve, archive.
func runControlE2E(_ o: Options) async -> Int32 {
    func check(_ ok: Bool, _ what: String) -> Bool {
        out((ok ? "PASS " : "FAIL ") + what)
        return ok
    }
    var failed = false
    let base = "/tmp/dashy-control-\(Int(Date().timeIntervalSince1970))"
    try? FileManager.default.createDirectory(atPath: base + "/proj", withIntermediateDirectories: true)
    let socket = base + "/c.sock"
    let store = await MainActor.run { AgentStore(persistence: nil) }
    let service = await MainActor.run { ControlService(store: store, path: socket) }
    do { try await MainActor.run { try service.start() } } catch { out("FAIL start: \(error)"); return 1 }
    do {
        let started = try await ControlClient.call("start", ["prompt": "Reply with exactly the word PELICAN and nothing else.",
                                                             "project": .string(base + "/proj"), "model": "haiku", "title": "e2e control"], socket: socket)
        let id = started["id"]?.stringValue ?? ""
        failed = !check(!id.isEmpty, "start returns an id") || failed
        let w = try await ControlClient.call("wait", ["agent": .string(id), "timeout": 120], socket: socket)
        failed = !check(w["reason"]?.stringValue == "idle", "wait returns when the turn ends (\(w["reason"]?.stringValue ?? "?"))") || failed
        failed = !check(w["lastMessage"]?.stringValue?.uppercased().contains("PELICAN") == true, "reply came back: \(w["lastMessage"]?.stringValue ?? "-")") || failed

        _ = try await ControlClient.call("send", ["agent": .string(id), "text": "Now reply with exactly the word WALRUS."], socket: socket)
        let w2 = try await ControlClient.call("wait", ["agent": .string(id), "timeout": 120], socket: socket)
        failed = !check(w2["lastMessage"]?.stringValue?.uppercased().contains("WALRUS") == true, "send + wait gets the second reply") || failed
        failed = !check((w2["turn"]?.intValue ?? 0) == 2, "two turns") || failed

        let shown = try await ControlClient.call("show", ["agent": .string(String(id.prefix(6))), "tail": 4], socket: socket)
        failed = !check((shown["transcript"]?.arrayValue?.count ?? 0) == 4, "show returns the transcript tail") || failed

        let planned = try await ControlClient.call("start", ["prompt": "Reply with the word OK.", "project": .string(base + "/proj"),
                                                             "model": "haiku", "title": "planned one", "plan": true], socket: socket)
        failed = !check(planned["state"]?.stringValue == "planned", "plan creates a planned agent") || failed
        let all = try await ControlClient.call("agents", ["all": true], socket: socket)
        failed = !check(all.arrayValue?.count == 2, "agents lists both") || failed

        _ = try await ControlClient.call("schedule.add", ["name": "nightly", "prompt": "Reply with exactly the word GANNET.", "project": .string(base + "/proj"),
                                                          "when": "every 1h", "model": "haiku"], socket: socket)
        let ran = try await ControlClient.call("schedule.run", ["name": "nightly"], socket: socket)
        failed = !check(ran["title"]?.stringValue?.hasPrefix("nightly") == true, "schedule run starts an agent titled after it (\(ran["title"]?.stringValue ?? "-"))") || failed
        let sw = try await ControlClient.call("wait", ["agent": .string(ran["id"]?.stringValue ?? ""), "timeout": 120], socket: socket)
        failed = !check(sw["lastMessage"]?.stringValue?.uppercased().contains("GANNET") == true, "scheduled agent ran its prompt") || failed
        let sl = try await ControlClient.call("schedule.ls", socket: socket)
        failed = !check(sl[0]?["lastResult"]?.stringValue == "started" && sl[0]?["next"] != nil, "schedule records its last run and next run") || failed
        let sr = try await ControlClient.call("schedule.runs", ["name": "nightly"], socket: socket)
        failed = !check(sr.arrayValue?.count == 1, "schedule runs lists the run") || failed
        let byName = try await ControlClient.call("agents", ["schedule": "nightly"], socket: socket)
        failed = !check(byName.arrayValue?.count == 1 && byName[0]?["schedule"]?.stringValue == "nightly", "agents --schedule filters to its runs") || failed
        _ = try await ControlClient.call("schedule.rm", ["name": "nightly"], socket: socket)

        let fork = try await ControlClient.call("fork", ["agent": .string(id), "title": "forked", "prompt": "Which word did you reply with first in this conversation? Answer with just that word."], socket: socket)
        failed = !check(fork["id"]?.stringValue != id && fork["title"]?.stringValue == "forked", "fork creates a separate agent") || failed
        let fw = try await ControlClient.call("wait", ["agent": .string(fork["id"]?.stringValue ?? ""), "timeout": 120], socket: socket)
        failed = !check(fw["lastMessage"]?.stringValue?.uppercased().contains("PELICAN") == true, "the fork remembers the conversation: \(fw["lastMessage"]?.stringValue ?? "-")") || failed
        let orig = try await ControlClient.call("show", ["agent": .string(id)], socket: socket)
        failed = !check(orig["turn"]?.intValue == 2, "the original is untouched by the fork") || failed

        do {
            _ = try await ControlClient.call("delete", ["agent": .string(id)], socket: socket)
            failed = !check(false, "delete refuses an active agent")  || failed
        } catch let e as ControlError {
            failed = !check(e.message.contains("Archive it first"), "delete refuses an active agent") || failed
        }
        _ = try await ControlClient.call("archive", ["agent": .string(id)], socket: socket)
        let after = try await ControlClient.call("agents", [:], socket: socket)
        failed = !check(after.arrayValue?.count == 3, "archive removes it from the active list") || failed
        let del = try await ControlClient.call("delete", ["agent": .string(String(id.prefix(8)))], socket: socket)
        failed = !check(del["deleted"] != nil, "delete removes an archived agent") || failed
        let planId = planned["id"]?.stringValue ?? ""
        _ = try await ControlClient.call("archive", ["agent": .string(planId)], socket: socket)
        _ = try await ControlClient.call("delete", ["agent": .string(planId)], socket: socket)
        let left = try await ControlClient.call("agents", ["all": true], socket: socket)
        failed = !check(left.arrayValue?.count == 2, "a planned agent can be archived and deleted too (\(left.arrayValue?.count ?? -1) left)") || failed
    } catch {
        out("FAIL error: \(error)")
        failed = true
    }
    await MainActor.run { service.stop(); store.shutdown() }
    out(failed ? "RESULT: FAIL" : "RESULT: PASS")
    return failed ? 1 : 0
}
