import Foundation

/// What the context window holds, by kind of thing. The total is the adapter's own number; the split is an
/// estimate from the size of the text in the transcript, so every figure but the total is shown with "≈".
public struct ContextBreakdown: Sendable, Equatable {
    public enum Kind: String, Sendable, CaseIterable {
        /// Whatever the transcript doesn't account for: the system prompt, tool definitions, memory files,
        /// thinking, a compaction's summary.
        case rest
        case files, commands, edits, subagents, lookups, chat

        public var title: String {
            switch self {
            case .rest: return "System prompt, tools and the rest"
            case .files: return "Files read"
            case .commands: return "Command output"
            case .edits: return "Edits"
            case .subagents: return "Subagent reports"
            case .lookups: return "Searches and other tools"
            case .chat: return "Chat"
            }
        }
    }

    /// Items of one kind that share a label: one file read several times, one command run several times.
    public struct Group: Sendable, Equatable {
        public var label: String
        public var tokens: Int
        public var count: Int
        /// The first of them in the transcript, for scrolling to it.
        public var entryId: String
    }

    public struct Row: Sendable, Equatable, Identifiable {
        public var kind: Kind
        public var tokens: Int
        public var count: Int
        /// The largest group, when the row has items (not for `.rest` and `.chat`).
        public var top: Group?
        public var id: String { kind.rawValue }
    }

    /// Where a summary would free the most: the agent message before the largest group first shows up.
    public struct Suggestion: Sendable, Equatable {
        public var entryId: String
        public var label: String
    }

    public var used: Int
    public var size: Int
    /// Rows that hold something, in `Kind` order. Their tokens add up to `used`.
    public var rows: [Row]
    public var suggestion: Suggestion?

    /// Characters to a token, roughly, for code and logs.
    static let charsPerToken = 3.5
    /// Claude Code saves a command's output to a file once it is longer than this many characters, and the model
    /// sees only a preview of about `commandOutputPreview` characters (seen live with a 34 KB output).
    static let commandOutputLimit = 30000
    static let commandOutputPreview = 2000
    /// A group has to hold this share of the window before summarizing around it is suggested.
    static let suggestionShare = 0.08

    /// `subagentReplies` maps a subagent's tool row to its final reply, for rows the adapter gave no content.
    /// `fileChars` sizes a Read whose text the adapter didn't send (it never does), from the file on disk.
    public static func make(entries: [TranscriptEntry], tools: [String: ToolCallState], used: Int, size: Int,
                            subagentReplies: [String: String] = [:],
                            fileChars: (ToolCallState) -> Int? = { _ in nil }) -> ContextBreakdown
    {
        // Everything before the last compaction is gone from the window; its summary lands in `.rest`.
        let start = entries.lastIndex { $0.kind == .compaction }.map { $0 + 1 } ?? 0
        var chars: [Kind: Int] = [:]
        var counts: [Kind: Int] = [:]
        var groups: [Kind: [String: Group]] = [:]
        var firstIndex: [String: Int] = [:] // entry id → index, for the groups' first entries

        for i in start..<entries.count {
            let e = entries[i]
            switch e.kind {
            case .user, .agent, .summary:
                chars[.chat, default: 0] += e.text.utf8.count
            case .tool(let id):
                guard let t = tools[id], let (kind, label, n) = measure(t, reply: subagentReplies[id], fileChars: fileChars), n > 0 else { continue }
                chars[kind, default: 0] += n
                counts[kind, default: 0] += 1
                var g = groups[kind]?[label] ?? Group(label: label, tokens: 0, count: 0, entryId: e.id)
                g.tokens += n // characters until the scaling below
                g.count += 1
                groups[kind, default: [:]][label] = g
                if firstIndex[g.entryId] == nil { firstIndex[g.entryId] = i }
            default:
                break
            }
        }

        // Characters to tokens, then fitted to the real total: what is left over is `.rest`, and an estimate that
        // overshoots is scaled down to the total.
        let estimated = chars.values.reduce(0) { $0 + Double($1) / charsPerToken }
        let scale = estimated > Double(used) && estimated > 0 ? Double(used) / estimated : 1
        func tokens(_ c: Int) -> Int { Int((Double(c) / charsPerToken * scale).rounded()) }

        var rows: [Row] = []
        var best: (group: Group, tokens: Int)?
        for kind in Kind.allCases where kind != .rest {
            guard let c = chars[kind], tokens(c) > 0 else { continue }
            var top = groups[kind]?.values.max { ($0.tokens, $1.label) < ($1.tokens, $0.label) }
            if let c = top?.tokens { top?.tokens = tokens(c) }
            rows.append(Row(kind: kind, tokens: tokens(c), count: counts[kind] ?? 0, top: top))
            if let top, top.tokens > (best?.tokens ?? 0) { best = (top, top.tokens) }
        }
        let rest = used - rows.reduce(0) { $0 + $1.tokens }
        if rest > 0 {
            rows.insert(Row(kind: .rest, tokens: rest, count: 0, top: nil), at: 0)
        } else if rest < 0, let i = rows.indices.max(by: { rows[$0].tokens < rows[$1].tokens }) {
            rows[i].tokens += rest // rounding
        }

        var suggestion: Suggestion?
        if let best, Double(best.tokens) >= Double(size) * suggestionShare, let at = firstIndex[best.group.entryId],
           let anchor = entries[start..<at].last(where: { $0.kind == .agent && $0.messageId != nil })
        {
            suggestion = Suggestion(entryId: anchor.id, label: best.group.label)
        }
        return ContextBreakdown(used: used, size: size, rows: rows, suggestion: suggestion)
    }

    /// The kind, group label and size in characters of what a tool call put in the window.
    static func measure(_ t: ToolCallState, reply: String?, fileChars: (ToolCallState) -> Int? = { _ in nil }) -> (Kind, String, Int)? {
        if t.toolName == "Agent" || t.toolName == "Task" {
            let text = t.textContent
            let n = (text.isEmpty ? reply ?? "" : text).utf8.count + (t.rawInput?["prompt"]?.stringValue?.utf8.count ?? 0)
            return (.subagents, oneLine(t.title), n)
        }
        switch t.kind {
        case .read:
            let sent = t.textContent.utf8.count
            return (.files, t.paths.first.map(fileName) ?? oneLine(t.title), sent > 0 ? sent : fileChars(t) ?? 0)
        case .execute:
            let output = t.terminalOutput ?? t.textContent
            let command = t.command ?? t.title
            let seen = output.utf8.count > commandOutputLimit ? commandOutputPreview : output.utf8.count
            return (.commands, oneLine(command), seen + command.utf8.count)
        case .edit, .delete, .move:
            let n = t.diffs.reduce(0) { $0 + ($1.oldText?.utf8.count ?? 0) + $1.newText.utf8.count }
            return (.edits, t.paths.first.map(fileName) ?? oneLine(t.title), n)
        case .search, .fetch, .think, .switchMode, .other:
            return (.lookups, oneLine(t.title), t.textContent.utf8.count)
        }
    }

    /// The Read tool's defaults: this many lines from the start, each cut at this many characters, behind a line
    /// number that takes about `readLinePrefix` characters.
    static let readLineLimit = 2000
    static let readLineLength = 2000
    static let readLinePrefix = 7
    /// Files larger than this aren't opened to be measured.
    static let readFileLimit = 4_000_000

    /// About how many characters a Read of `path` gave the model, going by the file as it is now and the call's
    /// `offset` and `limit`. Nil for a file that is gone, too large or not text.
    public static func readChars(path: String, input: JSONValue?) -> Int? {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int, size <= readFileLimit,
              let data = FileManager.default.contents(atPath: path), let text = String(data: data, encoding: .utf8)
        else { return nil }
        let offset = max(0, (input?["offset"]?.intValue ?? 1) - 1)
        let limit = input?["limit"]?.intValue ?? readLineLimit
        var n = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false).dropFirst(offset).prefix(max(0, limit)) {
            n += min(line.utf8.count, readLineLength) + readLinePrefix
        }
        return n
    }

    static func fileName(_ path: String) -> String { (path as NSString).lastPathComponent }

    static func oneLine(_ s: String) -> String {
        let line = s.split(whereSeparator: \.isNewline).first.map(String.init) ?? s
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count > 48 ? String(trimmed.prefix(47)) + "…" : trimmed
    }
}

public extension AgentSession {
    /// What fills this agent's context window, or nil before the adapter has reported any usage. Reads the files
    /// the agent read to size them, so call it when asked for (the popover opening), not on every render.
    var contextBreakdown: ContextBreakdown? {
        guard let usage, usage.used > 0 else { return nil }
        var replies: [String: String] = [:]
        for c in children {
            guard let sid = c.sessionId, let reply = c.entries.last(where: { $0.kind == .agent })?.text else { continue }
            replies["subagent-\(sid)"] = reply
        }
        return ContextBreakdown.make(entries: entries, tools: tools, used: usage.used, size: usage.size, subagentReplies: replies) { t in
            (t.rawInput?["file_path"]?.stringValue ?? t.locations.first?.path).flatMap { ContextBreakdown.readChars(path: $0, input: t.rawInput) }
        }
    }
}
