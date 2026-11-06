import Foundation

public struct TranscriptEntry: Identifiable, Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        case user
        case agent
        case thought
        case tool(String) // toolCallId
        case notice(severity: String)
        case compaction
        /// A summary that replaced the messages after an agent message (see `ConversationSummary`). Display only.
        case summary
        case turnEnd(StopReason)
        case error
    }

    public var id: String
    public var kind: Kind
    public var text: String
    public var messageId: String?
    public var date: Date
    public var turn: Int
    /// On a `.compaction` entry: the `CompactionMark` it shows (nil for a compaction Dashy has no mark for).
    public var compactionId: String?
    /// Images sent with a user message, shown instead of a "📎 name" line.
    public var images: [EntryImage] = []

    public init(id: String = UUID().uuidString, kind: Kind, text: String = "", messageId: String? = nil,
                date: Date = Date(), turn: Int = 0, compactionId: String? = nil, images: [EntryImage] = [])
    {
        self.id = id
        self.kind = kind
        self.text = text
        self.messageId = messageId
        self.date = date
        self.turn = turn
        self.compactionId = compactionId
        self.images = images
    }

    public var toolCallId: String? {
        if case .tool(let id) = kind { return id }
        return nil
    }
}

/// Accumulated state of one tool call across `tool_call` and `tool_call_update`.
public struct ToolCallState: Identifiable, Sendable, Hashable {
    public var id: String
    public var title: String
    public var kind: ToolKind
    public var status: ToolCallStatus
    public var content: [ToolCallContent]
    public var locations: [ToolCallLocation]
    public var rawInput: JSONValue?
    public var rawOutput: JSONValue?
    public var toolName: String?
    public var terminalOutput: String?
    public var exitCode: Int?
    public var startedAt: Date
    public var finishedAt: Date?
    public var turn: Int
    /// Diffs of `content`, computed once per content change (Myers over full texts is not free).
    public private(set) var fileDiffs: [FileDiff] = []
    public private(set) var diffStats: (added: Int, removed: Int) = (0, 0)

    public static func == (a: ToolCallState, b: ToolCallState) -> Bool {
        a.id == b.id && a.title == b.title && a.status == b.status && a.content == b.content
            && a.terminalOutput == b.terminalOutput && a.exitCode == b.exitCode && a.locations == b.locations
    }

    public func hash(into h: inout Hasher) { h.combine(id) }

    public init(id: String, title: String = "", kind: ToolKind = .other, status: ToolCallStatus = .pending, turn: Int = 0) {
        self.id = id
        self.title = title
        self.kind = kind
        self.status = status
        content = []
        locations = []
        startedAt = Date()
        self.turn = turn
    }

    public mutating func merge(_ f: ToolCallFields) {
        if let t = f.title, !t.isEmpty { title = t }
        if let k = f.kind { kind = k }
        if let s = f.status {
            status = s
            if s == .completed || s == .failed { finishedAt = finishedAt ?? Date() }
        }
        if let c = f.content, c != content {
            content = c
            fileDiffs = diffs.map { FileDiff.fromTexts(path: $0.path, old: $0.oldText, new: $0.newText, context: 2) }
            diffStats = fileDiffs.reduce((0, 0)) { ($0.0 + $1.added, $0.1 + $1.removed) }
        }
        if let l = f.locations { locations = l }
        if let r = f.rawInput, !r.isNull { rawInput = r }
        if let r = f.rawOutput, !r.isNull { rawOutput = r }
        if let meta = f._meta {
            if let n = meta["claudeCode"]?["toolName"]?.stringValue { toolName = n }
            if let out = meta["terminal_output"]?["data"]?.stringValue { terminalOutput = out }
            if let delta = meta["terminal_output_delta"]?["data"]?.stringValue {
                terminalOutput = (terminalOutput ?? "") + delta
            }
            if let exit = meta["terminal_exit"], let code = exit["exit_code"]?.intValue { exitCode = code }
        }
    }

    public var diffs: [(path: String, oldText: String?, newText: String)] {
        content.compactMap {
            if case .diff(let p, let o, let n) = $0 { return (p, o, n) }
            return nil
        }
    }

    public var textContent: String {
        content.compactMap {
            if case .content(let b) = $0 { return b.text }
            return nil
        }.joined(separator: "\n")
    }

    public var terminalIds: [String] {
        content.compactMap {
            if case .terminal(let id) = $0 { return id }
            return nil
        }
    }

    /// Shell command for Bash-like tools.
    public var command: String? {
        if let c = rawInput?["command"]?.stringValue { return c }
        return nil
    }

    /// The agent's own one-line summary of a Bash command, when it gave one.
    public var commandDescription: String? {
        guard command != nil, let d = rawInput?["description"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !d.isEmpty else { return nil }
        return d
    }

    /// Short label for a command: its description if present, else the command itself.
    public var commandLabel: String? { commandDescription ?? command }

    public var isRunning: Bool { status == .pending || status == .inProgress }

    /// Paths touched by this tool call (diff paths + locations).
    public var paths: [String] {
        var seen = Set<String>()
        return (diffs.map(\.path) + locations.map(\.path)).filter { seen.insert($0).inserted }
    }
}

/// A file the agent changed this session, aggregated from edit tool calls.
public struct ChangedFile: Identifiable, Sendable, Hashable {
    public var path: String
    public var added: Int
    public var removed: Int
    public var isNew: Bool
    public var id: String { path }
}

/// An image attached to a user message (base64, as sent to the agent). Hashes by id so big payloads stay cheap.
public struct EntryImage: Identifiable, Sendable, Hashable {
    public let id = UUID()
    public let base64: String
    public let mimeType: String
    public init(base64: String, mimeType: String) { self.base64 = base64; self.mimeType = mimeType }
    public static func == (a: EntryImage, b: EntryImage) -> Bool { a.id == b.id }
    public func hash(into h: inout Hasher) { h.combine(id) }
}

extension EntryImage {
    public init?(block: ContentBlock) {
        guard case .image(let data, let mime) = block, !data.isEmpty else { return nil }
        self.init(base64: data, mimeType: mime)
    }
}
