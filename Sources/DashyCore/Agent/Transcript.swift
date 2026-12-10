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
    /// A `!command` the user ran: drawn as an output card. On a `.user` entry the output went to the agent as the
    /// turn; on a `.notice` it is waiting to go with the next message.
    public var shell: ShellRun?

    public init(id: String = UUID().uuidString, kind: Kind, text: String = "", messageId: String? = nil,
                date: Date = Date(), turn: Int = 0, compactionId: String? = nil, images: [EntryImage] = [],
                shell: ShellRun? = nil)
    {
        self.id = id
        self.kind = kind
        self.text = text
        self.messageId = messageId
        self.date = date
        self.turn = turn
        self.compactionId = compactionId
        self.images = images
        self.shell = shell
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
    public var content: [ToolCallContent] {
        didSet { diffCache = DiffCache() }
    }
    public var locations: [ToolCallLocation]
    public var rawInput: JSONValue?
    public var rawOutput: JSONValue?
    public var toolName: String?
    public var terminalOutput: String?
    public var exitCode: Int?
    public var startedAt: Date
    public var finishedAt: Date?
    public var turn: Int
    /// Diffs of `content`, computed on first read after a content change and cached (Myers over full texts
    /// is not free, and a replay or a log preview shouldn't pay for edits nobody looks at).
    public var fileDiffs: [FileDiff] { diffCache.value(for: content).diffs }
    public var diffStats: (added: Int, removed: Int) { diffCache.value(for: content).stats }
    private var diffCache = DiffCache()

    /// Live terminal output is kept to about this many characters: past it the oldest half is dropped.
    public static let terminalOutputLimit = 200_000

    public static func == (a: ToolCallState, b: ToolCallState) -> Bool {
        a.id == b.id && a.title == b.title && a.status == b.status && a.content == b.content
            && a.terminalOutput == b.terminalOutput && a.exitCode == b.exitCode && a.locations == b.locations
            && (a.toolName == b.toolName && a.rawInput == b.rawInput || !a.isInlineWidgetCall && !b.isInlineWidgetCall)
    }

    /// A `widget_show` call is drawn from its input, so a change to the input has to redraw it.
    private var isInlineWidgetCall: Bool { toolName?.hasSuffix("dashy__widget_show") == true }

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

    /// `normalizer` supplies what Claude's adapter sends in `_meta` when another provider doesn't (see ToolNormalizer).
    public mutating func merge(_ f: ToolCallFields, normalizer: ToolNormalizer = .claude) {
        if let t = f.title, !t.isEmpty { title = t }
        if let k = f.kind { kind = k }
        if let s = f.status {
            status = s
            if s == .completed || s == .failed { finishedAt = finishedAt ?? Date() }
        }
        if let c = f.content, c != content { content = c }
        if let l = f.locations { locations = l }
        if let r = f.rawInput, !r.isNull { rawInput = r }
        if let r = f.rawOutput, !r.isNull { rawOutput = r }
        if f.content != nil || f.rawInput != nil { dropDuplicatedEditText() }
        if let meta = f._meta {
            if let n = meta["claudeCode"]?["toolName"]?.stringValue { toolName = n }
            if let out = meta["terminal_output"]?["data"]?.stringValue { terminalOutput = out; capTerminalOutput() }
            if let delta = meta["terminal_output_delta"]?["data"]?.stringValue {
                // Appended in place: `handle()` merges into the stored value, so this doesn't copy the whole output.
                if terminalOutput == nil { terminalOutput = delta } else { terminalOutput!.append(delta) }
                capTerminalOutput()
            }
            if let exit = meta["terminal_exit"], let code = exit["exit_code"]?.intValue { exitCode = code }
        }
        normalizer.apply(to: &self, f)
    }

    mutating func setTerminalOutput(_ text: String) {
        terminalOutput = text
        capTerminalOutput()
    }

    static let trimmedOutputMark = "[… earlier output dropped]\n"

    /// Keep live output bounded: once it passes `terminalOutputLimit`, keep the newest half (from a line
    /// start where there is one). Dropping half at a time keeps the copy rare, and the output shrinking
    /// tells the terminal drawer to redraw from the start.
    private mutating func capTerminalOutput() {
        guard let out = terminalOutput, out.utf8.count > Self.terminalOutputLimit else { return }
        var tail = out.suffix(Self.terminalOutputLimit / 2)
        if let nl = tail.firstIndex(of: "\n") { tail = tail[tail.index(after: nl)...] }
        terminalOutput = Self.trimmedOutputMark + tail
    }

    /// The edit tools send their text twice: in `rawInput` (`old_string`, `new_string`, `content`) and in the
    /// diff content. Once the diff has it, the copy in `rawInput` is replaced by a short note.
    private mutating func dropDuplicatedEditText() {
        guard kind == .edit, case .object(var o)? = rawInput else { return }
        var texts: [String] = []
        for c in content {
            if case .diff(_, let old, let new) = c {
                texts.append(new)
                if let old { texts.append(old) }
            }
        }
        guard !texts.isEmpty else { return }
        var changed = false
        for key in ["old_string", "new_string", "content", "oldString", "newString"] {
            guard let s = o[key]?.stringValue else { continue }
            let n = s.utf8.count
            guard n > 200, texts.contains(where: { $0.utf8.count == n && $0 == s }) else { continue }
            let lines = s.reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
            o[key] = .string("(\(lines) line\(lines == 1 ? "" : "s"), shown in the diff)")
            changed = true
        }
        if changed { rawInput = .object(o) }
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

/// The lazily computed diffs of a tool call's content. A class so the cache survives copies of the struct;
/// a content change replaces it.
final class DiffCache: @unchecked Sendable {
    private let lock = NSLock()
    private var cached: (diffs: [FileDiff], stats: (added: Int, removed: Int))?
    /// How many times the diffs were computed (tests).
    private(set) var computed = 0

    func value(for content: [ToolCallContent]) -> (diffs: [FileDiff], stats: (added: Int, removed: Int)) {
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }
        let diffs: [FileDiff] = content.compactMap {
            guard case .diff(let p, let o, let n) = $0 else { return nil }
            return FileDiff.fromTexts(path: p, old: o, new: n, context: 2)
        }
        let v = (diffs, diffs.reduce((0, 0)) { ($0.0 + $1.added, $0.1 + $1.removed) })
        cached = v
        computed += 1
        return v
    }
}

extension ToolCallState {
    /// The diffs were computed (tests).
    var diffsComputed: Int { diffCache.computed }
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
