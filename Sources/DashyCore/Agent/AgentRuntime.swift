import Foundation
import os

private let log = Logger(subsystem: "dev.meain.dashy", category: "runtime")

/// The one adapter process + ACP connection shared by every agent. Routes traffic by
/// sessionId to the root sessions and their subagents.
@MainActor
final class AgentRuntime {
    let process: AdapterProcess
    let client: ACPClient
    private let bridge: RuntimeBridge
    private var sessions: [String: WeakSession] = [:]
    /// Notifications for session ids nobody owns yet (a new session's first updates, a subagent's
    /// traffic ahead of its `subagent_update`). Flushed when the id is registered.
    private var orphans: [String: [SessionNotification]] = [:]
    private var closing: [String: Task<Void, Never>] = [:]
    /// Open /btw forks by session id. They are not agents, so `sessions` doesn't know them.
    private var sideChats: [String: SideChat] = [:]
    /// Only one `session/new` is in flight at a time: its session id is unknown until it returns,
    /// so overlapping calls couldn't tell whose early updates are whose.
    private var newTail: Task<Void, Never>?
    private var creating: AgentSession?
    private var exited = false
    private var stopping = false
    private(set) var initialize: InitializeResponse?
    /// Called once when the adapter process dies on its own (not through `shutdown`).
    var onExit: (() -> Void)?
    /// The MCP servers an agent's sessions get. The store sets it (it knows the settings); the default is none.
    var toolsProvider: @MainActor (UUID) -> SessionTools = { _ in .none }

    /// Which agent this process is. The store sets it at launch; tests get Claude.
    var provider: Provider = .claude

    /// What the adapter said it can do; everything on until it has answered `initialize` (and for the test fakes).
    var caps: ProviderCaps { initialize.map(ProviderCaps.init) ?? .all }

    /// Whether an agent in this folder gets the project's direnv environment. The store sets it (settings).
    var envEnabled: @MainActor (String) -> Bool = { _ in true }

    /// Variables every session gets on top of the project's environment (the prompt cache lifetime). The store
    /// sets it (settings).
    var extraEnv: @MainActor () -> [String: String] = { [:] }

    /// The `dashy` MCP server plus the project's direnv environment for a session call. The env can take a
    /// while on a cold nix shell, so call this before anything serialised (`createSession`) is started.
    func sessionTools(for s: AgentSession) async -> SessionTools {
        if let o = s.toolsOverride {
            s.envState = .off
            return o
        }
        let tools = toolsProvider(s.record.id)
        let extra = extraEnv()
        guard envEnabled(s.record.cwd) else {
            s.envState = .off
            s.envSnapshot = nil
            return ProjectEnv.apply(extra, to: tools)
        }
        s.envState = .loading
        let outcome = await ProjectEnv.shared.resolve(cwd: s.record.cwd)
        switch outcome {
        case .none:
            s.envState = .off
            s.envSnapshot = nil
        case .loaded(let snap, _):
            s.envState = .loaded(vars: snap.env.count)
            s.envSnapshot = snap
        case .blocked(let root):
            s.envState = .blocked(root: root)
            s.envSnapshot = nil
        case .failed(let root, let message):
            s.envState = .failed(root: root, message: message)
            s.envSnapshot = nil
        }
        return ProjectEnv.apply((outcome.snapshot?.env ?? [:]).merging(extra) { _, new in new }, to: tools)
    }

    struct WeakSession { weak var session: AgentSession? }

    init(config: AdapterConfig) {
        process = AdapterProcess(config: config)
        let conn = Connection(input: process.stdout, output: process.stdin, log: nil)
        client = ACPClient(connection: conn)
        bridge = RuntimeBridge()
        bridge.runtime = self
    }

    /// For tests: a runtime on a connection to a fake adapter (pipes). Its process is never started; it counts as
    /// alive while the fake is, and `connectForTests` wires the connection up instead of `launch`.
    init(testConnection conn: Connection) {
        process = AdapterProcess(config: AdapterConfig(adapterPath: "/usr/bin/false", claudePath: nil, cwd: "/tmp", logName: "runtime-test"))
        client = ACPClient(connection: conn)
        bridge = RuntimeBridge()
        bridge.runtime = self
        fakeAdapter = true
    }

    func connectForTests() async { await client.start(delegate: bridge) }

    private var fakeAdapter = false

    var isAlive: Bool { !exited && !stopping && (fakeAdapter || process.isRunning) }

    func launch() async throws {
        // Spawning reads the login PATH (`ShellEnvironment.base`), which may still be resolving: off the main actor.
        let process = self.process
        let exited: @Sendable (Int32) -> Void = { [weak self] _ in
            Task { @MainActor in self?.processExited() }
        }
        try await Task.detached(priority: .userInitiated) { try process.start(onExit: exited) }.value
        await client.start(delegate: bridge)
        initialize = try await client.initialize()
        if let initialize { ProviderCaps.remember(ProviderCaps(initialize), for: provider.id) }
    }

    // MARK: Sessions

    /// Route traffic for the session's id here. Subagents are registered as they appear.
    func register(_ s: AgentSession) {
        guard let sid = s.sessionId else { return }
        sessions[sid] = WeakSession(session: s)
        for n in orphans.removeValue(forKey: sid) ?? [] { s.handle(n.update) }
    }

    func unregister(_ s: AgentSession) {
        guard let sid = s.sessionId, sessions[sid]?.session === s else { return }
        sessions[sid] = nil
    }

    /// `session/new`, one at a time. The session is registered before the next call starts.
    func createSession(for s: AgentSession) async throws -> NewSessionResponse {
        // Resolved first and outside the queue: a cold nix shell must not hold up other agents' starts.
        let tools = await sessionTools(for: s)
        let prev = newTail
        let task = Task { @MainActor () throws -> NewSessionResponse in
            await prev?.value
            creating = s
            defer { creating = nil }
            let r = try await client.newSession(cwd: s.record.cwd, tools: tools)
            s.hasDashyTools = !tools.servers.isEmpty
            sessions[r.sessionId] = WeakSession(session: s)
            for n in orphans.removeValue(forKey: r.sessionId) ?? [] { s.handle(n.update) }
            return r
        }
        newTail = Task { _ = await task.result }
        return try await task.value
    }

    /// Ask the adapter to drop a session (and its subagents') and stop routing to it.
    func closeSession(_ sid: String, subagents: [String]) {
        for id in [sid] + subagents { sessions[id] = nil }
        guard isAlive else { return }
        let c = client
        closing[sid] = Task {
            await c.closeSession(sessionId: sid)
            await MainActor.run { _ = closing.removeValue(forKey: sid) }
        }
    }

    /// Wait for a `session/close` still in flight, so a reload of the same id can't race it.
    func awaitClosed(_ sid: String) async {
        await closing[sid]?.value
    }

    /// Fork a session (the agent's own, or an earlier side chat's) for a side chat. The chat registers itself
    /// before it is prompted (`register(sideChat:)`), so its traffic never reaches the subagent fallback in `session(for:)`.
    func forkForSideChat(from sid: String, for s: AgentSession) async throws -> (sessionId: String, mode: String?) {
        let r = try await client.forkSession(id: sid, cwd: s.record.cwd, messageId: nil, title: s.title,
                                              claudeExtensions: provider.features.claudeExtensions)
        // The fork keeps the parent's mode: in Auto or bypass nothing asks, otherwise the asks come to `permission`.
        return (r.sessionId, r.modes?.currentModeId)
    }

    func register(sideChat chat: SideChat) {
        guard let sid = chat.sessionId else { return }
        sideChats[sid] = chat
        orphans[sid] = nil
    }

    func closeSideChat(_ chat: SideChat) {
        guard let sid = chat.sessionId else { return }
        sideChats[sid] = nil
        closeSession(sid, subagents: [])
    }

    /// Agents that own a session here (subagents excluded).
    var rootSessions: [AgentSession] {
        sessions.values.compactMap(\.session).filter { !$0.isSubagent }
    }

    /// Known session for an id. Traffic for an unknown id is a subagent of the root agent when exactly
    /// one agent is working (its `subagent_update` may never arrive); otherwise it waits in `orphans`.
    func session(for sessionId: String) -> AgentSession? {
        if let s = sessions[sessionId]?.session { return s }
        guard creating == nil else { return nil }
        // Only the Claude adapter sends traffic for subagents under ids we haven't seen; another provider's unknown
        // id (an opencode `ses_…`) is a fork or side chat still being registered, never a subagent.
        guard provider.features.subagentFallback else { return nil }
        // A UUID is a real Claude session (a fork or side chat not registered yet, an agent that was closed
        // or deleted), never a subagent: those have SDK agent ids. Adopting one gave the working agent an
        // empty "Subagent" child that sat in the Subagent and Background tabs until its state update arrived.
        guard UUID(uuidString: AgentSession.subagentBaseId(sessionId)) == nil else { return nil }
        let working = rootSessions.filter(\.isWorking)
        guard working.count == 1 else { return nil }
        return working[0].child(for: sessionId, name: nil, task: nil)
    }

    func shutdown() {
        stopping = true
        let c = client
        let terminals = bridge.terminals
        Task {
            await terminals.killAll()
            await c.close()
        }
        process.terminate()
    }

    private func processExited() {
        guard !exited else { return }
        exited = true
        if !stopping { onExit?() }
    }

    func cwd(for sessionId: String) -> String? {
        sessions[sessionId]?.session?.record.cwd
    }

    // MARK: Routed from the bridge

    func update(_ n: SessionNotification) {
        if let side = sideChats[n.sessionId] {
            side.handle(n.update)
        } else if let s = session(for: n.sessionId) {
            if let queued = orphans.removeValue(forKey: n.sessionId) { for q in queued { s.handle(q.update) } }
            s.handle(n.update)
        } else if orphans[n.sessionId] != nil || orphans.count < Self.orphanSessions {
            orphans[n.sessionId, default: []].append(n)
            if orphans[n.sessionId]!.count > Self.orphanUpdates {
                orphans[n.sessionId]!.removeFirst()
                noteDropped(n.sessionId, "its buffer of \(Self.orphanUpdates) updates is full, so the oldest are lost")
            }
        } else {
            noteDropped(n.sessionId, "\(Self.orphanSessions) other unknown sessions are already waiting")
        }
    }

    static let orphanSessions = 20
    static let orphanUpdates = 200
    /// Unknown session ids whose updates were dropped, so each is logged once and not per update.
    private var droppedFor: Set<String> = []

    private func noteDropped(_ sessionId: String, _ why: String) {
        guard droppedFor.count < 500, droppedFor.insert(sessionId).inserted else { return }
        let working = rootSessions.filter(\.isWorking).count
        log.error("dropping updates for unknown session \(sessionId, privacy: .public): \(why, privacy: .public) (\(working) agents working)")
    }

    /// How long a permission or question for a session nobody owns yet waits for it to turn up. A subagent's
    /// request can arrive before the `subagent_update` that names it, and with two or more agents working
    /// there is no telling whose it is until then.
    var unknownSessionWait: Duration = .seconds(5)

    /// `session(for:)`, waiting up to `unknownSessionWait` for an id nobody owns yet to be registered.
    func awaitSession(for sessionId: String) async -> AgentSession? {
        if let s = session(for: sessionId) { return s }
        let deadline = ContinuousClock.now + unknownSessionWait
        while ContinuousClock.now < deadline, !exited, !stopping {
            try? await Task.sleep(for: .milliseconds(50))
            if sideChats[sessionId] != nil { return nil }
            if let s = session(for: sessionId) { return s }
        }
        let working = rootSessions.filter(\.isWorking).count
        log.error("cancelling a request for unknown session \(sessionId, privacy: .public): nobody registered it within \(self.unknownSessionWait.components.seconds)s (\(working) agents working)")
        return nil
    }

    func permission(_ r: RequestPermissionRequest) async -> PermissionOutcome {
        if let side = sideChats[r.sessionId] { return await side.decide(r) }  // answered on the side chat's own card
        guard let s = await awaitSession(for: r.sessionId), sideChats[r.sessionId] == nil else { return .cancelled }
        var r = r
        // OpenCode keeps an "always" answer for the whole process and project, so it would also reach other agents
        // (Manual ones too). It isn't offered; Allow once and Deny remain.
        if s.record.providerID == .opencode {
            let kept = r.options.filter { $0.kind != .allowAlways && $0.kind != .rejectAlways }
            if kept.contains(where: \.isAllow) { r.options = kept }
        }
        if case .permission(let o) = await s.waitFor(.permission(r), toolCallId: r.toolCall.toolCallId) { return o }
        return .cancelled
    }

    func elicit(_ r: ElicitationRequest) async -> ElicitationResponse {
        guard let sid = r.sessionId, sideChats[sid] == nil else { return .cancel }
        guard let s = await awaitSession(for: sid), sideChats[sid] == nil else { return .cancel }
        let kind: PendingRequest.Kind
        if r.mode == "url", let url = r.url {
            kind = .url(message: r.message, url: url)
        } else if let q = QuestionForm(request: r) {
            kind = .question(q)
        } else {
            kind = .form(GenericForm(request: r))
        }
        if case .elicitation(let resp) = await s.waitFor(kind, toolCallId: r.toolCallId) { return resp }
        return .cancel
    }

    func terminalChanged(_ snap: TerminalSnapshot, sessionId: String) {
        session(for: sessionId)?.updateAgentTerminal(snap)
    }

    func disconnected(error: Error?) {
        processExited()
    }
}

/// Non-isolated delegate that hops onto the main actor.
final class RuntimeBridge: ACPClientDelegate, @unchecked Sendable {
    weak var runtime: AgentRuntime?
    let terminals: AgentTerminals
    private let lock = NSLock()
    private var terminalSessions: [String: String] = [:]

    init() {
        let box = TerminalOwnerBox()
        terminals = AgentTerminals { snap in box.changed(snap) }
        box.bridge = self
    }

    final class TerminalOwnerBox: @unchecked Sendable {
        weak var bridge: RuntimeBridge?
        func changed(_ s: TerminalSnapshot) { bridge?.terminalChanged(s) }
    }

    private func terminalChanged(_ s: TerminalSnapshot) {
        let sid = lock.withLock { terminalSessions[s.id] } ?? ""
        Task { @MainActor [weak self] in self?.runtime?.terminalChanged(s, sessionId: sid) }
    }

    /// Updates waiting for the main actor, oldest first (guarded by `lock`).
    private var queuedUpdates: [SessionNotification] = []

    /// Queue the update and return, instead of waiting for the main actor per message: with many agents
    /// streaming (or a session replaying its history) that was one main-actor hop per message, and the
    /// connection stalled on each. One drain job applies everything queued so far.
    ///
    /// Order still holds: a drain job is enqueued on the main actor no later than the update it applies,
    /// so it runs before anything the connection resumes on the main actor afterwards (the prompt
    /// response that ends a turn, a permission request for a tool call just announced).
    func sessionUpdate(_ n: SessionNotification) async {
        let first = lock.withLock { () -> Bool in
            queuedUpdates.append(n)
            return queuedUpdates.count == 1
        }
        guard first else { return }
        Task { @MainActor [weak self] in self?.drainUpdates() }
    }

    @MainActor private func drainUpdates() {
        let batch = lock.withLock { () -> [SessionNotification] in
            defer { queuedUpdates = [] }
            return queuedUpdates
        }
        for n in batch { runtime?.update(n) }
    }

    func requestPermission(_ r: RequestPermissionRequest) async -> PermissionOutcome {
        guard let rt = await MainActor.run(body: { runtime }) else { return .cancelled }
        return await rt.permission(r)
    }

    func elicit(_ r: ElicitationRequest) async -> ElicitationResponse {
        guard let rt = await MainActor.run(body: { runtime }) else { return .cancel }
        return await rt.elicit(r)
    }

    func readTextFile(sessionId: String, path: String, line: Int?, limit: Int?) async throws -> String {
        try ClientFileSystem.read(path: path, line: line, limit: limit)
    }

    func writeTextFile(sessionId: String, path: String, content: String) async throws {
        try ClientFileSystem.write(path: path, content: content)
    }

    func createTerminal(_ r: CreateTerminalRequest) async throws -> String {
        let cwd = await MainActor.run { runtime?.cwd(for: r.sessionId) } ?? NSHomeDirectory()
        let id = try await terminals.create(r, defaultCwd: cwd)
        lock.withLock { terminalSessions[id] = r.sessionId }
        return id
    }

    func terminalOutput(sessionId: String, terminalId: String) async throws -> (output: String, truncated: Bool, exit: TerminalExitStatus?) {
        try await terminals.output(terminalId)
    }

    func waitForTerminalExit(sessionId: String, terminalId: String) async throws -> TerminalExitStatus {
        try await terminals.waitForExit(terminalId)
    }

    func killTerminal(sessionId: String, terminalId: String) async throws { try await terminals.kill(terminalId) }
    func releaseTerminal(sessionId: String, terminalId: String) async throws { try await terminals.release(terminalId) }
    func extNotification(method: String, params: JSONValue) async {}

    func disconnected(error: Error?) async {
        await MainActor.run { runtime?.disconnected(error: error) }
    }
}
