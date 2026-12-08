import DashyCore
import Foundation

// Headless harness for driving a real claude-agent-acp end to end.
//
//   dashy-cli handshake [--cwd DIR]
//   dashy-cli prompt "text" [--cwd DIR] [--model haiku] [--mode MODE] [--permission allow|deny|cancel]
//                           [--answer first|skip|cancel] [--trace]
//   dashy-cli list [--cwd DIR]
//   dashy-cli resume SESSION_ID "text" [--cwd DIR]
//
// Prints a line per event so tests can grep the output. Exit code 0 on end_turn.

struct Options {
    var command = "handshake"
    var positional: [String] = []
    var cwd = FileManager.default.currentDirectoryPath
    var model = "haiku"
    var mode: String?
    var permission = "allow"
    var answer = "first"
    var trace = false
    var stopBackground = false
}

func parse() -> Options {
    var o = Options()
    var args = Array(CommandLine.arguments.dropFirst())
    if let first = args.first, !first.hasPrefix("--") { o.command = first; args.removeFirst() }
    var i = 0
    while i < args.count {
        let a = args[i]
        func next() -> String { i += 1; return i < args.count ? args[i] : "" }
        switch a {
        case "--cwd": o.cwd = (next() as NSString).expandingTildeInPath
        case "--model": o.model = next()
        case "--mode": o.mode = next()
        case "--permission": o.permission = next()
        case "--answer": o.answer = next()
        case "--trace": o.trace = true
        case "--stop-background": o.stopBackground = true
        default: o.positional.append(a)
        }
        i += 1
    }
    return o
}

func out(_ s: String) {
    FileHandle.standardOutput.write(Data((s + "\n").utf8))
}

func errOut(_ s: String) {
    FileHandle.standardError.write(Data((s + "\n").utf8))
}

/// The dev harness commands. Anything else must not reach the code that spawns an adapter.
let harnessCommands: Set<String> = ["handshake", "prompt", "list", "resume", "quickask", "rewind", "summarize",
                                    "compactcheck", "session", "shared", "store", "preview", "commands", "parallel"]

final class Harness: ACPClientDelegate, @unchecked Sendable {
    let options: Options
    let terminals = AgentTerminals()
    init(options: Options) { self.options = options }

    func sessionUpdate(_ n: SessionNotification) async {
        switch n.update {
        case .agentMessageChunk(let b, _): out("message: \(b.text ?? "")")
        case .agentThoughtChunk(let b, _): out("thought: \((b.text ?? "").prefix(80))")
        case .userMessageChunk(let b, _): out("user: \(b.text ?? "")")
        case .toolCall(let t): out("tool_call: \(t.toolCallId) [\(t.kind?.rawValue ?? "-")] \(t.title ?? "") status=\(t.status?.rawValue ?? "-")")
        case .toolCallUpdate(let t): out("tool_update: \(t.toolCallId) status=\(t.status?.rawValue ?? "-")\(t.content.map { " content=\($0.count)" } ?? "")")
        case .plan(let e): out("plan: \(e.map { "[\($0.status.rawValue)] \($0.content)" }.joined(separator: " | "))")
        case .usage(let u): out("usage: \(u.used)/\(u.size) cost=\(u.cost.map { String(format: "%.4f %@", $0.amount, $0.currency) } ?? "-")")
        case .currentMode(let m): out("mode: \(m)")
        case .configOptions(let c): out("config: \(c.map { "\($0.id)=\($0.currentString ?? "?")" }.joined(separator: " "))")
        case .sessionInfo(let t, _): out("title: \(t ?? "")")
        case .availableCommands(let c): out("commands: \(c.count)")
        case .notice(let s, let t, _): out("notice[\(s)]: \(t)")
        case .subagentSpawned(let id, let name, _): out("subagent: \(id) \(name ?? "")")
        case .unknown(let kind, _): out("update: \(kind)")
        default: out("update: other")
        }
    }

    func requestPermission(_ r: RequestPermissionRequest) async -> PermissionOutcome {
        out("permission: \(r.toolCall.title ?? r.toolCall.toolCallId) options=\(r.options.map { "\($0.kind.rawValue):\($0.optionId)" }.joined(separator: ","))")
        switch options.permission {
        case "cancel": return .cancelled
        case "deny":
            if let o = r.options.first(where: { $0.kind == .rejectOnce }) ?? r.options.first(where: { !$0.isAllow }) {
                return .selected(o.optionId)
            }
            return .cancelled
        default:
            if let o = r.options.first(where: { $0.kind == .allowOnce }) ?? r.options.first(where: { $0.isAllow }) {
                return .selected(o.optionId)
            }
            return .cancelled
        }
    }

    func elicit(_ r: ElicitationRequest) async -> ElicitationResponse {
        let form = QuestionForm(request: r)
        out("elicitation: mode=\(r.mode) message=\(r.message) questions=\(form?.questions.count ?? -1)")
        if let form {
            for q in form.questions {
                out("question: \(q.question) multi=\(q.multiSelect) options=\(q.options.map(\.label).joined(separator: "|"))")
            }
        }
        switch options.answer {
        case "skip": return .decline
        case "cancel": return .cancel
        default:
            guard let form else { return .decline }
            var answers = QuestionAnswers()
            for q in form.questions { if let first = q.options.first { answers.select(q, first.label) } }
            return .accept(form.content(for: answers))
        }
    }

    func readTextFile(sessionId: String, path: String, line: Int?, limit: Int?) async throws -> String {
        out("fs/read: \(path)")
        return try ClientFileSystem.read(path: path, line: line, limit: limit)
    }

    func writeTextFile(sessionId: String, path: String, content: String) async throws {
        out("fs/write: \(path) bytes=\(content.utf8.count)")
        try ClientFileSystem.write(path: path, content: content)
    }

    func createTerminal(_ r: CreateTerminalRequest) async throws -> String {
        let id = try await terminals.create(r, defaultCwd: options.cwd)
        out("terminal/create: \(id) \(r.command) \((r.args ?? []).joined(separator: " "))")
        return id
    }

    func terminalOutput(sessionId: String, terminalId: String) async throws -> (output: String, truncated: Bool, exit: TerminalExitStatus?) {
        try await terminals.output(terminalId)
    }

    func waitForTerminalExit(sessionId: String, terminalId: String) async throws -> TerminalExitStatus {
        let s = try await terminals.waitForExit(terminalId)
        out("terminal/exit: \(terminalId) code=\(s.exitCode.map(String.init) ?? "-")")
        return s
    }

    func killTerminal(sessionId: String, terminalId: String) async throws { try await terminals.kill(terminalId) }
    func releaseTerminal(sessionId: String, terminalId: String) async throws { try await terminals.release(terminalId) }
    func extNotification(method: String, params: JSONValue) async { if options.trace { out("ext: \(method)") } }
    func disconnected(error: Error?) async { out("disconnected: \(error.map { "\($0)" } ?? "eof")") }
}

func pickModel(_ config: [SessionConfigOption], _ want: String) -> (String, String)? {
    guard let opt = config.first(where: { $0.category == "model" || $0.id == "model" }) else { return nil }
    if let v = opt.options.first(where: { $0.value.lowercased().contains(want.lowercased()) || $0.name.lowercased().contains(want.lowercased()) }) {
        return (opt.id, v.value)
    }
    return nil
}

/// Drives the real AgentSession model (what the app uses) and prints its derived state.
@MainActor
func runSession(_ o: Options) async -> Int32 {
    let config: AdapterConfig
    do { config = try AdapterConfig.discover(cwd: o.cwd, logName: "cli-session") } catch {
        out("error: \(error)")
        return 2
    }
    let record = AgentRecord(title: "New agent", cwd: o.cwd, projectPath: o.cwd, model: o.model, mode: o.mode)
    let s = AgentSession(record: record)
    s.onPending = { session, p in
        out("pending: \(p.summary) state=\(session.state.label)")
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            switch p.kind {
            case .permission(let r):
                if o.permission == "deny" { session.rejectPermission(p.id) }
                else if o.permission == "cancel" { session.cancel() }
                else if let opt = r.options.first(where: { $0.kind == .allowOnce }) { session.answerPermission(p.id, optionId: opt.optionId) }
            case .question(let f):
                switch o.answer {
                case "skip": session.declineElicitation(p.id)
                case "cancel": session.cancelElicitation(p.id)
                case "reply": session.send("I pick the last option.")
                default:
                    var a = QuestionAnswers()
                    for q in f.questions { if let first = q.options.first { a.select(q, first.label) } }
                    session.answerQuestion(p.id, form: f, answers: a)
                }
            case .form: session.declineElicitation(p.id)
            case .url: session.cancelElicitation(p.id)
            }
        }
    }
    await s.start(config: config)
    out("status: \(s.status) session=\(s.sessionId ?? "-") mode=\(s.currentModeId ?? "-") model=\(s.modelOption?.currentString ?? "-")")
    out("env: \(s.envState)")
    out("options: \(s.configOptions.map { "\($0.id)=\($0.currentString ?? "?")" }.joined(separator: " ")) notices=\(s.notices)")
    guard s.status == .ready else { return 1 }
    var done = false
    s.onTurnEnd = { _, stop in out("turn-end: \(stop.rawValue)"); done = true }
    s.send(o.positional.first ?? "Reply with exactly: ok")
    out("state-after-send: \(s.state.label)")
    let deadline = Date().addingTimeInterval(240)
    while !done && Date() < deadline { try? await Task.sleep(for: .milliseconds(100)) }
    if !done { out("timeout state=\(s.state.label)"); s.stop(); return 1 }
    out("state: \(s.state.label) unread=\(s.unread) title=\(s.title)")
    if o.stopBackground {
        // After the turn: the agent should show as background, then stopping must clear it.
        let seen = Date().addingTimeInterval(15)
        while s.backgroundTasks.isEmpty && Date() < seen { try? await Task.sleep(for: .milliseconds(200)) }
        for t in s.backgroundTasks { out("background: \(t.kind.label) stoppable=\(t.canStop) \(t.title)") }
        out("state-with-background: \(s.state.label)")
        s.stopAllBackground()
        let cleared = Date().addingTimeInterval(15)
        while !s.backgroundTasks.isEmpty && Date() < cleared { try? await Task.sleep(for: .milliseconds(200)) }
        out("background-after-stop: \(s.backgroundTasks.count) state=\(s.state.label)")
    }
    for e in s.entries {
        switch e.kind {
        case .tool(let id):
            let t = s.tools[id]!
            out("entry: tool \(t.kind.rawValue) \(t.status.rawValue) \(t.title) toolName=\(t.toolName ?? "-") exit=\(t.exitCode.map(String.init) ?? "-") out=\(t.terminalOutput?.prefix(60).replacingOccurrences(of: "\n", with: "⏎") ?? "-")")
        default:
            out("entry: \(e.kind) \(e.text.prefix(100).replacingOccurrences(of: "\n", with: "⏎"))")
        }
    }
    for c in s.children {
        out("child: \(c.sessionId ?? "-") name=\(c.subagentName ?? "-") state=\(c.subagentState ?? "-") entries=\(c.entries.count) tools=\(c.tools.count) task=\(c.subagentTask?.prefix(60) ?? "-")")
    }
    out("changed: \(s.changedFiles.map { "\($0.path) +\($0.added) -\($0.removed)" }.joined(separator: ", "))")
    out("usage: \(s.usage.map { "\($0.used)/\($0.size)" } ?? "-") cost=\(s.cost)")
    s.stop()
    return 0
}

/// End to end through AgentStore, the path the app uses: jj workspace → real agent edits →
/// VCS diff → review comment round-trip → archive with workspace cleanup.
@MainActor
func runStore(_ o: Options) async -> Int32 {
    func check(_ ok: Bool, _ what: String) -> Bool {
        out((ok ? "PASS " : "FAIL ") + what)
        return ok
    }
    var failed = false
    let base = "/tmp/dashy-e2e-\(Int(Date().timeIntervalSince1970))"
    let repo = base + "/repo"
    try? FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
    _ = try? Shell.runSync("jj", ["git", "init"], cwd: repo)
    try? "hello\n".write(toFile: repo + "/README.md", atomically: true, encoding: .utf8)
    _ = try? Shell.runSync("jj", ["describe", "-m", "base"], cwd: repo)
    _ = try? Shell.runSync("jj", ["bookmark", "create", "main", "-r", "@"], cwd: repo)
    _ = try? Shell.runSync("jj", ["new"], cwd: repo)

    let store = AgentStore(persistence: Persistence(url: URL(fileURLWithPath: base + "/state.json")))
    store.settings.workspacesRoot = base + "/ws"
    store.onPending = { s, p in
        out("pending: \(p.summary)")
        if case .permission(let r) = p.kind, let opt = r.options.first(where: { $0.kind == .allowOnce }) {
            s.answerPermission(p.id, optionId: opt.optionId)
        } else if case .question(let f) = p.kind {
            var a = QuestionAnswers()
            for q in f.questions { if let first = q.options.first { a.select(q, first.label) } }
            s.answerQuestion(p.id, form: f, answers: a)
        }
    }
    var turns = 0
    store.onTurnEnd = { _, stop in out("turn-end: \(stop.rawValue)"); turns += 1 }

    let prompt = "Create a file named notes.txt containing exactly the line 'one'. Use the Write tool. Do not commit."
    guard let agent = await store.create(NewAgentRequest(prompt: prompt, projectPath: repo, isolation: .jjWorkspace,
                                                         mode: "default", model: o.model)) else {
        out("FAIL create: \(store.lastError ?? "?")")
        return 1
    }
    failed = !check(agent.record.cwd != repo && FileManager.default.fileExists(atPath: agent.record.cwd + "/.jj"),
                    "agent runs in a new jj workspace: \(agent.record.cwd)") || failed
    func wait(_ n: Int) async {
        let deadline = Date().addingTimeInterval(180)
        while turns < n && Date() < deadline { try? await Task.sleep(for: .milliseconds(200)) }
    }
    await wait(1)
    failed = !check(turns >= 1, "first turn ended") || failed
    let notes = (try? String(contentsOfFile: agent.record.cwd + "/notes.txt", encoding: .utf8)) ?? ""
    failed = !check(notes.contains("one"), "agent wrote notes.txt in the workspace") || failed
    failed = !check(!FileManager.default.fileExists(atPath: repo + "/notes.txt"), "main checkout untouched") || failed
    failed = !check(agent.record.turnSnapshots[1] != nil, "turn snapshot recorded") || failed

    guard let vcs = VCSDetector.detect(agent.record.cwd) else { out("FAIL no vcs"); return 1 }
    let diff = (try? await vcs.diff(.workspaceBase)) ?? []
    failed = !check(diff.contains { $0.path == "notes.txt" && $0.added >= 1 }, "workspace diff shows notes.txt") || failed

    // Review comment round-trip.
    let c = ReviewComment(agentId: agent.id, anchor: CommentAnchor(path: "notes.txt", startLine: 1, endLine: 1, quoted: ["one"]),
                          body: "Change this line to 'two'.")
    store.addComment(c)
    store.sendReview([c.id], to: agent)
    failed = !check(store.comments(for: agent.id).first?.state == .sent, "comment marked sent") || failed
    await wait(2)
    let notes2 = (try? String(contentsOfFile: agent.record.cwd + "/notes.txt", encoding: .utf8)) ?? ""
    failed = !check(notes2.contains("two"), "agent addressed the review comment") || failed
    failed = !check(store.comments(for: agent.id).first?.hint == .linesChanged, "comment hint: lines changed") || failed
    let log = (try? await vcs.log(revset: nil)) ?? []
    failed = !check(!log.isEmpty, "history shows \(log.count) commit(s) in \(vcs.defaultRevset)") || failed

    let ws = agent.record.cwd
    await store.archive(agent, removeWorkspace: true)
    failed = !check(!FileManager.default.fileExists(atPath: ws), "archive removed the workspace") || failed
    let wsList = (try? Shell.runSync("jj", ["workspace", "list"], cwd: repo)) ?? ""
    failed = !check(!wsList.contains(agent.record.workspaceName ?? "@@"), "jj forgot the workspace") || failed
    store.save(immediately: true)
    let saved = Persistence(url: URL(fileURLWithPath: base + "/state.json")).load()
    failed = !check(saved.agents.first?.archived == true && !saved.comments.isEmpty, "state persisted") || failed
    out(failed ? "RESULT: FAIL" : "RESULT: PASS")
    return failed ? 1 : 0
}

/// Two agents on the one shared adapter, then an adapter crash: the working agent reloads by itself, the idle one on its next message.
@MainActor
func runShared(_ o: Options) async -> Int32 {
    func check(_ ok: Bool, _ what: String) -> Bool {
        out((ok ? "PASS " : "FAIL ") + what)
        return ok
    }
    var failed = false
    let base = "/tmp/dashy-shared-\(Int(Date().timeIntervalSince1970))"
    let dirs = [base + "/a", base + "/b"]
    for d in dirs { try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true) }
    let store = AgentStore(persistence: Persistence(url: URL(fileURLWithPath: base + "/state.json")))
    store.onPending = { s, p in
        if case .permission(let r) = p.kind, let opt = r.options.first(where: { $0.kind == .allowOnce }) {
            s.answerPermission(p.id, optionId: opt.optionId)
        }
    }
    var ended: [UUID: Int] = [:]
    store.onTurnEnd = { s, stop in out("turn-end \(s.record.cwd): \(stop.rawValue)"); ended[s.id, default: 0] += 1 }
    func waitTurns(_ s: AgentSession, _ n: Int, seconds: Double = 180) async {
        let deadline = Date().addingTimeInterval(seconds)
        while ended[s.id, default: 0] < n && Date() < deadline { try? await Task.sleep(for: .milliseconds(200)) }
    }

    store.startHost()
    var agents: [AgentSession] = []
    for (i, d) in dirs.enumerated() {
        let name = i == 0 ? "a" : "b"
        let prompt = "Run `sleep 5` with Bash, then create a file named \(name).txt containing exactly '\(name)' using the Write tool."
        if let a = await store.create(NewAgentRequest(prompt: prompt, projectPath: d, mode: "default", model: o.model)) { agents.append(a) }
    }
    guard agents.count == 2 else { out("FAIL create: \(store.lastError ?? "?")"); return 1 }
    let pid = store.adapterPid
    for a in agents { await waitTurns(a, 1) }
    for (a, name) in zip(agents, ["a", "b"]) {
        let text = (try? String(contentsOfFile: a.record.cwd + "/\(name).txt", encoding: .utf8)) ?? ""
        failed = !check(text.contains(name), "agent \(name) finished in its own directory") || failed
    }
    failed = !check(agents[0].sessionId != agents[1].sessionId, "distinct sessions") || failed
    failed = !check(pid != nil && pid == store.adapterPid, "one adapter process (\(pid.map(String.init) ?? "-"))") || failed

    // Crash the adapter while agent a is working; b is idle.
    agents[0].send("Run `sleep 60` with Bash, then reply done.")
    for _ in 0..<150 where !agents[0].isWorking { try? await Task.sleep(for: .milliseconds(200)) }
    failed = !check(agents[0].isWorking, "a is working before the crash") || failed
    if let pid { kill(pid, SIGKILL) }
    for _ in 0..<150 where !(store.adapterPid != nil && store.adapterPid != pid && agents[0].status == .ready) {
        try? await Task.sleep(for: .milliseconds(200))
    }
    failed = !check(store.adapterPid != nil && store.adapterPid != pid, "adapter restarted (\(store.adapterPid.map(String.init) ?? "-"))") || failed
    failed = !check(agents[0].status == .ready, "working agent a reloaded by itself: \(agents[0].status)") || failed
    failed = !check(agents[0].entries.contains { $0.kind == .error }, "a shows the interrupted turn") || failed
    failed = !check(agents[1].status == .stopped, "idle agent b waits for its next message: \(agents[1].status)") || failed

    store.send("Reply with exactly: ok", to: agents[1])
    await waitTurns(agents[1], 2)
    failed = !check(agents[1].status == .ready && ended[agents[1].id, default: 0] >= 2, "b resumed on its next message") || failed
    store.shutdown()
    out(failed ? "RESULT: FAIL" : "RESULT: PASS")
    return failed ? 1 : 0
}

/// Rewind before the second message: the agent must remember the first message only.
@MainActor
func runRewind(_ o: Options) async -> Int32 {
    func check(_ ok: Bool, _ what: String) -> Bool {
        out((ok ? "PASS " : "FAIL ") + what)
        return ok
    }
    var failed = false
    let base = "/tmp/dashy-rewind-\(Int(Date().timeIntervalSince1970))"
    try? FileManager.default.createDirectory(atPath: base + "/a", withIntermediateDirectories: true)
    let store = AgentStore(persistence: Persistence(url: URL(fileURLWithPath: base + "/state.json")))
    var turns = 0
    store.onTurnEnd = { _, stop in out("turn-end: \(stop.rawValue)"); turns += 1 }
    func wait(_ n: Int) async {
        let deadline = Date().addingTimeInterval(180)
        while turns < n && Date() < deadline { try? await Task.sleep(for: .milliseconds(200)) }
    }
    let first = "The secret word is pelican. Reply with just: ok"
    guard let created = await store.create(NewAgentRequest(prompt: first, projectPath: base + "/a", mode: "default", model: o.model)) else {
        out("FAIL create: \(store.lastError ?? "?")")
        return 1
    }
    // A rewind, switch or summary puts another session of the card on screen, so look the card up each time.
    let agentId = created.id
    var agent: AgentSession { store.agent(agentId) ?? created }
    await wait(1)
    let second = "A second secret word is walrus. Reply with just: ok"
    agent.send(second)
    await wait(2)
    let users = agent.entries.filter { $0.kind == .user }
    failed = !check(users.count == 2 && agent.turn == 2, "two user messages, turn \(agent.turn)") || failed
    let oldSession = agent.sessionId
    let titleBeforeRewind = agent.title
    do {
        let text = try await store.rewind(agent, at: users[1].id)
        failed = !check(text == second, "rewind returns the cut message") || failed
    } catch {
        out("FAIL rewind: \(error)")
        return 1
    }
    failed = !check(agent.sessionId != oldSession, "agent moved to a new session") || failed
    failed = !check(agent.entries.filter { $0.kind == .user }.count == 1 && agent.turn == 1, "transcript cut to the first turn") || failed
    agent.send("Which secret words have I told you? Reply with just the words, comma separated.")
    await wait(3)
    let reply = agent.entries.last { $0.kind == .agent }?.text.lowercased() ?? ""
    out("reply: \(reply)")
    failed = !check(reply.contains("pelican") && !reply.contains("walrus"), "agent remembers only the first message") || failed

    // What the rewind cut is a version of the card, and switching to it brings it back.
    let versions = agent.record.versions ?? []
    failed = !check(versions.count == 2 && versions[0].kind == .original && versions[1].kind == .fork && versions[1].sessionId == oldSession
                        && versions[1].parentId == versions[0].id,
                    "the cut conversation is kept as a fork of the rewound one (\(versions.map { "\($0.kind.rawValue):\($0.label)" }))") || failed
    failed = !check(agent.record.currentVersion?.id == versions.first?.id && agent.record.currentVersion?.parentId == nil,
                    "the rewound session is the card's first version") || failed
    let cardTitle = agent.title
    failed = !check(cardTitle == titleBeforeRewind && !cardTitle.hasSuffix("(fork)"), "the rewind didn't rename the card (\(cardTitle))") || failed
    if versions.count == 2 {
        do { try await store.switchVersion(agent, id: versions[1].id) } catch {
            out("FAIL switch: \(error)")
            store.shutdown()
            return 1
        }
        failed = !check(agent.sessionId == oldSession && agent.record.currentVersion?.id == versions[1].id, "switched back to the original session") || failed
        failed = !check(agent.entries.filter { $0.kind == .user }.count == 2 && agent.turn == 2, "its transcript is back: two messages, turn \(agent.turn)") || failed
        failed = !check(agent.title == cardTitle, "the card kept its title (\(agent.title))") || failed
        agent.send("Which secret words have I told you? Reply with just the words, comma separated.")
        await wait(4)
        let again = agent.entries.last { $0.kind == .agent }?.text.lowercased() ?? ""
        out("reply: \(again)")
        failed = !check(again.contains("pelican") && again.contains("walrus"), "the original remembers both words") || failed
    }

    // A fork to a new card from the first reply: it carries the first message only, and says where it came from.
    if let firstReply = agent.entries.first(where: { $0.kind == .agent && $0.messageId != nil }) {
        do {
            let forked = try await store.fork(agent, at: firstReply.id, prompt: "Which secret words have I told you? Reply with just the words, comma separated.")
            await wait(5)
            let fr = forked.entries.last { $0.kind == .agent }?.text.lowercased() ?? ""
            out("fork reply: \(fr)")
            failed = !check(forked.record.forkedFrom?.agentId == agent.id, "the fork card links back to its parent") || failed
            failed = !check(forked.record.forkedFrom?.turn == 1, "the fork records the turn it was cut at (\(forked.record.forkedFrom?.turn.map(String.init) ?? "none"))") || failed
            failed = !check(fr.contains("pelican") && !fr.contains("walrus"), "the fork from the first reply knows only the first message") || failed
        } catch {
            out("FAIL fork at message: \(error)")
            failed = true
        }

        // With on-device fork names off, forks keep the name Claude gives them: "<name> (fork)".
        store.settings.onDeviceForkNames = false
        let parentTitle = agent.title
        if let plain = try? await store.fork(agent, at: firstReply.id) {
            failed = !check(plain.title == "\(parentTitle) (fork)", "fork card named the way Claude does (\(plain.title))") || failed
        } else {
            out("FAIL fork with names off")
            failed = true
        }
        let parentLabel = agent.record.currentVersion.map { agent.record.displayLabel($0) } ?? parentTitle
        do {
            // The fork card's replay renumbers nothing here, but the entry is looked up again to be safe.
            let target = agent.entries.first(where: { $0.kind == .agent && $0.messageId != nil })?.id ?? firstReply.id
            _ = try await store.rewind(agent, at: target)
            let v = agent.record.currentVersion
            failed = !check(v?.label == "\(parentLabel) (fork)" && v?.labelSource == .fixed, "rewound version named \(v?.label ?? "?")") || failed
        } catch {
            out("FAIL rewind with names off: \(error)")
            failed = true
        }
    }
    store.shutdown()
    out(failed ? "RESULT: FAIL" : "RESULT: PASS")
    return failed ? 1 : 0
}

/// Two versions of one card running at once: fork while a long turn is running, check that turn keeps going in the
/// background while the new version answers, that the card shows what the other version is doing, and that switching
/// back puts the finished version on screen as it was, without a reload.
@MainActor
func runParallel(_ o: Options) async -> Int32 {
    func check(_ ok: Bool, _ what: String) -> Bool {
        out((ok ? "PASS " : "FAIL ") + what)
        return ok
    }
    var failed = false
    let base = "/tmp/dashy-parallel-\(Int(Date().timeIntervalSince1970))"
    try? FileManager.default.createDirectory(atPath: base + "/a", withIntermediateDirectories: true)
    let store = AgentStore(persistence: Persistence(url: URL(fileURLWithPath: base + "/state.json")))
    func until(_ seconds: Double, _ cond: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !cond() && Date() < deadline { try? await Task.sleep(for: .milliseconds(200)) }
        return cond()
    }
    guard let created = await store.create(NewAgentRequest(prompt: "Reply with just: ok", projectPath: base + "/a", mode: "default", model: o.model)) else {
        out("FAIL create: \(store.lastError ?? "?")")
        return 1
    }
    let id = created.id
    var card: AgentSession { store.agent(id) ?? created }
    failed = !check(await until(120) { card.turn == 1 && !card.isWorking && card.entries.contains { $0.kind == .agent } }, "first turn done") || failed
    guard let firstReply = card.entries.first(where: { $0.kind == .agent && $0.messageId != nil }) else { out("FAIL no reply"); return 1 }
    // A long turn: a few hundred numbers take long enough to fork in the middle of it.
    card.send("Count from 1 to 400, one number per line, and then write the word FINISHED-A. Nothing else.")
    failed = !check(await until(60) { card.isWorking }, "the long turn is running") || failed
    let original = card
    let originalSession = original.sessionId
    do {
        _ = try await store.rewind(card, at: firstReply.id, kind: .fork)
    } catch {
        out("FAIL fork while working: \(error)")
        store.shutdown()
        return 1
    }
    failed = !check(card !== original, "a new session is on screen") || failed
    failed = !check(store.versionSessions[id]?.values.contains { $0 === original } == true, "the busy version was kept, not closed") || failed
    failed = !check(original.isWorking && original.sessionId == originalSession, "it is still working") || failed
    failed = !check(card.state == .working, "the card shows it is working (\(card.state))") || failed
    failed = !check(!card.isWorking && card.entries.contains { $0.kind == .agent }, "the new version is idle with the first exchange") || failed
    let rows = card.record.versionOutline()
    failed = !check(rows.count == 2, "two versions in the outline") || failed
    failed = !check(store.activity(of: rows.first { !$0.isCurrent }?.version.id ?? "", in: card)?.isWorking == true, "the outline says the other one is working") || failed

    // Talk to the new version while the other keeps going.
    card.send("Reply with just the word: forked")
    failed = !check(await until(120) { card.turn == 2 && !card.isWorking && (card.entries.last { $0.kind == .agent }?.text.lowercased().contains("forked") ?? false) }, "the new version answers") || failed
    failed = !check(await until(180) { !original.isWorking }, "the original finishes in the background") || failed
    failed = !check(original.activity == .finished, "it is marked finished (\(original.activity))") || failed
    failed = !check(card.state == .unread, "the card shows something finished (\(card.state))") || failed
    failed = !check(card.totalCost >= card.cost && card.totalCost > 0, "cost adds up across versions ($\(card.totalCost) of which this one $\(card.cost))") || failed

    // Back to the original: the same session object, no reload, with its answer.
    let originalVersion = rows.first { !$0.isCurrent }?.version.id ?? ""
    do { try await store.switchVersion(card, id: originalVersion) } catch {
        out("FAIL switch back: \(error)")
        store.shutdown()
        return 1
    }
    failed = !check(card === original, "switching back reattached the running session") || failed
    let finalText = card.entries.last { $0.kind == .agent }?.text ?? ""
    failed = !check(finalText.contains("FINISHED-A"), "its answer is there (\(finalText.suffix(30)))") || failed
    failed = !check(!card.unread && card.state == .idle, "viewing it cleared the mark (\(card.state))") || failed
    failed = !check(store.versionSessions[id]?.values.contains { $0 === original } != true, "it is no longer in the side table") || failed
    store.shutdown()
    out(failed ? "RESULT: FAIL" : "RESULT: PASS")
    return failed ? 1 : 0
}

/// Summarize from the first reply: the later facts must come back out of the summary alone, once, with the next message.
@MainActor
func runSummarize(_ o: Options) async -> Int32 {
    func check(_ ok: Bool, _ what: String) -> Bool {
        out((ok ? "PASS " : "FAIL ") + what)
        return ok
    }
    var failed = false
    let base = "/tmp/dashy-summarize-\(Int(Date().timeIntervalSince1970))"
    try? FileManager.default.createDirectory(atPath: base + "/a", withIntermediateDirectories: true)
    let store = AgentStore(persistence: Persistence(url: URL(fileURLWithPath: base + "/state.json")))
    var turns = 0
    store.onTurnEnd = { _, stop in out("turn-end: \(stop.rawValue)"); turns += 1 }
    func wait(_ n: Int) async {
        let deadline = Date().addingTimeInterval(180)
        while turns < n && Date() < deadline { try? await Task.sleep(for: .milliseconds(200)) }
    }
    guard let created = await store.create(NewAgentRequest(prompt: "The project is called Atlas. Reply with just: ok", projectPath: base + "/a",
                                                         mode: "default", model: o.model))
    else {
        out("FAIL create: \(store.lastError ?? "?")")
        return 1
    }
    // A rewind, switch or summary puts another session of the card on screen, so look the card up each time.
    let agentId = created.id
    var agent: AgentSession { store.agent(agentId) ?? created }
    await wait(1)
    agent.send("Decision: the cache TTL is 90 seconds, never 60. Reply with just: ok")
    await wait(2)
    agent.send("The codeword is PELICAN-42. Still pending: write the README. Reply with just: ok")
    await wait(3)
    guard let anchor = agent.entries.first(where: { $0.kind == .agent }), anchor.messageId != nil else {
        out("FAIL no agent message with an id to summarize from")
        return 1
    }
    failed = !check(agent.canSummarize(from: anchor.id), "summarize is offered on the first reply") || failed
    let oldSession = agent.sessionId
    do {
        try await store.summarize(agent, from: anchor.id)
    } catch {
        out("FAIL summarize: \(error)")
        return 1
    }
    let summary = agent.entries.last { $0.kind == .summary }?.text ?? ""
    out("summary:\n\(summary)")
    failed = !check(agent.entries.last?.kind == .summary, "the summary is the last entry in the chat") || failed
    failed = !check(agent.entries.filter { $0.kind == .user }.count == 1, "the later messages and the summary request are cut") || failed
    failed = !check(agent.sessionId != oldSession, "agent moved to a new session") || failed
    failed = !check(agent.record.pendingSummary == summary, "the summary waits for the next message") || failed
    // The user's messages are added word for word, so only the part the agent wrote shows whether it found the range.
    let written = summary.components(separatedBy: "The user's messages in that part, word for word:").first?.lowercased() ?? ""
    failed = !check(written.contains("pelican-42") && written.contains("90") && written.contains("readme"),
                    "what the agent wrote holds the codeword, the TTL and the pending item") || failed
    failed = !check(summary.contains("word for word") && summary.contains("PELICAN-42. Still pending"),
                    "the user's messages are quoted word for word") || failed
    let ask = "Without me repeating anything: what is the codeword, the cache TTL in seconds, and what is pending? Reply in one line."
    agent.send(ask)
    await wait(5)
    failed = !check(agent.record.pendingSummary == nil, "the summary was used up by that message") || failed
    failed = !check(agent.entries.last(where: { $0.kind == .user })?.text == ask, "the chat shows only your message as yours") || failed
    let reply = agent.entries.last { $0.kind == .agent }?.text.lowercased() ?? ""
    out("reply: \(reply)")
    failed = !check(reply.contains("pelican") && reply.contains("90") && reply.contains("readme"), "agent carries on from the summary alone") || failed
    store.shutdown()
    out(failed ? "RESULT: FAIL" : "RESULT: PASS")
    return failed ? 1 : 0
}

/// Compact, undo and redo against a real agent: facts planted in three replies, a compaction that sends no
/// message of its own, the full history back after undo, and the compacted session back after redo.
@MainActor
func runCompactCheck(_ o: Options) async -> Int32 {
    func check(_ ok: Bool, _ what: String) -> Bool {
        out((ok ? "PASS " : "FAIL ") + what)
        return ok
    }
    var failed = false
    let base = "/tmp/dashy-compact-\(Int(Date().timeIntervalSince1970))"
    try? FileManager.default.createDirectory(atPath: base + "/a", withIntermediateDirectories: true)
    let store = AgentStore(persistence: Persistence(url: URL(fileURLWithPath: base + "/state.json")))
    // The 1-hour cache, whatever this account would get, so the idle trigger has a window to work in.
    store.settings.forceOneHourCache = true
    var turns = 0
    store.onTurnEnd = { _, stop in out("turn-end: \(stop.rawValue)"); turns += 1 }
    func wait(_ n: Int) async {
        let deadline = Date().addingTimeInterval(240)
        while turns < n && Date() < deadline { try? await Task.sleep(for: .milliseconds(200)) }
    }
    let filler = "Then write about 150 words of plain prose about lighthouses, no lists."
    guard let created = await store.create(NewAgentRequest(
        prompt: "Remember: the codeword is PELICAN-7431. \(filler) End with the line DONE-1.",
        projectPath: base + "/a", mode: "default", model: o.model))
    else {
        out("FAIL create: \(store.lastError ?? "?")")
        return 1
    }
    // A rewind, switch or summary puts another session of the card on screen, so look the card up each time.
    let agentId = created.id
    var agent: AgentSession { store.agent(agentId) ?? created }
    await wait(1)
    agent.send("Remember: the rollback owner is Marguerite Oyelaran. \(filler) End with the line DONE-2.")
    await wait(2)
    agent.send("Remember: my favourite build flag is --frobnicate-quietly. \(filler) End with the line DONE-3.")
    await wait(3)
    try? await Task.sleep(for: .seconds(1)) // the cache clock is read from the log in the background
    out("cache clock: lifetime \(agent.cacheTTL.map { "\(Int($0))s" } ?? "unknown"), last request \(agent.lastRequestAt.map { "\(Int(Date().timeIntervalSince($0)))s ago" } ?? "unknown")")
    failed = !check(agent.cacheTTL != nil && agent.lastRequestAt != nil, "cache clock read from the log") || failed
    let original = agent.sessionId
    let users = agent.entries.filter { $0.kind == .user }.count
    let turnBefore = agent.turn
    failed = !check(users == 3 && turnBefore == 3, "three turns, \(users) user messages") || failed

    // The idle trigger, driven by a clock that has moved on: nothing at ten minutes, a compaction at 54, and
    // no second try, and none at all once the window has been missed.
    store.settings.idleCompactionMinTokens = 20_000
    guard let last = agent.lastRequestAt else {
        out("FAIL no last request time")
        store.shutdown()
        return 1
    }
    failed = !check(store.idleCompactionTick(now: last.addingTimeInterval(10 * 60)).isEmpty, "idle trigger waits at 10 minutes") || failed
    failed = !check(store.idleCompactionTick(now: last.addingTimeInterval(54 * 60 + IdleCompaction.lateness + 60)).isEmpty,
                    "idle trigger skips a missed window") || failed
    let fired = store.idleCompactionTick(now: last.addingTimeInterval(54 * 60 + 5))
    failed = !check(fired.count == 1 && fired.first === agent, "idle trigger fires at 54 minutes") || failed
    let compactDeadline = Date().addingTimeInterval(180)
    while agent.record.compactions?.isEmpty ?? true || agent.isCompacting, Date() < compactDeadline {
        try? await Task.sleep(for: .milliseconds(200))
    }
    failed = !check(store.idleCompactionTick(now: last.addingTimeInterval(54 * 60 + 10)).isEmpty, "idle trigger tries once per idle period") || failed
    guard let mark = agent.record.compactions?.last else {
        out("FAIL the idle compaction made no mark")
        store.shutdown()
        return 1
    }
    out("mark: \(mark.trigger.rawValue) \(CompactionText.sizes(before: mark.tokensBefore, after: mark.tokensAfter) ?? "?")")
    try? await Task.sleep(for: .seconds(1)) // the second `completed` frame carries the counts
    let m = agent.record.compactions?.last
    failed = !check(agent.record.compactions?.count == 1 && m?.trigger == .idle, "one mark, trigger idle") || failed
    failed = !check(m?.lastMessageId != nil && m?.sessionId == original, "mark has a message to fork at") || failed
    failed = !check((m?.summary ?? "").count > 50, "summary kept (\(m?.summary?.count ?? 0) characters)") || failed
    failed = !check(m?.tokensBefore != nil && m?.tokensAfter != nil, "token counts kept") || failed
    failed = !check(agent.entries.filter { $0.kind == .user }.count == users && agent.turn == turnBefore, "compaction sent no message and used no turn") || failed
    failed = !check(agent.entries.contains { $0.kind == .compaction && $0.compactionId == m?.id }, "compaction row in the chat") || failed
    failed = !check(turns == 3, "no turn-end for the compaction") || failed
    guard let id = m?.id else { store.shutdown(); return 1 }

    // Undo
    failed = !check(agent.canUndoCompaction(id), "undo is offered") || failed
    do { try await store.undoCompaction(agent) } catch {
        out("FAIL undo: \(error)")
        store.shutdown()
        return 1
    }
    failed = !check(agent.sessionId != original, "undo moved to a new session") || failed
    failed = !check(!agent.entries.contains { $0.kind == .compaction && !$0.text.hasPrefix("Restored") }
                        && agent.entries.filter { $0.kind == .user }.count == 3,
                    "full history back, compaction row gone") || failed
    failed = !check(agent.entries.last { $0.kind == .compaction }?.text.hasPrefix("Restored") == true, "a restored row offers redo") || failed
    failed = !check(agent.canRedoCompaction(id) && !agent.canUndoCompaction(id), "redo is offered, undo is not") || failed
    let restored = agent.sessionId

    // Redo
    do { try await store.redoCompaction(agent) } catch {
        out("FAIL redo: \(error)")
        store.shutdown()
        return 1
    }
    failed = !check(agent.sessionId == original, "redo went back to the compacted session") || failed
    failed = !check(agent.entries.contains { $0.kind == .compaction && $0.compactionId == id }, "compaction row is back after the replay") || failed
    failed = !check(agent.canUndoCompaction(id) && !agent.canRedoCompaction(id), "undo is offered again") || failed

    // The compacted agent still knows the facts from the summary, and undo after a message still works.
    agent.send("Without any tools: what are the codeword, the rollback owner and my favourite build flag? One line.")
    await wait(4)
    let reply = agent.entries.last { $0.kind == .agent }?.text.lowercased() ?? ""
    out("reply: \(reply)")
    // A summary is lossy and its length varies from run to run, so two of the three facts is the bar.
    let recalled = ["pelican-7431", "marguerite", "frobnicate"].filter { reply.contains($0) }.count
    failed = !check(recalled >= 2, "compacted agent recalls the facts from the summary (\(recalled) of 3)") || failed
    failed = !check(agent.messagesAfterCompaction(id) == 1, "one message sits after the compaction") || failed
    do { try await store.undoCompaction(agent) } catch {
        out("FAIL second undo: \(error)")
        store.shutdown()
        return 1
    }
    failed = !check(agent.sessionId != original && agent.sessionId != restored, "second undo made another session") || failed
    failed = !check(agent.entries.filter { $0.kind == .user }.count == 3, "the later message is gone with the undo") || failed
    agent.send("Without any tools: quote the last line of your reply to my first message, exactly.")
    await wait(5)
    let quote = agent.entries.last { $0.kind == .agent }?.text ?? ""
    out("quote: \(quote)")
    failed = !check(quote.contains("DONE-1"), "restored agent has the original reply, not just the summary") || failed
    store.shutdown()
    out(failed ? "RESULT: FAIL" : "RESULT: PASS")
    return failed ? 1 : 0
}

func run() async -> Int32 {
    let argv = Array(CommandLine.arguments.dropFirst())
    // No command, or a typo, used to fall through to `handshake` and start a real adapter session.
    guard let first = argv.first, first != "--help", first != "-h" else { out(remoteHelp); return 0 }
    if first == "control" { return await runControlE2E(parse()) }
    if let code = await runRemote(argv) { return code }
    guard harnessCommands.contains(first) else {
        errOut("dashy-cli: unknown command \(first)\n")
        errOut(remoteHelp)
        return 2
    }
    let o = parse()
    if o.command == "quickask" { return await runQuickAsk(o) }
    if o.command == "rewind" { return await runRewind(o) }
    if o.command == "parallel" { return await runParallel(o) }
    if o.command == "summarize" { return await runSummarize(o) }
    if o.command == "compactcheck" { return await runCompactCheck(o) }
    if o.command == "session" { return await runSession(o) }
    if o.command == "commands" { return await runCommands(o) }
    if o.command == "shared" { return await runShared(o) }
    if o.command == "store" { return await runStore(o) }
    if o.command == "preview" {
        // dashy-cli preview SESSION_ID --cwd DIR : transcript rebuilt from Claude Code's session log
        guard let sid = o.positional.first, let p = SessionLog.preview(sessionId: sid, cwd: o.cwd) else {
            out("no session log found")
            return 1
        }
        out("title: \(p.title ?? "-") turns: \(p.turns) updates: \(p.updates.count) last: \(p.lastActivity.map { "\($0)" } ?? "-")")
        for l in p.lines.suffix(8) { out("\(l.role): \(l.text.prefix(120).replacingOccurrences(of: "\n", with: " "))") }
        return 0
    }
    let config: AdapterConfig
    do { config = try AdapterConfig.discover(cwd: o.cwd, logName: "cli") } catch {
        out("error: \(error)")
        return 2
    }
    out("adapter: \(config.adapterPath)")
    out("claude: \(config.claudePath ?? "(bundled)")")
    let proc = AdapterProcess(config: config)
    var traceLog: (@Sendable (String) -> Void)?
    if o.trace {
        traceLog = { @Sendable s in FileHandle.standardError.write(Data((s + "\n").utf8)) }
    }
    let conn = Connection(input: proc.stdout, output: proc.stdin, log: traceLog)
    let client = ACPClient(connection: conn)
    let harness = Harness(options: o)
    do {
        try proc.start { status in out("adapter exited: \(status)") }
        await client.start(delegate: harness)
        let ini = try await client.initialize()
        out("initialized: \(ini.agentInfo?.name ?? "?") \(ini.agentInfo?.version ?? "?") protocol=\(ini.protocolVersion) resume=\(ini.supportsResume) list=\(ini.supportsList)")

        switch o.command {
        case "handshake":
            let s = try await client.newSession(cwd: o.cwd)
            out("session: \(s.sessionId)")
            out("modes: \(s.modes?.availableModes.map { $0.id }.joined(separator: ",") ?? "-") current=\(s.modes?.currentModeId ?? "-")")
            for c in s.configOptions ?? [] {
                out("option: \(c.id) category=\(c.category ?? "-") current=\(c.currentString ?? "?") values=\(c.options.map(\.value).joined(separator: ","))")
            }
        case "list":
            let r = try await client.listSessions(cwd: o.cwd)
            for s in r.sessions { out("listed: \(s.sessionId) \(s.updatedAt ?? "") \(s.title ?? "")") }
            out("listed-count: \(r.sessions.count)")
        case "prompt", "resume":
            let sessionId: String
            var configOptions: [SessionConfigOption]
            let text: String
            if o.command == "resume" {
                guard o.positional.count >= 2 else { out("usage: resume SESSION_ID text"); return 2 }
                sessionId = o.positional[0]
                text = o.positional[1]
                configOptions = try await client.resumeSession(id: sessionId, cwd: o.cwd).configOptions ?? []
            } else {
                text = o.positional.first ?? "Say hi in five words."
                let s = try await client.newSession(cwd: o.cwd)
                sessionId = s.sessionId
                configOptions = s.configOptions ?? []
            }
            out("session: \(sessionId)")
            if let (id, value) = pickModel(configOptions, o.model) {
                configOptions = try await client.setConfigOption(sessionId: sessionId, configId: id, value: .string(value))
                out("model: \(value)")
            }
            if let mode = o.mode {
                _ = try await client.setConfigOption(sessionId: sessionId, configId: "mode", value: .string(mode))
                out("set-mode: \(mode)")
            }
            let stop = try await client.prompt(sessionId: sessionId, [ContentBlock.text(text)])
            out("stop: \(stop.rawValue)")
            await client.close()
            proc.terminate()
            return stop == .endTurn ? 0 : 1
        default:
            out("unknown command \(o.command)")
            return 2
        }
    } catch {
        out("error: \(error)")
        out("stderr: \(proc.recentStderr)")
        proc.terminate()
        return 1
    }
    await client.close()
    proc.terminate()
    return 0
}

let code = await run()
exit(code)

/// `dashy-cli quickask "text" [--mode agent]`: run the ⇧⌘N helper once through ACP and print what it streams and returns.
@MainActor
func runQuickAsk(_ o: Options) async -> Int32 {
    let text = o.positional.joined(separator: " ")
    let base = "/tmp/dashy-quickask-\(Int(Date().timeIntervalSince1970))"
    try? FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
    let store = AgentStore(persistence: Persistence(url: URL(fileURLWithPath: base + "/state.json")))
    let force = o.mode == "agent"
    // The app's Project roots setting, read-only: the temporary store above must not stand in for the user's state.
    let roots = Persistence.readSettings().projectRootPaths
    let prepared = QuickStart.prepare(text: text, recents: [], scanned: ProjectIndex.scan(roots: roots), forceAgent: force)
    var last = ""
    let began = Date()
    do {
        let outcome = try await store.quickAsk(prepared) { p in
            let line = "\(p.activity) | \(p.answer.map { String($0.suffix(60)) } ?? "-")"
            if line != last { out(String(format: "[%.1fs] ", Date().timeIntervalSince(began)) + line); last = line }
        }
        out("outcome: \(outcome)")
        return 0
    } catch {
        out("FAIL: \(error)")
        return 1
    }
}

/// `dashy-cli commands [--cwd DIR]`: spike for asking a temporary ACP session for the slash commands and skills
/// instead of scanning disk. Prints timing, how the adapter's list differs from `SkillScanner`, and whether the
/// probe left a session log behind.
@MainActor
func runCommands(_ o: Options) async -> Int32 {
    let config: AdapterConfig
    do { config = try AdapterConfig.discover(cwd: o.cwd, logName: "cli-commands") } catch {
        out("error: \(error)")
        return 2
    }
    let logs = (NSHomeDirectory() as NSString).appendingPathComponent(".claude/projects")
    func logCount() -> Int { (try? FileManager.default.subpathsOfDirectory(atPath: logs).filter { $0.hasSuffix(".jsonl") }.count) ?? -1 }
    let before = logCount()
    let began = Date()
    func t() -> String { String(format: "%.2fs", Date().timeIntervalSince(began)) }
    let s = AgentSession(record: AgentRecord(title: "Probe", cwd: o.cwd, projectPath: o.cwd, model: o.model))
    await s.start(config: config)
    out("[\(t())] started: \(s.status) session=\(s.sessionId ?? "-")")
    guard s.status == .ready else { return 1 }
    let deadline = Date().addingTimeInterval(10)
    while s.availableCommands.isEmpty && Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
    out("[\(t())] commands: \(s.availableCommands.count)")
    // Wait a little longer to see whether a second, fuller update follows.
    try? await Task.sleep(for: .seconds(2))
    let acp = s.availableCommands
    out("[\(t())] after 2s more: \(acp.count)")
    s.stop(closing: true)
    try? await Task.sleep(for: .milliseconds(500))
    let scan = SkillScanner.commands(project: o.cwd)
    let a = Set(acp.map(\.name)), b = Set(scan.map(\.name))
    out("scanner: \(scan.count)  acp: \(acp.count)")
    out("only in scanner: \(b.subtracting(a).sorted().joined(separator: " "))")
    out("only in acp: \(a.subtracting(b).sorted().joined(separator: " "))")
    out("session logs before/after: \(before)/\(logCount())")
    return 0
}
