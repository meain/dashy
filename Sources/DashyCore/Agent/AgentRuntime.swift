import Foundation

/// The adapter process + ACP connection behind a root agent. Routes traffic by
/// sessionId to the root session and its subagents.
@MainActor
final class AgentRuntime {
    let process: AdapterProcess
    let client: ACPClient
    private let bridge: RuntimeBridge
    private var sessions: [String: WeakSession] = [:]
    private var pendingRoot: WeakSession?
    private(set) var initialize: InitializeResponse?

    struct WeakSession { weak var session: AgentSession? }

    init(config: AdapterConfig) {
        process = AdapterProcess(config: config)
        let conn = Connection(input: process.stdout, output: process.stdin, log: nil)
        client = ACPClient(connection: conn)
        bridge = RuntimeBridge(cwd: config.cwd)
        bridge.runtime = self
    }

    func launch() async throws {
        try process.start { [weak self] _ in
            Task { @MainActor in self?.processExited() }
        }
        await client.start(delegate: bridge)
        initialize = try await client.initialize()
    }

    func register(_ s: AgentSession) {
        if let sid = s.sessionId {
            sessions[sid] = WeakSession(session: s)
            if pendingRoot?.session === s { pendingRoot = nil }
        } else {
            pendingRoot = WeakSession(session: s)
        }
    }

    /// Known session for an id; traffic for an unknown id is a subagent of the root
    /// (its `subagent_update` may arrive after its first messages).
    func session(for sessionId: String) -> AgentSession? {
        if let s = sessions[sessionId]?.session { return s }
        if let p = pendingRoot?.session { return p } // before session/new returns
        return root?.child(for: sessionId, name: nil, task: nil)
    }

    var root: AgentSession? {
        sessions.values.compactMap(\.session).first { !$0.isSubagent } ?? pendingRoot?.session
    }

    func shutdown() {
        let c = client
        let terminals = bridge.terminals
        Task {
            await terminals.killAll()
            await c.close()
        }
        process.terminate()
    }

    private func processExited() {
        root?.disconnected(error: nil)
    }

    // MARK: Routed from the bridge

    func update(_ n: SessionNotification) {
        session(for: n.sessionId)?.handle(n.update)
    }

    func permission(_ r: RequestPermissionRequest) async -> PermissionOutcome {
        guard let s = session(for: r.sessionId) else { return .cancelled }
        if case .permission(let o) = await s.waitFor(.permission(r), toolCallId: r.toolCall.toolCallId) { return o }
        return .cancelled
    }

    func elicit(_ r: ElicitationRequest) async -> ElicitationResponse {
        guard let s = r.sessionId.flatMap({ session(for: $0) }) ?? root else { return .cancel }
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
        root?.disconnected(error: error)
    }
}

/// Non-isolated delegate that hops onto the main actor.
final class RuntimeBridge: ACPClientDelegate, @unchecked Sendable {
    weak var runtime: AgentRuntime?
    let cwd: String
    let terminals: AgentTerminals
    private let lock = NSLock()
    private var terminalSessions: [String: String] = [:]

    init(cwd: String) {
        self.cwd = cwd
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

    func sessionUpdate(_ n: SessionNotification) async {
        await MainActor.run { runtime?.update(n) }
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
