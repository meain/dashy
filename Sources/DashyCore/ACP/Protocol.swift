import Foundation

// ACP v1 types used by dashy. Field names mirror the schema in
// @agentclientprotocol/sdk (dist/v1/schema/types.gen.d.ts). Anything we don't model
// stays available through `JSONValue` (`_meta`, `rawInput`, unknown updates).

public enum ACPMethod {
    public static let initialize = "initialize"
    public static let authenticate = "authenticate"
    public static let sessionNew = "session/new"
    public static let sessionLoad = "session/load"
    public static let sessionResume = "session/resume"
    public static let sessionFork = "session/fork"
    /// claude-agent-acp extension: names a session so no generated title replaces it.
    public static let sessionRename = "_session/rename"
    public static let sessionList = "session/list"
    public static let sessionClose = "session/close"
    public static let sessionPrompt = "session/prompt"
    public static let sessionCancel = "session/cancel"
    /// claude-agent-acp extension: stops one background task without cancelling the turn.
    public static let asyncTaskStop = "_session/async_task/stop"
    public static let sessionSetMode = "session/set_mode"
    public static let sessionSetConfigOption = "session/set_config_option"
    public static let sessionUpdate = "session/update"
    public static let requestPermission = "session/request_permission"
    public static let fsReadTextFile = "fs/read_text_file"
    public static let fsWriteTextFile = "fs/write_text_file"
    public static let terminalCreate = "terminal/create"
    public static let terminalOutput = "terminal/output"
    public static let terminalRelease = "terminal/release"
    public static let terminalWaitForExit = "terminal/wait_for_exit"
    public static let terminalKill = "terminal/kill"
    public static let elicitationCreate = "elicitation/create"
    public static let elicitationComplete = "elicitation/complete"
}

// MARK: - Initialize

public struct Implementation: Codable, Sendable, Hashable {
    public var name: String
    public var title: String?
    public var version: String
    public init(name: String, title: String? = nil, version: String) {
        self.name = name
        self.title = title
        self.version = version
    }
}

public struct InitializeRequest: Codable, Sendable {
    public var protocolVersion: Int
    public var clientCapabilities: JSONValue
    public var clientInfo: Implementation?
}

public struct InitializeResponse: Codable, Sendable {
    public var protocolVersion: Int
    public var agentCapabilities: JSONValue?
    public var authMethods: [AuthMethod]?
    public var agentInfo: Implementation?
    public var _meta: JSONValue?

    public var supportsResume: Bool { agentCapabilities?["sessionCapabilities"]?["resume"] != nil }
    public var supportsList: Bool { agentCapabilities?["sessionCapabilities"]?["list"] != nil }
    public var supportsLoad: Bool { agentCapabilities?["loadSession"]?.boolValue ?? false }
    public var supportsFork: Bool { agentCapabilities?["sessionCapabilities"]?["fork"] != nil }
    public var supportsClose: Bool { agentCapabilities?["sessionCapabilities"]?["close"] != nil }
    public var supportsImages: Bool { agentCapabilities?["promptCapabilities"]?["image"]?.boolValue ?? false }
}

public struct AuthMethod: Codable, Sendable, Hashable {
    public var id: String
    public var name: String
    public var description: String?
    public var type: String?
    public var args: [String]?
}

// MARK: - Sessions

public struct EnvVariable: Codable, Sendable, Hashable {
    public var name: String
    public var value: String
    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

public struct NewSessionRequest: Codable, Sendable {
    public var cwd: String
    public var additionalDirectories: [String]?
    public var mcpServers: [JSONValue]
    public var _meta: JSONValue?
}

public struct SessionModeState: Codable, Sendable, Hashable {
    public var currentModeId: String
    public var availableModes: [SessionMode]
}

public struct SessionMode: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var description: String?
}

/// A session config option (mode, model, effort, …). Select options may be flat or grouped.
public struct SessionConfigOption: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var description: String?
    public var category: String?
    public var type: String
    public var currentValue: JSONValue
    public var options: [SelectOption]

    public struct SelectOption: Sendable, Hashable, Identifiable {
        public var value: String
        public var name: String
        public var description: String?
        public var group: String?
        public var id: String { value }
    }

    enum CodingKeys: String, CodingKey { case id, name, description, category, type, currentValue, options }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        category = try c.decodeIfPresent(String.self, forKey: .category)
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? "select"
        currentValue = try c.decodeIfPresent(JSONValue.self, forKey: .currentValue) ?? .null
        options = Self.flatten(try c.decodeIfPresent([JSONValue].self, forKey: .options) ?? [])
    }

    /// Straight from parsed JSON. Nil without an `id` and a `name`.
    init?(json v: JSONValue) {
        guard let i = v["id"]?.stringValue, let n = v["name"]?.stringValue else { return nil }
        id = i
        name = n
        description = v["description"]?.stringValue
        category = v["category"]?.stringValue
        type = v["type"]?.stringValue ?? "select"
        currentValue = v["currentValue"] ?? .null
        options = Self.flatten(v["options"]?.arrayValue ?? [])
    }

    /// Like the Codable decode, one option that can't be read makes the whole list unreadable.
    static func list(json v: JSONValue?) -> [SessionConfigOption] {
        guard let a = v?.arrayValue else { return [] }
        let out = a.compactMap(SessionConfigOption.init(json:))
        return out.count == a.count ? out : []
    }

    private static func flatten(_ raws: [JSONValue]) -> [SelectOption] {
        var flat: [SelectOption] = []
        for raw in raws {
            if let groupOptions = raw["options"]?.arrayValue {
                let g = raw["name"]?.stringValue
                for o in groupOptions {
                    if let v = o["value"]?.stringValue {
                        flat.append(.init(value: v, name: o["name"]?.stringValue ?? v,
                                          description: o["description"]?.stringValue, group: g))
                    }
                }
            } else if let v = raw["value"]?.stringValue {
                flat.append(.init(value: v, name: raw["name"]?.stringValue ?? v,
                                  description: raw["description"]?.stringValue, group: nil))
            }
        }
        return flat
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encodeIfPresent(category, forKey: .category)
        try c.encode(type, forKey: .type)
        try c.encode(currentValue, forKey: .currentValue)
        let opts: [JSONValue] = options.map {
            var o: [String: JSONValue] = ["value": .string($0.value), "name": .string($0.name)]
            if let d = $0.description { o["description"] = .string(d) }
            return .object(o)
        }
        try c.encode(opts, forKey: .options)
    }

    public var currentString: String? { currentValue.stringValue }
    public var currentOptionName: String? {
        guard let v = currentString else { return nil }
        return options.first { $0.value == v }?.name ?? v
    }
}

public struct NewSessionResponse: Codable, Sendable {
    public var sessionId: String
    public var modes: SessionModeState?
    public var configOptions: [SessionConfigOption]?
    public var _meta: JSONValue?
}

/// `session/fork`: copies the session's log up to (and including) `messageId` into a new session.
public struct ForkSessionResponse: Codable, Sendable {
    public var sessionId: String
    public var modes: SessionModeState?
    public var configOptions: [SessionConfigOption]?
}

public struct ResumeSessionRequest: Codable, Sendable {
    public var sessionId: String
    public var cwd: String
    public var additionalDirectories: [String]?
    public var mcpServers: [JSONValue]?
    public var _meta: JSONValue?
}

public struct LoadSessionRequest: Codable, Sendable {
    public var sessionId: String
    public var cwd: String
    public var mcpServers: [JSONValue]
    public var _meta: JSONValue?
}

/// Shared shape of session/load and session/resume results.
public struct SessionStateResponse: Codable, Sendable {
    public var modes: SessionModeState?
    public var configOptions: [SessionConfigOption]?
    public var _meta: JSONValue?
}

public struct ListSessionsRequest: Codable, Sendable {
    public var cwd: String?
    public var cursor: String?
}

public struct SessionInfo: Codable, Sendable, Hashable, Identifiable {
    public var sessionId: String
    public var cwd: String
    public var title: String?
    public var updatedAt: String?
    public var id: String { sessionId }

    public var updatedDate: Date? {
        guard let updatedAt else { return nil }
        return ISO8601DateFormatter.acp.date(from: updatedAt) ?? ISO8601DateFormatter().date(from: updatedAt)
    }
}

extension ISO8601DateFormatter {
    nonisolated(unsafe) static let acp: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}

public struct ListSessionsResponse: Codable, Sendable {
    public var sessions: [SessionInfo]
    public var nextCursor: String?
}

public struct SetConfigOptionResponse: Codable, Sendable {
    public var configOptions: [SessionConfigOption]
}

// MARK: - Prompt

public enum StopReason: String, Codable, Sendable {
    case endTurn = "end_turn"
    case maxTokens = "max_tokens"
    case maxTurnRequests = "max_turn_requests"
    case refusal
    case cancelled
}

public struct PromptResponse: Codable, Sendable {
    public var stopReason: StopReason
}

// MARK: - Content

public enum ContentBlock: Sendable, Hashable {
    case text(String)
    case image(data: String, mimeType: String)
    case resourceLink(uri: String, name: String)
    case resource(uri: String, text: String?)
    case other(JSONValue)

    public var text: String? {
        switch self {
        case .text(let t): return t
        case .resource(_, let t): return t
        default: return nil
        }
    }
}

extension ContentBlock: Codable {
    public init(from decoder: Decoder) throws {
        self.init(json: try JSONValue(from: decoder))
    }

    /// Straight from parsed JSON (the hot path for `session/update`), without a Codable round trip.
    public init(json v: JSONValue) {
        switch v["type"]?.stringValue {
        case "text":
            self = .text(v["text"]?.stringValue ?? "")
        case "image":
            self = .image(data: v["data"]?.stringValue ?? "", mimeType: v["mimeType"]?.stringValue ?? "image/png")
        case "resource_link":
            self = .resourceLink(uri: v["uri"]?.stringValue ?? "", name: v["name"]?.stringValue ?? "")
        case "resource":
            self = .resource(uri: v["resource"]?["uri"]?.stringValue ?? "", text: v["resource"]?["text"]?.stringValue)
        default:
            self = .other(v)
        }
    }

    public func encode(to encoder: Encoder) throws {
        let v: JSONValue
        switch self {
        case .text(let t): v = ["type": "text", "text": .string(t)]
        case .image(let d, let m): v = ["type": "image", "data": .string(d), "mimeType": .string(m)]
        case .resourceLink(let u, let n): v = ["type": "resource_link", "uri": .string(u), "name": .string(n)]
        case .resource(let u, let t):
            v = ["type": "resource", "resource": ["uri": .string(u), "text": .string(t ?? ""), "mimeType": "text/plain"]]
        case .other(let o): v = o
        }
        try v.encode(to: encoder)
    }
}

// MARK: - Tool calls

public enum ToolKind: String, Codable, Sendable {
    case read, edit, delete, move, search, execute, think, fetch
    case switchMode = "switch_mode"
    case other
}

public enum ToolCallStatus: String, Codable, Sendable {
    case pending
    case inProgress = "in_progress"
    case completed
    case failed
}

public enum ToolCallContent: Sendable, Hashable {
    case content(ContentBlock)
    case diff(path: String, oldText: String?, newText: String)
    case terminal(id: String)
    case other(JSONValue)
}

extension ToolCallContent: Codable {
    public init(from decoder: Decoder) throws {
        self.init(json: try JSONValue(from: decoder))
    }

    public init(json v: JSONValue) {
        switch v["type"]?.stringValue {
        case "content":
            self = .content(v["content"].map(ContentBlock.init(json:)) ?? .text(""))
        case "diff":
            self = .diff(path: v["path"]?.stringValue ?? "", oldText: v["oldText"]?.stringValue,
                         newText: v["newText"]?.stringValue ?? "")
        case "terminal":
            self = .terminal(id: v["terminalId"]?.stringValue ?? "")
        default:
            self = .other(v)
        }
    }

    public func encode(to encoder: Encoder) throws {
        let v: JSONValue
        switch self {
        case .content(let b): v = ["type": "content", "content": try JSONValue(encoding: b)]
        case .diff(let p, let o, let n):
            v = ["type": "diff", "path": .string(p), "oldText": o.map { .string($0) } ?? .null, "newText": .string(n)]
        case .terminal(let id): v = ["type": "terminal", "terminalId": .string(id)]
        case .other(let o): v = o
        }
        try v.encode(to: encoder)
    }
}

public struct ToolCallLocation: Codable, Sendable, Hashable {
    public var path: String
    public var line: Int?
    public init(path: String, line: Int? = nil) {
        self.path = path
        self.line = line
    }
}

/// Used for both `tool_call` (all fields) and `tool_call_update` (only changed fields).
public struct ToolCallFields: Codable, Sendable, Hashable {
    public var toolCallId: String
    public var title: String?
    public var name: String?
    public var kind: ToolKind?
    public var status: ToolCallStatus?
    public var content: [ToolCallContent]?
    public var locations: [ToolCallLocation]?
    public var rawInput: JSONValue?
    public var rawOutput: JSONValue?
    public var _meta: JSONValue?

    public init(toolCallId: String, title: String? = nil, kind: ToolKind? = nil, status: ToolCallStatus? = nil,
                content: [ToolCallContent]? = nil, locations: [ToolCallLocation]? = nil, rawInput: JSONValue? = nil)
    {
        self.toolCallId = toolCallId
        self.title = title
        self.kind = kind
        self.status = status
        self.content = content
        self.locations = locations
        self.rawInput = rawInput
    }

    enum CodingKeys: String, CodingKey {
        case toolCallId, title, name, kind, status, content, locations, rawInput, rawOutput, _meta
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        toolCallId = try c.decode(String.self, forKey: .toolCallId)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        // Unknown kinds/statuses shouldn't drop the whole update.
        kind = (try? c.decodeIfPresent(String.self, forKey: .kind)).flatMap { $0.flatMap(ToolKind.init(rawValue:)) }
        status = (try? c.decodeIfPresent(String.self, forKey: .status)).flatMap {
            $0.flatMap(ToolCallStatus.init(rawValue:))
        }
        content = try c.decodeIfPresent([ToolCallContent].self, forKey: .content)
        locations = try? c.decodeIfPresent([ToolCallLocation].self, forKey: .locations)
        rawInput = try c.decodeIfPresent(JSONValue.self, forKey: .rawInput)
        rawOutput = try c.decodeIfPresent(JSONValue.self, forKey: .rawOutput)
        _meta = try c.decodeIfPresent(JSONValue.self, forKey: ._meta)
    }

    /// Straight from parsed JSON. Nil without a `toolCallId`; fields of the wrong type are left out.
    public init?(json v: JSONValue) {
        guard let id = v["toolCallId"]?.stringValue else { return nil }
        func present(_ key: String) -> JSONValue? {
            guard let x = v[key], !x.isNull else { return nil }
            return x
        }
        toolCallId = id
        title = v["title"]?.stringValue
        name = v["name"]?.stringValue
        kind = v["kind"]?.stringValue.flatMap(ToolKind.init(rawValue:))
        status = v["status"]?.stringValue.flatMap(ToolCallStatus.init(rawValue:))
        content = v["content"]?.arrayValue?.map(ToolCallContent.init(json:))
        locations = v["locations"]?.arrayValue.flatMap { list in
            var out: [ToolCallLocation] = []
            for l in list {
                guard let p = l["path"]?.stringValue else { return nil }
                out.append(ToolCallLocation(path: p, line: l["line"]?.intValue))
            }
            return out
        }
        rawInput = present("rawInput")
        rawOutput = present("rawOutput")
        _meta = present("_meta")
    }
}

// MARK: - Plan, commands, usage

public struct PlanEntry: Codable, Sendable, Hashable {
    public enum Status: String, Codable, Sendable { case pending, inProgress = "in_progress", completed }
    public var content: String
    public var priority: String?
    public var status: Status

    init?(json v: JSONValue) {
        guard let c = v["content"]?.stringValue, let s = v["status"]?.stringValue.flatMap(Status.init(rawValue:)) else { return nil }
        content = c
        priority = v["priority"]?.stringValue
        status = s
    }

    /// A plan list; like the Codable decode, one bad entry makes the whole list unreadable.
    static func list(json v: JSONValue?) -> [PlanEntry] {
        guard let a = v?.arrayValue else { return [] }
        let out = a.compactMap(PlanEntry.init(json:))
        return out.count == a.count ? out : []
    }
}

public struct AvailableCommand: Codable, Sendable, Hashable {
    public var name: String
    public var description: String
    public init(name: String, description: String) {
        self.name = name
        self.description = description
    }

    static func list(json v: JSONValue?) -> [AvailableCommand] {
        guard let a = v?.arrayValue else { return [] }
        var out: [AvailableCommand] = []
        out.reserveCapacity(a.count)
        for c in a {
            guard let n = c["name"]?.stringValue, let d = c["description"]?.stringValue else { return [] }
            out.append(AvailableCommand(name: n, description: d))
        }
        return out
    }
}

public struct Cost: Codable, Sendable, Hashable {
    public var amount: Double
    public var currency: String
}

public struct UsageInfo: Codable, Sendable, Hashable {
    public var used: Int
    public var size: Int
    public var cost: Cost?
    public var fraction: Double { size > 0 ? Double(used) / Double(size) : 0 }

    public init(used: Int, size: Int, cost: Cost? = nil) {
        self.used = used
        self.size = size
        self.cost = cost
    }

    /// Nil without `used` and `size`, or with a `cost` that can't be read (as the Codable decode).
    init?(json v: JSONValue) {
        guard let u = v["used"]?.intValue, let s = v["size"]?.intValue else { return nil }
        used = u
        size = s
        if let c = v["cost"], !c.isNull {
            guard let a = c["amount"]?.doubleValue, let cur = c["currency"]?.stringValue else { return nil }
            cost = Cost(amount: a, currency: cur)
        }
    }
}

// MARK: - session/update

public enum SessionUpdate: Sendable {
    case userMessageChunk(ContentBlock, messageId: String?)
    case agentMessageChunk(ContentBlock, messageId: String?)
    case agentThoughtChunk(ContentBlock, messageId: String?)
    case toolCall(ToolCallFields)
    case toolCallUpdate(ToolCallFields)
    case plan([PlanEntry])
    case availableCommands([AvailableCommand])
    case currentMode(String)
    case configOptions([SessionConfigOption])
    case sessionInfo(title: String?, updatedAt: String?)
    case usage(UsageInfo)
    case notice(severity: String, title: String, description: String?)
    /// `summary` and the token counts arrive on the `completed` frames, which the adapter may send twice
    /// (one with the summary, one with the counts).
    case compaction(id: String, status: String, error: String?, summary: String?, preTokens: Int?, postTokens: Int?)
    case compactionSummaryChunk(id: String, ContentBlock)
    case subagentSpawned(sessionId: String, name: String?, task: String?)
    case subagentState(sessionId: String, state: String)
    case subagentUpdate(sessionId: String, title: String?, description: String?, state: String?, stopReason: String?)
    /// Background shells, workflows and monitors, reported when we advertise the `asyncTasks` capability.
    case asyncTaskSpawned(id: String, name: String?, taskType: String?, description: String?, canStop: Bool, toolCallId: String?, outputFilePath: String?)
    case asyncTaskProgress(id: String, name: String?, description: String?, outputFilePath: String?)
    case asyncTaskState(id: String, state: String, summary: String?, outputFilePath: String?)
    case unknown(kind: String, JSONValue)

    public init(json v: JSONValue) {
        let kind = v["sessionUpdate"]?.stringValue ?? ""
        // Typed values are built straight from the parsed JSON: no encode-and-decode round trip per update.
        func block() -> ContentBlock { v["content"].map(ContentBlock.init(json:)) ?? .text("") }
        let messageId = v["messageId"]?.stringValue
        switch kind {
        case "user_message_chunk": self = .userMessageChunk(block(), messageId: messageId)
        case "agent_message_chunk": self = .agentMessageChunk(block(), messageId: messageId)
        case "agent_thought_chunk": self = .agentThoughtChunk(block(), messageId: messageId)
        case "tool_call":
            if let f = ToolCallFields(json: v) { self = .toolCall(f) } else { self = .unknown(kind: kind, v) }
        case "tool_call_update":
            if let f = ToolCallFields(json: v) { self = .toolCallUpdate(f) } else { self = .unknown(kind: kind, v) }
        case "plan":
            self = .plan(PlanEntry.list(json: v["entries"]))
        case "available_commands_update":
            self = .availableCommands(AvailableCommand.list(json: v["availableCommands"]))
        case "current_mode_update":
            self = .currentMode(v["currentModeId"]?.stringValue ?? "")
        case "config_option_update":
            self = .configOptions(SessionConfigOption.list(json: v["configOptions"]))
        case "session_info_update":
            self = .sessionInfo(title: v["title"]?.stringValue, updatedAt: v["updatedAt"]?.stringValue)
        case "usage_update":
            if let u = UsageInfo(json: v) { self = .usage(u) } else { self = .unknown(kind: kind, v) }
        case "notice":
            self = .notice(severity: v["severity"]?.stringValue ?? "info", title: v["title"]?.stringValue ?? "",
                           description: v["description"]?.stringValue)
        case "compaction_update":
            let meta = v["_meta"]?["jetbrains"]?["air"]?["contextCompaction"]
            self = .compaction(id: v["compactionId"]?.stringValue ?? "", status: v["status"]?.stringValue ?? "",
                               error: v["error"]?.stringValue, summary: CompactionText.summaryText(v["summary"]),
                               preTokens: meta?["preTokens"]?.intValue, postTokens: meta?["postTokens"]?.intValue)
        case "compaction_summary_chunk":
            self = .compactionSummaryChunk(id: v["compactionId"]?.stringValue ?? "", block())
        case "subagent_update":
            // claude-agent-acp: {sessionId: <child>, title, description, state: {state, stopReason?}}
            self = .subagentUpdate(sessionId: v["sessionId"]?.stringValue ?? "", title: v["title"]?.stringValue,
                                   description: v["description"]?.stringValue,
                                   state: v["state"]?["state"]?.stringValue ?? v["state"]?.stringValue,
                                   stopReason: v["state"]?["stopReason"]?.stringValue)
        case "subagent_spawned":
            self = .subagentSpawned(sessionId: v["subagentSessionId"]?.stringValue ?? "",
                                    name: v["name"]?.stringValue, task: v["task"]?.stringValue)
        case "subagent_state_update":
            self = .subagentState(sessionId: v["subagentSessionId"]?.stringValue ?? "",
                                  state: v["state"]?.stringValue ?? "")
        case "async_task_spawned":
            self = .asyncTaskSpawned(id: v["asyncTaskId"]?.stringValue ?? "", name: v["name"]?.stringValue,
                                     taskType: v["taskType"]?.stringValue, description: v["description"]?.stringValue,
                                     canStop: v["canStop"]?.boolValue ?? false, toolCallId: v["toolCallId"]?.stringValue,
                                     outputFilePath: v["outputFilePath"]?.stringValue)
        case "async_task_progress":
            self = .asyncTaskProgress(id: v["asyncTaskId"]?.stringValue ?? "", name: v["name"]?.stringValue,
                                      description: v["description"]?.stringValue, outputFilePath: v["outputFilePath"]?.stringValue)
        case "async_task_state_update":
            self = .asyncTaskState(id: v["asyncTaskId"]?.stringValue ?? "", state: v["state"]?.stringValue ?? "",
                                   summary: v["summary"]?.stringValue, outputFilePath: v["outputFilePath"]?.stringValue)
        default:
            self = .unknown(kind: kind, v)
        }
    }
}

public struct SessionNotification: Sendable {
    public var sessionId: String
    public var update: SessionUpdate

    public init(sessionId: String, update: SessionUpdate) {
        self.sessionId = sessionId
        self.update = update
    }

    public init?(json: JSONValue) {
        guard let sid = json["sessionId"]?.stringValue, let u = json["update"] else { return nil }
        sessionId = sid
        update = SessionUpdate(json: u)
    }
}

// MARK: - Permission

public struct PermissionOption: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case allowOnce = "allow_once"
        case allowAlways = "allow_always"
        case rejectOnce = "reject_once"
        case rejectAlways = "reject_always"
    }

    public var optionId: String
    public var name: String
    public var kind: Kind
    public var id: String { optionId }

    public var isAllow: Bool { kind == .allowOnce || kind == .allowAlways }

    public init(optionId: String, name: String, kind: Kind) {
        self.optionId = optionId
        self.name = name
        self.kind = kind
    }

    enum CodingKeys: String, CodingKey { case optionId, name, kind }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        optionId = try c.decode(String.self, forKey: .optionId)
        name = try c.decode(String.self, forKey: .name)
        // An unknown or missing kind must not read as a way to allow something.
        kind = Kind(rawValue: (try? c.decode(String.self, forKey: .kind)) ?? "") ?? .rejectOnce
    }
}

public struct RequestPermissionRequest: Codable, Sendable {
    public var sessionId: String
    public var toolCall: ToolCallFields
    public var options: [PermissionOption]
    public init(sessionId: String, toolCall: ToolCallFields, options: [PermissionOption]) {
        self.sessionId = sessionId
        self.toolCall = toolCall
        self.options = options
    }
}

public enum PermissionOutcome: Sendable, Hashable {
    case selected(String)
    case cancelled

    public var json: JSONValue {
        switch self {
        case .selected(let id): return ["outcome": ["outcome": "selected", "optionId": .string(id)]]
        case .cancelled: return ["outcome": ["outcome": "cancelled"]]
        }
    }
}

// MARK: - Elicitation

public struct ElicitationRequest: Sendable {
    public var mode: String
    public var message: String
    public var sessionId: String?
    public var toolCallId: String?
    public var requestedSchema: JSONValue?
    public var url: String?
    public var raw: JSONValue

    public init(json v: JSONValue) {
        mode = v["mode"]?.stringValue ?? "form"
        message = v["message"]?.stringValue ?? ""
        sessionId = v["sessionId"]?.stringValue
        toolCallId = v["toolCallId"]?.stringValue
        requestedSchema = v["requestedSchema"]
        url = v["url"]?.stringValue
        raw = v
    }
}

public enum ElicitationResponse: Sendable, Hashable {
    case accept([String: JSONValue])
    case decline
    case cancel

    public var json: JSONValue {
        switch self {
        case .accept(let content): return ["action": "accept", "content": .object(content)]
        case .decline: return ["action": "decline"]
        case .cancel: return ["action": "cancel"]
        }
    }
}

// MARK: - Terminals

public struct CreateTerminalRequest: Codable, Sendable {
    public var sessionId: String
    public var command: String
    public var args: [String]?
    public var env: [EnvVariable]?
    public var cwd: String?
    public var outputByteLimit: Int?
}

public struct TerminalExitStatus: Codable, Sendable, Hashable {
    public var exitCode: Int?
    public var signal: String?
}
