import Foundation

/// `dashy-cli`'s remote-control arguments: the help text, which flags are switches, which flags each command
/// takes, and the checks that turn a bad line into a usage error before anything reaches the app. No I/O, so
/// it can be unit tested; the CLI (`Sources/dashy-cli/Remote.swift`) runs the commands and prints.
public struct RemoteArgs: Equatable, Sendable {
    public var positional: [String] = []
    public var flags: [String: String] = [:]
    public var switches: Set<String> = []
    public var attachments: [String] = []
    /// Every flag name given, switch or not, in the order typed.
    public var given: [String] = []

    /// The remote commands (`mcp` is handled before these and is not listed).
    public static let commands: Set<String> = [
        "agents", "show", "new", "send", "wait", "approve", "deny", "stop", "begin", "archive", "delete", "fork", "compact", "btw",
        "bookmark", "pin", "tag", "env", "schedule", "remote", "link", "ping", "help", "board",
        "unarchive", "rename", "set", "rewind", "summarize", "note", "budget", "versions", "switch", "branch", "forks", "debug",
    ]

    /// Flags that take no value. A name missing here is read as `--name VALUE` and swallows the next argument.
    public static let switchNames: Set<String> = ["all", "json", "plan", "wait", "interrupt", "always", "remove-workspace", "catch-up", "no-catch-up", "off", "bookmarked", "allow", "reload", "skip", "clear", "unread", "undo", "redo", "list", "help", "archived", "active", "after-free", "tree", "root"]

    /// The flags a remote command reads, besides `--json`. `link`, `board`, `note` and `schedule` depend on their first word.
    public static func allowedFlags(_ cmd: String, _ positional: [String]) -> Set<String> {
        let sub = positional.first ?? ""
        switch cmd {
        case "agents": return ["all", "state", "schedule", "bookmarked"]
        case "show": return ["tail"]
        case "new": return ["project", "provider", "isolation", "model", "mode", "effort", "title", "tag", "attach", "plan", "wait", "timeout", "resume", "after-free", "at", "budget", "budget-minutes"]
        case "budget": return ["usd", "minutes", "clear"]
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
        case "send": return ["attach", "interrupt", "wait", "timeout", "after-free"]
        case "wait": return ["timeout"]
        case "approve": return ["always", "request", "option"]
        case "deny": return ["request"]
        case "begin": return ["plan"]
        case "archive", "delete": return ["remove-workspace"]
        case "fork": return ["title", "wait", "timeout", "entry", "turn"]
        case "forks": return ["tree", "root", "all"]
        case "versions", "switch", "branch": return []
        case "debug": return ["windows", "sidechat", "btw"].contains(sub) ? [] : ["window"]
        case "compact": return ["undo", "redo", "list"]
        case "bookmark", "pin": return ["off"]
        case "env": return ["allow", "reload", "skip"]
        case "link":
            switch sub {
            case "new": return ["project", "provider", "isolation", "mode", "model", "effort", "title", "tag"]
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
            let common: Set<String> = ["when", "every", "cron", "project", "isolation", "model", "mode", "effort", "catch-up", "run-budget", "run-budget-minutes"]
            switch sub {
            case "add": return common.union(["provider"])
            case "edit": return common.union(["name", "prompt", "no-catch-up"])
            default: return []
            }
        default: return []
        }
    }

    /// The flags given that `cmd` doesn't read, in the order typed.
    public func unknownFlags(for cmd: String) -> [String] {
        let allowed = Self.allowedFlags(cmd, positional).union(["json"])
        return given.filter { !allowed.contains($0) }
    }

    public init(_ args: [String]) {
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

    public func flag(_ n: String) -> String? { flags[n] }
    public func has(_ n: String) -> Bool { switches.contains(n) }

    /// Every --attach PATH, as absolute paths (the app's working directory isn't ours).
    public var attachmentPaths: JSONValue {
        .array(attachments.map { .string(URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).standardized.path) })
    }

    // MARK: Routing and checks

    /// What a command line is, before anything runs.
    public enum Route: Equatable, Sendable {
        /// Not a remote command (a dev harness command, or unknown): the CLI's other paths decide.
        case notRemote
        /// Print the help text.
        case help
        /// A usage error (exit 2), with the message for stderr.
        case usage(String)
        /// Run `command` with these arguments.
        case run(command: String, RemoteArgs)
    }

    /// Route `argv` (the command, then its arguments; `mcp` is the CLI's to handle before this).
    public static func route(_ argv: [String]) -> Route {
        guard let cmd = argv.first, commands.contains(cmd) else { return .notRemote }
        let rest = Array(argv.dropFirst())
        let a = RemoteArgs(rest)
        // `rewind` and `summarize` without an agent are the dev harness checks of the same name (make e2e).
        // Any of the remote command's own flags means the remote one, so a forgotten AGENT is a usage error,
        // not a real adapter run.
        if cmd == "rewind" || cmd == "summarize", a.positional.isEmpty,
           !a.given.contains(where: ["entry", "turn", "json", "help"].contains) { return .notRemote }
        // `-h` only when it is the whole rest of the line, so a message that is "-h" still goes through.
        if a.has("help") || rest == ["-h"] { return .help }
        if let message = a.problem(for: cmd) { return .usage(message) }
        return .run(command: cmd, a)
    }

    /// Why this line can't run as `cmd`, or nil when it can.
    public func problem(for cmd: String) -> String? {
        // A flag the command doesn't read is a typo, not something to ignore: `archive X --remove-worktree`
        // would archive without removing anything.
        let unknown = unknownFlags(for: cmd)
        if !unknown.isEmpty {
            let allowed = Self.allowedFlags(cmd, positional).sorted() + ["json"]
            return "dashy-cli \(cmd): unknown flag\(unknown.count == 1 ? "" : "s") \(unknown.map { "--" + $0 }.joined(separator: ", ")) (it takes \(allowed.map { "--" + $0 }.joined(separator: ", "))). See dashy-cli help."
        }
        // A --timeout that isn't a number would otherwise be dropped for the 600 s default.
        if let t = flag("timeout"), Double(t) == nil {
            return "dashy-cli \(cmd): --timeout takes a number of seconds, got \"\(t)\""
        }
        if flag("timeout") != nil, cmd != "wait", !has("wait") {
            return "dashy-cli \(cmd): --timeout only applies with --wait"
        }
        // A queued message may not go out for hours: waiting on it would only time out.
        if has("after-free"), let other = ["wait", "interrupt", "plan", "resume"].first(where: { given.contains($0) }) {
            return "dashy-cli \(cmd): --after-free can't be combined with --\(other) (run `dashy-cli wait` once it has started)"
        }
        // A planned agent that starts by itself later: nothing to wait for, and not a resumed session.
        if flag("at") != nil, let other = ["after-free", "wait", "resume"].first(where: { given.contains($0) }) {
            return "dashy-cli \(cmd): --at can't be combined with --\(other) (it plans the agent and starts it at that time)"
        }
        if let t = flag("turn"), Int(t) == nil {
            return "dashy-cli \(cmd): --turn takes a turn number, got \"\(t)\""
        }
        return nil
    }

    // MARK: Help

    public static var helpText: String {
        """
dashy-cli — control the running Dashy app

  agents [--all] [--state STATE] [--schedule NAME] [--bookmarked]   list agents (--all adds archived)
  show AGENT [--tail N]                   status, pending requests and the last N messages
  new "prompt" [--project DIR] [--provider P] [--isolation same|jj|git] [--model M] [--mode MODE]
      [--effort E] [--title T] [--tag TEXT] [--attach PATH]... [--plan | --after-free | --at WHEN] [--budget USD] [--budget-minutes N] [--wait [--timeout SECONDS]]
                                          start an agent (--budget and --budget-minutes cap its spend and minutes of work; --plan creates it without starting; --after-free starts it once no other agent in its repo is busy; --at plans it and starts it at WHEN (+90m, +20h, "in 3 days", "tomorrow 09:30", monday, 18:30, "2026-12-17 09:00"; a day alone means 09:00), through the repo queue, at launch if Dashy was closed then; --attach adds a file path to the message, repeatable)
                                          model: \(AgentOptions.shared.values(.model).joined(separator: " ")); mode: \(AgentOptions.shared.values(.mode).joined(separator: " ")); effort: \(AgentOptions.shared.values(.effort).joined(separator: " "))
  new --resume SESSION_ID ["prompt"] [--project DIR] [--provider P] [...]   continue a session as a new agent (run it from, or pass, the project the session ran in; the prompt is optional)
  send AGENT "text" [--attach PATH]... [--interrupt] [--wait [--timeout SECONDS]]  message an agent (starts it if needed; an archived one needs unarchive first)
  send AGENT "text" --after-free          queue it until no other agent in the same repo is busy (one at a time, first in first out)
  wait AGENT [--timeout SECONDS]          block until it finishes, needs you, or times out (default 600 s, 0 waits forever)
                                          --wait on new, send and fork does the same wait, with the same --timeout and exit codes
  approve AGENT [--always] [--request ID] [--option ID]   allow a pending permission
  deny AGENT [--request ID]               reject a pending permission
  stop AGENT                              cancel the running turn
  begin AGENT [--plan]                    start a planned agent (--plan: in plan mode)
  set AGENT [--model M] [--mode MODE] [--effort E]   change them on the agent (starts it if needed; a planned agent keeps them for its start)
  rename AGENT "title"                    change the title (archived agents too)
  rewind AGENT [--entry ID | --turn N]    go back to an earlier message as a new version, files untouched: before a user message (default: the last one, whose text is printed) or after an agent message; what you leave stays in versions; ids are in show --json
  versions AGENT                          the card's versions as an outline (what each rewind, edit, summary, compaction undo or fork kept), the live one marked
  switch AGENT VERSION                    show another version in the card (an id, an id prefix of 3+ characters, or part of its name)
  branch AGENT                            a new version at the end of the conversation, to take another way; the current one stays in versions
  fork AGENT ... [--entry ID | --turn N]  with a message, copy the conversation only up to it (before a user message, through an agent message)
  forks AGENT [--tree] [--root] [--all]   the cards forked from AGENT (made by fork), with the turn each was cut at; --tree nests forks of forks, --root starts from the topmost ancestor (implies --tree), --all adds archived ones
  summarize AGENT (--entry ID | --turn N) replace everything after an agent message (or turn N's last reply) with a summary the agent writes
  unarchive AGENT                         bring an archived agent back
  note list [--query Q] [--language EXT] [--archived|--active]   the notes drawer's notes
  note read ID  |  note create "text" [--language EXT]  |  note delete ID  |  note pin ID [--off]  |  note archive ID [--off]
  note edit ID (--text T | --find F --replace R | --append A) [--language EXT]   replace all, swap one unique piece, or add to the end
                                          ID is a note id or a unique prefix of 3+ characters; delete moves the file to the notes .trash
  link new "prompt" [--project DIR] [--provider P] [--isolation same|jj|git] [--mode M] [--model M] [--effort E] [--title T] [--tag TAG]
  link quick "prompt"  |  link send AGENT "text"  |  link open AGENT [--tab thread|widgets|files]
                                          print a dashy:// URL (encoded; the app needn't be running). new pre-fills the New Agent sheet, quick opens the ⇧⌘N quick-agent panel with the text filled in (↩ lets the helper pick the folder), send fills the agent's message box; none acts until you press the key
  remote [pair]                           phone remote: status, or a fresh pairing code and link
  board [ls] [--unread] [--all] [--limit N]   the message board: entries background agents posted (--all adds done ones)
  board show ID                           an entry in full, with its thread
  board reply ID "text"                   reply on an entry: wakes the agent that posted it, from the archive if needed (a deleted one gets a new agent)
  board done ID [--off]  |  board unread ID  |  board rm ID  |  board fork ID ["text"]
                                          mark done (--off reopens), mark unread, delete, or start a new agent from the entry
  bookmark AGENT [--off]                  keep a chat findable: a bookmark survives archiving
  budget AGENT [--usd N] [--minutes N] [--clear]   cap an agent's spend and minutes of work (no flags shows it); the run stops softly when either is reached
  pin AGENT [--off]                       show it in the Pinned section at the top of Overview
  env AGENT [--allow|--reload|--skip]   direnv environment: state, run direnv allow, reload it, or skip direnv for the project
  tag AGENT ["text"]                    label shown on the card, coloured by its hash; no text removes it
  archive AGENT [--remove-workspace]
  delete AGENT [--remove-workspace]       permanently remove an archived agent (archive it first)
  fork AGENT ["prompt"] [--title T] [--wait [--timeout SECONDS]]   copy the conversation into a new agent, optionally sending a prompt
  compact AGENT [--undo|--redo|--list]   compact the conversation now (starts the agent if needed); --undo brings the full history back in a new session, --redo goes back to the compacted one, --list shows the compactions
  btw AGENT "question" ["follow-up" ...]       side question(s) answered by a throwaway fork; nothing reaches the agent
  schedule add NAME --when "every 30m|hourly|daily 09:00|weekdays 09:00|0 9 * * 1-5" --project DIR "prompt"
      [--provider ..] [--isolation ..] [--model ..] [--mode ..] [--effort ..] [--catch-up] [--run-budget USD] [--run-budget-minutes N]   run a prompt on a timer, as a new agent each time
  schedule edit NAME|ID [--name N] [--prompt P] [--when SPEC] [--project DIR] [--isolation ..] [--model ..] [--mode ..]
      [--effort ..] [--catch-up|--no-catch-up] [--run-budget USD] [--run-budget-minutes N]   change only what you pass; "default" clears model, mode or effort; 0 clears a budget
  schedule ls | runs REF | rm REF | run REF | pause REF | resume REF
  debug shot [--window main|quick|review|NAME] OUT.png   render a window of the Dashy Debug instance to a PNG, from inside the app (no Screen Recording needed)
  debug click X Y [--window W]  |  debug type TEXT [--window W]  |  debug key KEY [--window W]  |  debug windows
                                          drive the debug instance with synthetic events (no Accessibility needed). X Y are points from the window's top-left, as in the screenshot; KEY is like cmd+shift+p, escape, return, tab, up. Always targets the debug instance, whether or not DASHY_DEBUG=1 is set
  ping                                   is Dashy up?
  mcp                                   MCP server on stdio for one agent (needs DASHY_AGENT_ID; Dashy starts it for its agents)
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
    }
}
