import Foundation

/// What the agent can ask of the client. Implemented by `AgentSession`'s host.
public protocol ACPClientDelegate: AnyObject, Sendable {
    func sessionUpdate(_ notification: SessionNotification) async
    func requestPermission(_ request: RequestPermissionRequest) async -> PermissionOutcome
    func elicit(_ request: ElicitationRequest) async -> ElicitationResponse
    func readTextFile(sessionId: String, path: String, line: Int?, limit: Int?) async throws -> String
    func writeTextFile(sessionId: String, path: String, content: String) async throws
    func createTerminal(_ request: CreateTerminalRequest) async throws -> String
    func terminalOutput(sessionId: String, terminalId: String) async throws -> (output: String, truncated: Bool, exit: TerminalExitStatus?)
    func waitForTerminalExit(sessionId: String, terminalId: String) async throws -> TerminalExitStatus
    func killTerminal(sessionId: String, terminalId: String) async throws
    func releaseTerminal(sessionId: String, terminalId: String) async throws
    func extNotification(method: String, params: JSONValue) async
    func disconnected(error: Error?) async
}

/// Capabilities dashy advertises. AskUserQuestion only works when `elicitation.form` is present.
/// `_meta.terminal_output` makes claude-agent-acp attach Bash output to tool calls
/// (`_meta.terminal_output` / `terminal_exit`); it runs commands itself rather than via terminal/*.
public enum ClientCapabilities {
    public static let all: JSONValue = [
        // `jetbrains.air.capabilities: ["asyncTasks"]` makes the adapter report background shells as tasks we can stop.
        "_meta": ["terminal_output": true, "jetbrains": ["air": ["version": 1, "capabilities": ["asyncTasks"]]]],
        "fs": ["readTextFile": true, "writeTextFile": true],
        "terminal": true,
        "elicitation": ["form": [:]],
        "session": ["notices": [:], "compaction": [:], "configOptions": ["boolean": [:]]],
        "subagents": [:],
    ]
}

/// Typed ACP client API on top of `Connection`.
public final class ACPClient: ConnectionHandler, @unchecked Sendable {
    public let connection: Connection
    private weak var delegate: (any ACPClientDelegate)?

    public init(connection: Connection) {
        self.connection = connection
    }

    public func start(delegate: any ACPClientDelegate) async {
        self.delegate = delegate
        await connection.start(handler: self)
    }

    // MARK: Requests

    /// How long the adapter gets to answer each kind of request before it fails with `ACPError.timedOut`.
    /// A hung `session/new` would otherwise leave its agent on "Starting" for ever and, because creation runs
    /// one at a time, block every agent started after it. `session/prompt` has no limit: a turn can run for hours.
    public struct Timeouts: Sendable {
        /// `initialize`, `session/new`, `session/resume` and `session/fork` (they start MCP servers).
        public var session: Duration = .seconds(90)
        /// `session/load`: the longest silence on that session, since the replay of a long history takes a while.
        public var loadQuiet: Duration = .seconds(90)
        public var setConfigOption: Duration = .seconds(60)
        public var list: Duration = .seconds(30)
        public init() {}
    }

    public var timeouts = Timeouts()

    public func initialize() async throws -> InitializeResponse {
        try await connection.request(ACPMethod.initialize, InitializeRequest(
            protocolVersion: 1, clientCapabilities: ClientCapabilities.all,
            clientInfo: Implementation(name: "dashy", title: "Dashy", version: Dashy.version)),
            timeout: timeouts.session)
    }

    /// `tools` is the MCP server set for the session. The adapter fixes it at session start, so every
    /// new, load, resume and fork passes the same one.
    public func newSession(cwd: String, meta: JSONValue? = nil, tools: SessionTools = .none) async throws -> NewSessionResponse {
        try await connection.request(ACPMethod.sessionNew, NewSessionRequest(cwd: cwd, mcpServers: tools.servers, _meta: meta ?? tools.meta),
                                     timeout: timeouts.session)
    }

    public func resumeSession(id: String, cwd: String, tools: SessionTools = .none) async throws -> SessionStateResponse {
        try await connection.request(ACPMethod.sessionResume, ResumeSessionRequest(sessionId: id, cwd: cwd, mcpServers: tools.servers, _meta: tools.meta),
                                     timeout: timeouts.session)
    }

    public func loadSession(id: String, cwd: String, tools: SessionTools = .none) async throws -> SessionStateResponse {
        try await connection.request(ACPMethod.sessionLoad, LoadSessionRequest(sessionId: id, cwd: cwd, mcpServers: tools.servers, _meta: tools.meta),
                                     timeout: timeouts.loadQuiet, quietSession: id)
    }

    /// Copy a session up to the agent message `messageId` (inclusive). The fork point travels in `_meta`
    /// because the adapter reads it from there; without it the whole session is copied.
    /// The SDK titles a fork "<title> (fork)" and the adapter reports that title back, which would rename the
    /// agent's card, so `title` is set on the copy right away (best effort: a failure leaves the SDK title).
    public func forkSession(id: String, cwd: String, messageId: String?, title: String? = nil, tools: SessionTools = .none,
                            claudeExtensions: Bool = true) async throws -> ForkSessionResponse {
        var params: JSONValue = ["sessionId": .string(id), "cwd": .string(cwd), "mcpServers": .array(tools.servers)]
        var air: JSONValue = tools.meta?["jetbrains"]?["air"] ?? [:]
        if claudeExtensions, let messageId { air = air.setting("fork", ["version": 1, "messageId": .string(messageId)]) }
        if air.objectValue?.isEmpty == false { params = params.setting("_meta", ["jetbrains": ["air": air]]) }
        let forked = try await connection.request(ACPMethod.sessionFork, params, timeout: timeouts.session).decode(ForkSessionResponse.self)
        if claudeExtensions, let title, !title.isEmpty {
            _ = try? await connection.request(ACPMethod.sessionRename, ["sessionId": .string(forked.sessionId), "title": .string(title)] as JSONValue,
                                              timeout: timeouts.session)
        }
        return forked
    }

    public func listSessions(cwd: String?, cursor: String? = nil) async throws -> ListSessionsResponse {
        try await connection.request(ACPMethod.sessionList, ListSessionsRequest(cwd: cwd, cursor: cursor), timeout: timeouts.list)
    }

    public func prompt(sessionId: String, _ blocks: [ContentBlock]) async throws -> StopReason {
        let params: JSONValue = ["sessionId": .string(sessionId), "prompt": try JSONValue(encoding: blocks)]
        let r = try await connection.request(ACPMethod.sessionPrompt, params)
        guard let raw = r["stopReason"]?.stringValue else {
            throw ACPError(code: ACPError.internalError, message: "prompt response without stopReason: \(r.compactString)")
        }
        // Future stop reasons are treated as a normal end of turn.
        return StopReason(rawValue: raw) ?? .endTurn
    }

    public func cancel(sessionId: String) async {
        try? await connection.notify(ACPMethod.sessionCancel, ["sessionId": .string(sessionId)])
    }

    /// Stops one background task (a shell, workflow or monitor). Returns whether the adapter stopped it.
    public func stopAsyncTask(sessionId: String, taskId: String) async throws -> Bool {
        let r = try await connection.request(ACPMethod.asyncTaskStop,
                                             ["sessionId": .string(sessionId), "asyncTaskId": .string(taskId)])
        return r["stopped"]?.boolValue ?? false
    }

    public func setConfigOption(sessionId: String, configId: String, value: JSONValue) async throws -> [SessionConfigOption] {
        var params: JSONValue = ["sessionId": .string(sessionId), "configId": .string(configId), "value": value]
        if case .bool = value { params = params.setting("type", "boolean") }
        let r = try await connection.request(ACPMethod.sessionSetConfigOption, params, timeout: timeouts.setConfigOption)
        return (try? r.decode(SetConfigOptionResponse.self).configOptions) ?? []
    }

    public func setMode(sessionId: String, modeId: String) async throws {
        _ = try await connection.request(ACPMethod.sessionSetMode, ["sessionId": .string(sessionId), "modeId": .string(modeId)])
    }

    public func closeSession(sessionId: String) async {
        _ = try? await connection.request(ACPMethod.sessionClose, ["sessionId": .string(sessionId)])
    }

    public func close() async {
        await connection.close()
    }

    // MARK: ConnectionHandler

    public func handleNotification(method: String, params: JSONValue) async {
        guard let delegate else { return }
        if method == ACPMethod.sessionUpdate {
            if let n = SessionNotification(json: params) { await delegate.sessionUpdate(n) }
        } else {
            await delegate.extNotification(method: method, params: params)
        }
    }

    public func handleRequest(method: String, params: JSONValue) async throws -> JSONValue {
        guard let d = delegate else { throw ACPError(code: ACPError.internalError, message: "client gone") }
        let sid = params["sessionId"]?.stringValue ?? ""
        let tid = params["terminalId"]?.stringValue ?? ""
        switch method {
        case ACPMethod.requestPermission:
            let req: RequestPermissionRequest
            do { req = try params.decode(RequestPermissionRequest.self) } catch {
                throw ACPError(code: ACPError.invalidParams, message: "bad permission request: \(error)")
            }
            return await d.requestPermission(req).json
        case ACPMethod.elicitationCreate:
            return await d.elicit(ElicitationRequest(json: params)).json
        case ACPMethod.fsReadTextFile:
            guard let path = params["path"]?.stringValue else { throw ACPError(code: ACPError.invalidParams, message: "path") }
            let text = try await d.readTextFile(sessionId: sid, path: path, line: params["line"]?.intValue,
                                                limit: params["limit"]?.intValue)
            return ["content": .string(text)]
        case ACPMethod.fsWriteTextFile:
            guard let path = params["path"]?.stringValue, let content = params["content"]?.stringValue else {
                throw ACPError(code: ACPError.invalidParams, message: "path/content")
            }
            try await d.writeTextFile(sessionId: sid, path: path, content: content)
            return [:]
        case ACPMethod.terminalCreate:
            let req = try params.decode(CreateTerminalRequest.self)
            return ["terminalId": .string(try await d.createTerminal(req))]
        case ACPMethod.terminalOutput:
            let o = try await d.terminalOutput(sessionId: sid, terminalId: tid)
            var r: JSONValue = ["output": .string(o.output), "truncated": .bool(o.truncated)]
            if let e = o.exit { r = r.setting("exitStatus", try JSONValue(encoding: e)) }
            return r
        case ACPMethod.terminalWaitForExit:
            return try JSONValue(encoding: try await d.waitForTerminalExit(sessionId: sid, terminalId: tid))
        case ACPMethod.terminalKill:
            try await d.killTerminal(sessionId: sid, terminalId: tid)
            return [:]
        case ACPMethod.terminalRelease:
            try await d.releaseTerminal(sessionId: sid, terminalId: tid)
            return [:]
        default:
            throw ACPError(code: ACPError.methodNotFound, message: "method not found: \(method)")
        }
    }

    public func connectionClosed(error: Error?) async {
        await delegate?.disconnected(error: error)
    }
}
