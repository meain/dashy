import Foundation
import Testing
@testable import DashyCore

/// A flag the help text shows in a command's usage, and whether it is shown taking a value.
private struct HelpFlag: CustomStringConvertible {
    let cmd: String, sub: String, flag: String, takesValue: Bool
    var description: String { "\(cmd)\(sub.isEmpty ? "" : " " + sub) --\(flag)\(takesValue ? " VALUE" : "")" }
}

/// Every `--flag` in the usage part of the remote section of `dashy-cli help`, with the command (and, for
/// link/board/note/schedule, the sub-command) it is listed under. Descriptions (the indented right-hand column, or
/// whatever follows two spaces) are skipped, so "--wait on new, send and fork" under `wait` doesn't count.
private func helpFlags() -> [HelpFlag] {
    let body = RemoteArgs.helpText.components(separatedBy: "\nDev harness")[0]
    let withSubs: Set<String> = ["link", "board", "note", "schedule"]
    var found: [HelpFlag] = []
    var cmd = "", sub = ""
    for line in body.split(separator: "\n").map(String.init) {
        let indent = line.prefix { $0 == " " }.count
        guard indent >= 2, indent < 10 else { continue }
        for (n, segment) in line.trimmingCharacters(in: .whitespaces).split(separator: /\s+\|\s+/).map(String.init).enumerated() {
            let words = segment.split(separator: " ").map(String.init)
            guard let first = words.first else { continue }
            if RemoteArgs.commands.contains(first) {
                cmd = first
                let second = words.count > 1 ? words[1] : ""
                sub = withSubs.contains(first) && !second.hasPrefix("-") && !second.hasPrefix("[") && !second.hasPrefix("(") ? second : ""
            } else if indent == 2 && n == 0 {
                cmd = ""  // `mcp`: not a remote command here
            }
            guard !cmd.isEmpty else { continue }
            let usage = segment.components(separatedBy: "  ")[0]
            for m in usage.matches(of: /--([a-z][a-z-]*)/) {
                let name = String(m.output.1)
                guard name != "help" else { continue }
                let rest = usage[m.range.upperBound...]
                let next = rest.first == " " ? rest.drop { $0 == " " }.prefix { $0 != " " } : ""
                let value = !next.isEmpty && !next.hasPrefix("[") && !next.hasPrefix("-") && !next.hasPrefix("(")
                found.append(HelpFlag(cmd: cmd, sub: sub, flag: name, takesValue: value))
            }
        }
    }
    return found
}

private func usageMessage(_ argv: [String]) -> String? {
    if case .usage(let m) = RemoteArgs.route(argv) { return m }
    return nil
}

private func runArgs(_ argv: [String]) -> RemoteArgs? {
    if case .run(_, let a) = RemoteArgs.route(argv) { return a }
    return nil
}

@Suite struct RemoteArgsTests {
    // MARK: Driven by the help text

    @Test func everyDocumentedFlagIsAcceptedAsDocumented() throws {
        let flags = helpFlags()
        // The parser must have found the bulk of them; a format change that hides them all would pass vacuously.
        #expect(flags.count > 60)
        for f in flags {
            #expect(RemoteArgs.allowedFlags(f.cmd, f.sub.isEmpty ? [] : [f.sub]).contains(f.flag), "\(f) is documented but refused")
            #expect(RemoteArgs.switchNames.contains(f.flag) == !f.takesValue, "\(f): help and switchNames disagree on whether it takes a value")
            // And the whole route accepts a line using it.
            var argv = [f.cmd] + (f.sub.isEmpty ? [] : [f.sub]) + ["X", "--" + f.flag]
            if f.takesValue { argv.append("1") }
            if f.flag == "timeout", f.cmd != "wait" { argv.append("--wait") }
            #expect(runArgs(argv) != nil, "\(argv.joined(separator: " ")) should run, got \(RemoteArgs.route(argv))")
        }
    }

    @Test func everyAcceptedFlagIsDocumented() {
        let documented = helpFlags()
        // Aliases kept for old scripts, on purpose not in the help.
        let hidden: [String: Set<String>] = ["schedule add": ["every", "cron"], "schedule edit": ["every", "cron"]]
        let lines: [(String, [String])] = RemoteArgs.commands.sorted().flatMap { cmd -> [(String, [String])] in
            switch cmd {
            case "note": return ["list", "create", "edit", "pin", "archive"].map { (cmd, [$0]) }
            case "link": return ["new", "open"].map { (cmd, [$0]) }
            case "board": return [(cmd, []), (cmd, ["done"])]
            case "schedule": return ["add", "edit"].map { (cmd, [$0]) }
            default: return [(cmd, [])]
            }
        }
        for (cmd, pos) in lines {
            let key = ([cmd] + pos).joined(separator: " ")
            let shown = Set(documented.filter { $0.cmd == cmd && $0.sub == (pos.first ?? "") }.map(\.flag))
            let missing = RemoteArgs.allowedFlags(cmd, pos).subtracting(shown).subtracting(hidden[key] ?? [])
            #expect(missing.isEmpty, "\(key) takes \(missing.sorted()) but the help doesn't show it")
        }
    }

    @Test func everyCommandIsInTheHelp() {
        let help = RemoteArgs.helpText
        for cmd in RemoteArgs.commands {
            #expect(help.contains("\n  \(cmd) ") || help.contains("\n  \(cmd)\n"), "\(cmd) is missing from dashy-cli help")
        }
    }

    // MARK: Parsing

    @Test func debugCommandsTakeAWindow() throws {
        let a = try #require(runArgs(["debug", "shot", "--window", "review", "/tmp/x.png"]))
        #expect(a.positional == ["shot", "/tmp/x.png"])
        #expect(a.flag("window") == "review")
        #expect(usageMessage(["debug", "shot", "--windw", "main", "/tmp/x.png"]) != nil)
    }

    @Test func compactActionsAreSwitches() throws {
        for action in ["undo", "redo", "list"] {
            let a = try #require(runArgs(["compact", "X", "--" + action]))
            #expect(a.has(action) && a.positional == ["X"] && a.flags.isEmpty)
        }
        // A switch doesn't swallow the next word.
        let a = RemoteArgs(["--list", "X"])
        #expect(a.has("list") && a.positional == ["X"])
    }

    @Test func valueFlagsTakeTheNextWordAndSwitchesDont() {
        let a = RemoteArgs(["do it", "--title", "T", "--plan", "--attach", "a.txt", "--attach", "~/b.txt", "--json"])
        #expect(a.positional == ["do it"])
        #expect(a.flag("title") == "T" && a.has("plan") && a.has("json"))
        #expect(a.attachments == ["a.txt", "~/b.txt"])
        #expect(a.given == ["title", "plan", "attach", "json"])
        // A value flag at the end gets an empty value rather than crashing or eating nothing.
        #expect(RemoteArgs(["x", "--title"]).flag("title") == "")
        // A lone "--" is a positional.
        #expect(RemoteArgs(["--"]).positional == ["--"])
    }

    @Test func unknownFlagsAreRefusedPerCommand() throws {
        let m = try #require(usageMessage(["archive", "X", "--remove-worktree"]))
        #expect(m.contains("unknown flag --remove-worktree") && m.contains("--remove-workspace"))
        #expect(runArgs(["archive", "X", "--remove-workspace"]) != nil)
        #expect(usageMessage(["compact", "X", "--remove-workspace"]) != nil)
        #expect(usageMessage(["rename", "X", "t", "--title", "y"]) != nil)
        #expect(usageMessage(["send", "X", "hi", "--plan"]) != nil)
        // Two unknown flags are both named.
        #expect(usageMessage(["stop", "X", "--plan", "--off"])?.contains("unknown flags --plan, --off") == true)
        // An unknown flag is read as taking a value, so it can't turn the next word into a positional.
        #expect(usageMessage(["stop", "X", "--nope", "--off"])?.contains("unknown flag --nope") == true)
        // --json goes with everything.
        #expect(runArgs(["stop", "X", "--json"]) != nil)
    }

    @Test func subCommandsHaveTheirOwnFlags() {
        // link
        #expect(runArgs(["link", "open", "X", "--tab", "files"]) != nil)
        #expect(usageMessage(["link", "quick", "p", "--tab", "files"]) != nil)
        #expect(runArgs(["link", "new", "p", "--isolation", "jj", "--title", "t"]) != nil)
        #expect(usageMessage(["link", "send", "X", "t", "--project", "/x"]) != nil)
        // board
        #expect(runArgs(["board", "done", "ID", "--off"]) != nil)
        #expect(usageMessage(["board", "show", "ID", "--off"]) != nil)
        #expect(runArgs(["board", "--unread", "--limit", "5"]) != nil)
        #expect(runArgs(["board", "ls", "--all"]) != nil)
        #expect(usageMessage(["board", "reply", "ID", "t", "--all"]) != nil)
        // schedule
        #expect(runArgs(["schedule", "add", "n", "--when", "hourly", "--project", "/x", "p"]) != nil)
        #expect(usageMessage(["schedule", "add", "n", "--name", "m"]) != nil)
        #expect(runArgs(["schedule", "edit", "n", "--name", "m", "--no-catch-up"]) != nil)
        #expect(usageMessage(["schedule", "rm", "n", "--catch-up"]) != nil)
        // note
        #expect(runArgs(["note", "pin", "ID", "--off"]) != nil)
        #expect(usageMessage(["note", "create", "t", "--off"]) != nil)
        #expect(runArgs(["note", "edit", "ID", "--find", "a", "--replace", "b"]) != nil)
        #expect(runArgs(["note", "--archived"]) != nil)
        #expect(usageMessage(["note", "read", "ID", "--language", "md"]) != nil)
    }

    // MARK: Checks

    @Test func forksTakesTreeRootAndAllAsSwitches() throws {
        let a = try #require(runArgs(["forks", "X", "--tree", "--root", "--all"]))
        #expect(a.positional == ["X"] && a.has("tree") && a.has("root") && a.has("all"))
        #expect(usageMessage(["forks", "X", "--depth", "2"]) != nil)
    }

    @Test func timeoutNeedsWaitAndANumber() throws {
        #expect(usageMessage(["new", "p", "--timeout", "5"])?.contains("--timeout only applies with --wait") == true)
        #expect(usageMessage(["new", "p", "--wait", "--timeout", "abc"])?.contains("--timeout takes a number of seconds, got \"abc\"") == true)
        #expect(usageMessage(["fork", "X", "--timeout", "5"]) != nil)
        let a = try #require(runArgs(["send", "X", "hi", "--wait", "--timeout", "2.5"]))
        #expect(a.flag("timeout") == "2.5" && a.has("wait"))
        // `wait` takes --timeout on its own.
        #expect(runArgs(["wait", "X", "--timeout", "0"]) != nil)
        #expect(usageMessage(["wait", "X", "--timeout", "soon"]) != nil)
        #expect(usageMessage(["rewind", "X", "--turn", "two"])?.contains("--turn takes a turn number") == true)
    }

    @Test func helpAndAMessageThatIsDashH() throws {
        #expect(RemoteArgs.route(["send", "-h"]) == .help)
        #expect(RemoteArgs.route(["archive", "X", "--help"]) == .help)
        #expect(RemoteArgs.route(["help"]) != .notRemote)
        // "-h" as the message goes through as text.
        let a = try #require(runArgs(["send", "X", "-h"]))
        #expect(a.positional == ["X", "-h"])
    }

    @Test func harnessCommandsAreNotRemote() {
        #expect(RemoteArgs.route([]) == .notRemote)
        #expect(RemoteArgs.route(["handshake"]) == .notRemote)
        #expect(RemoteArgs.route(["quickask", "hi"]) == .notRemote)
        // rewind / summarize without an agent are the harness checks, unless a remote flag says otherwise.
        #expect(RemoteArgs.route(["rewind"]) == .notRemote)
        #expect(RemoteArgs.route(["summarize", "--cwd", "/x"]) == .notRemote)
        #expect(runArgs(["rewind", "--turn", "1"]) != nil)
        #expect(runArgs(["rewind", "X"]) != nil)
    }
}
