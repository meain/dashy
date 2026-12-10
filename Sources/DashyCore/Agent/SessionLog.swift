import Foundation

/// A transcript rebuilt from Claude Code's own session log, without starting an adapter.
public struct SessionPreview: Sendable {
    public var sessionId: String
    public var title: String?
    public var updates: [SessionUpdate]
    public var lastActivity: Date?
    public var turns: Int

    /// Short text lines (prompts and replies) for compact previews.
    public var lines: [(role: String, text: String)] {
        updates.compactMap {
            switch $0 {
            case .userMessageChunk(let b, _): return ("You", b.text ?? "")
            case .agentMessageChunk(let b, _): return ("Claude", b.text ?? "")
            default: return nil
            }
        }
    }
}

/// Reads `~/.claude/projects/<encoded cwd>/<sessionId>.jsonl`.
public enum SessionLog {
    public static var configDir: URL {
        if let d = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], !d.isEmpty {
            return URL(fileURLWithPath: (d as NSString).expandingTildeInPath)
        }
        return URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude")
    }

    /// Claude Code names project folders after the cwd with every non-alphanumeric character replaced by "-".
    static func encode(_ cwd: String) -> String {
        String(cwd.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : "-" })
    }

    public static func file(sessionId: String, cwd: String) -> URL? {
        let projects = configDir.appendingPathComponent("projects")
        let name = "\(sessionId).jsonl"
        let direct = projects.appendingPathComponent(encode(cwd), isDirectory: true)
            .appendingPathComponent(name, isDirectory: false)
        if FileManager.default.fileExists(atPath: direct.path) { return direct }
        // Symlinked or renamed directories: look the session up by file name. Plain string paths: building a URL
        // per folder costs an lstat each (appendingPathComponent checks for a directory), on top of the real check.
        let base = projects.path
        let dirs = (try? FileManager.default.contentsOfDirectory(atPath: base)) ?? []
        for d in dirs {
            let path = "\(base)/\(d)/\(name)"
            if FileManager.default.fileExists(atPath: path) { return URL(fileURLWithPath: path, isDirectory: false) }
        }
        return nil
    }

    /// The last `maxLines` complete, non-empty lines of a file, oldest first, read backwards from the end in
    /// chunks so a long log isn't read whole. A line cut by the first chunk read is dropped (a whole line
    /// is never returned partly). Lines can be huge (base64 images); they are returned as they are.
    /// `Int.max` reads the whole file. Nil when the file can't be read.
    public static func tailLines(of url: URL, maxLines: Int, chunkSize: Int = 256 * 1024) -> [Data]? {
        guard maxLines > 0 else { return [] }
        if maxLines == .max {
            guard let data = try? Data(contentsOf: url) else { return nil }
            return data.split(separator: 0x0A, omittingEmptySubsequences: true).map { Data($0) }
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        var pos = size
        var chunks: [Data] = []
        var newlines = 0
        // One newline more than lines wanted: everything after the first one we see is whole lines. Empty
        // lines count as newlines but not as lines, so read on when they left us short.
        var wanted = maxLines + 1
        while true {
            while pos > 0, newlines < wanted {
                let n = min(UInt64(chunkSize), pos)
                pos -= n
                guard (try? handle.seek(toOffset: pos)) != nil, let d = try? handle.read(upToCount: Int(n)), !d.isEmpty else { return nil }
                newlines += countNewlines(d)
                chunks.append(d)
            }
            var data = Data(capacity: chunks.reduce(0) { $0 + $1.count })
            for c in chunks.reversed() { data.append(c) }
            var start = data.startIndex
            if pos > 0, let nl = data.firstIndex(of: 0x0A) { start = data.index(after: nl) }
            let lines = data[start...].split(separator: 0x0A, omittingEmptySubsequences: true)
            if lines.count >= maxLines || pos == 0 { return lines.suffix(maxLines).map { Data($0) } }
            wanted = newlines + (maxLines - lines.count)
        }
    }

    /// Newlines in a chunk, counted with memchr over the raw buffer (a `reduce` over `Data` is a byte-at-a-time loop).
    static func countNewlines(_ d: Data) -> Int {
        d.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Int in
            guard var p = raw.baseAddress else { return 0 }
            let end = p + raw.count
            var n = 0
            while p < end, let hit = memchr(p, 0x0A, end - p) {
                n += 1
                p = UnsafeRawPointer(hit) + 1
            }
            return n
        }
    }

    /// A log line can only matter to `preview` when its top-level type is one of these. Claude Code writes compact JSON,
    /// so a line that has a `"type":"` at all but none of these (file snapshots, queue operations, system and
    /// attachment lines) is skipped without a full parse. Lines in any other layout are still parsed.
    private static let wantedTypes: [[UInt8]] = ["user", "assistant", "ai-title", "summary"].map { Array("\"type\":\"\($0)\"".utf8) }
    private static let typeKey = Array("\"type\":\"".utf8)

    static func mayMatter(_ line: Data) -> Bool {
        line.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Bool in
            let hay = raw.bindMemory(to: UInt8.self)
            func has(_ needle: [UInt8]) -> Bool {
                guard let first = needle.first, hay.count >= needle.count else { return false }
                var i = 0
                let last = hay.count - needle.count
                while i <= last {
                    guard let hit = memchr(hay.baseAddress! + i, Int32(first), last - i + 1) else { return false }
                    i = hay.baseAddress!.distance(to: hit.assumingMemoryBound(to: UInt8.self))
                    if memcmp(hay.baseAddress! + i, needle, needle.count) == 0 { return true }
                    i += 1
                }
                return false
            }
            if !has(typeKey) { return true }
            return wantedTypes.contains(where: has)
        }
    }

    /// `2025-01-02T03:04:05.678Z` (or without the fraction) to a Date, without `ISO8601DateFormatter`, which
    /// costs microseconds a call and runs once per log line. Nil for anything else, so callers fall back.
    static func fastDate(_ s: String) -> Date? {
        var s = s
        return s.withUTF8 { b -> Date? in
            guard b.count >= 20, b[4] == 0x2D, b[7] == 0x2D, b[10] == 0x54, b[13] == 0x3A, b[16] == 0x3A else { return nil }
            func num(_ from: Int, _ len: Int) -> Int? {
                var v = 0
                for i in from..<from + len {
                    let c = Int(b[i]) - 0x30
                    guard c >= 0, c <= 9 else { return nil }
                    v = v * 10 + c
                }
                return v
            }
            guard let y = num(0, 4), let mo = num(5, 2), let d = num(8, 2), let h = num(11, 2), let mi = num(14, 2), let sec = num(17, 2),
                  (1...12).contains(mo), (1...31).contains(d), h < 24, mi < 60, sec < 61 else { return nil }
            var frac = 0.0
            var i = 19
            if b[i] == 0x2E {
                i += 1
                var scale = 0.1
                while i < b.count, b[i] >= 0x30, b[i] <= 0x39 { frac += Double(b[i] - 0x30) * scale; scale /= 10; i += 1 }
            }
            guard i == b.count - 1, b[i] == 0x5A else { return nil }
            // Days since 1970-01-01 (Howard Hinnant's civil-from-days, inverted).
            let yy = mo <= 2 ? y - 1 : y
            let era = (yy >= 0 ? yy : yy - 399) / 400
            let yoe = yy - era * 400
            let doy = (153 * (mo + (mo > 2 ? -3 : 9)) + 2) / 5 + d - 1
            let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
            let days = era * 146097 + doe - 719468
            return Date(timeIntervalSince1970: Double(days * 86400 + h * 3600 + mi * 60 + sec) + frac)
        }
    }

    /// The text of the agent's latest reply in a session log, read from the end of the file (for compact
    /// lists such as archived cards). Looks at the last 200 lines first, then 2,000. Nil when there is none.
    public static func lastReplyText(sessionId: String, cwd: String) -> String? {
        file(sessionId: sessionId, cwd: cwd).flatMap(lastReplyText(in:))
    }

    /// `lastReplyText(sessionId:cwd:)` for a log file.
    public static func lastReplyText(in url: URL) -> String? {
        for n in [200, 2000] {
            guard let lines = tailLines(of: url, maxLines: n) else { return nil }
            for raw in lines.reversed() {
                guard let v = try? JSONValue.parse(raw), v["type"]?.stringValue == "assistant",
                      v["isSidechain"]?.boolValue != true, v["isMeta"]?.boolValue != true else { continue }
                let texts = (v["message"]?["content"]?.arrayValue ?? []).compactMap { b -> String? in
                    guard b["type"]?.stringValue == "text", let t = b["text"]?.stringValue, !t.isEmpty else { return nil }
                    return t
                }
                if let t = texts.last { return t }
            }
            if lines.count < n { break }
        }
        return nil
    }

    /// Parse the last `maxLines` lines of a session log into transcript updates.
    public static func preview(sessionId: String, cwd: String, maxLines: Int = 1500) -> SessionPreview? {
        guard let url = file(sessionId: sessionId, cwd: cwd), let rawLines = tailLines(of: url, maxLines: maxLines) else { return nil }
        var updates: [SessionUpdate] = []
        var title: String?
        var last: Date?
        var turns = 0
        var toolNames: [String: String] = [:]
        let iso = ISO8601DateFormatter.acp

        for raw in rawLines {
            guard mayMatter(raw), let v = try? JSONValue.parse(raw) else { continue }
            let type = v["type"]?.stringValue ?? ""
            if type == "ai-title", let t = v["aiTitle"]?.stringValue { title = t; continue }
            if type == "summary", title == nil, let t = v["summary"]?.stringValue { title = t; continue }
            guard type == "user" || type == "assistant" else { continue }
            if v["isSidechain"]?.boolValue == true || v["isMeta"]?.boolValue == true { continue }
            if let ts = v["timestamp"]?.stringValue, let d = fastDate(ts) ?? iso.date(from: ts) { last = d }
            let message = v["message"]
            let mid = message?["id"]?.stringValue ?? v["uuid"]?.stringValue

            if type == "user" {
                if let s = message?["content"]?.stringValue {
                    if isHumanText(s) { updates.append(.userMessageChunk(.text(s), messageId: v["uuid"]?.stringValue)); turns += 1 }
                    continue
                }
                var countedTurn = false
                for b in message?["content"]?.arrayValue ?? [] {
                    switch b["type"]?.stringValue {
                    case "text":
                        if let t = b["text"]?.stringValue, isHumanText(t) {
                            updates.append(.userMessageChunk(.text(t), messageId: v["uuid"]?.stringValue))
                            if !countedTurn { turns += 1; countedTurn = true }
                        }
                    case "image":
                        // An image the user sent; images inside a tool_result are not shown here.
                        if let src = b["source"], src["type"]?.stringValue == "base64", let data = src["data"]?.stringValue {
                            updates.append(.userMessageChunk(.image(data: data, mimeType: src["media_type"]?.stringValue ?? "image/png"),
                                                             messageId: v["uuid"]?.stringValue))
                            if !countedTurn { turns += 1; countedTurn = true }
                        }
                    case "tool_result":
                        guard let id = b["tool_use_id"]?.stringValue else { continue }
                        var f = ToolCallFields(toolCallId: id, status: b["is_error"]?.boolValue == true ? .failed : .completed)
                        if toolNames[id] == "Bash", let out = resultText(b["content"]) {
                            f._meta = ["terminal_output": ["terminal_id": .string(id), "data": .string(String(out.prefix(20000)))]]
                        }
                        updates.append(.toolCallUpdate(f))
                    default: break
                    }
                }
            } else {
                for b in message?["content"]?.arrayValue ?? [] {
                    switch b["type"]?.stringValue {
                    case "text":
                        if let t = b["text"]?.stringValue, !t.isEmpty { updates.append(.agentMessageChunk(.text(t), messageId: mid)) }
                    case "thinking":
                        if let t = b["thinking"]?.stringValue, !t.isEmpty { updates.append(.agentThoughtChunk(.text(t), messageId: mid)) }
                    case "tool_use":
                        guard let id = b["id"]?.stringValue, let name = b["name"]?.stringValue else { continue }
                        toolNames[id] = name
                        updates.append(.toolCall(toolCall(id: id, name: name, input: b["input"] ?? .null, cwd: cwd)))
                    default: break
                    }
                }
            }
        }
        return SessionPreview(sessionId: sessionId, title: title, updates: updates, lastActivity: last, turns: turns)
    }

    /// Skip injected context (system reminders, command wrappers) that the user didn't type.
    static func isHumanText(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return !t.isEmpty && !t.hasPrefix("<") && !t.hasPrefix("[Request interrupted")
    }

    static func resultText(_ c: JSONValue?) -> String? {
        if let s = c?.stringValue { return s }
        let parts = (c?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    static func toolCall(id: String, name: String, input: JSONValue, cwd: String) -> ToolCallFields {
        let path = input["file_path"]?.stringValue ?? input["notebook_path"]?.stringValue ?? input["path"]?.stringValue
        let rel = path.map { $0.hasPrefix(cwd + "/") ? String($0.dropFirst(cwd.count + 1)) : $0 }
        let kind: ToolKind
        var title = name
        var content: [ToolCallContent]?
        switch name {
        case "Read": kind = .read; title = "Read \(rel ?? "")"
        case "Edit":
            kind = .edit
            title = "Edit \(rel ?? "")"
            if let p = path, let o = input["old_string"]?.stringValue, let n = input["new_string"]?.stringValue {
                content = [.diff(path: p, oldText: o, newText: n)]
            }
        case "MultiEdit":
            kind = .edit
            title = "Edit \(rel ?? "")"
            if let p = path {
                content = (input["edits"]?.arrayValue ?? []).compactMap { e in
                    guard let o = e["old_string"]?.stringValue, let n = e["new_string"]?.stringValue else { return nil }
                    return .diff(path: p, oldText: o, newText: n)
                }
            }
        case "Write":
            kind = .edit
            title = "Write \(rel ?? "")"
            if let p = path, let c = input["content"]?.stringValue { content = [.diff(path: p, oldText: nil, newText: c)] }
        case "Bash": kind = .execute; title = input["command"]?.stringValue ?? "Bash"
        case "Grep", "Glob": kind = .search; title = "\(name) \(input["pattern"]?.stringValue ?? "")"
        case "WebFetch", "WebSearch": kind = .fetch; title = "\(name) \(input["url"]?.stringValue ?? input["query"]?.stringValue ?? "")"
        case "Task", "Agent": kind = .think; title = input["description"]?.stringValue ?? name
        case "ExitPlanMode": kind = .switchMode; title = "Plan"
        default: kind = .other
        }
        var f = ToolCallFields(toolCallId: id, title: title, kind: kind, status: .inProgress, content: content,
                               locations: path.map { [ToolCallLocation(path: $0)] }, rawInput: input)
        f._meta = ["claudeCode": ["toolName": .string(name)]]
        return f
    }
}

extension SessionLog {
    /// The model a subagent ran on, from its own log under `<session>/subagents/agent-<id>.jsonl`
    /// (the adapter's updates don't carry it). Found by the child's id, else by the call's description in the
    /// `.meta.json` next to each log. Nil until the subagent has answered once.
    public static func subagentModel(parentSessionId: String, childId: String, description: String?, cwd: String) -> String? {
        guard let parentFile = file(sessionId: parentSessionId, cwd: cwd) else { return nil }
        let dir = parentFile.deletingPathExtension().appendingPathComponent("subagents")
        let fm = FileManager.default
        let base = childId.hasPrefix("agent-") ? String(childId.dropFirst(6)) : childId
        var log = dir.appendingPathComponent("agent-\(base).jsonl")
        if !fm.fileExists(atPath: log.path) {
            guard let d = description, !d.isEmpty,
                  let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return nil }
            let metas = names.filter { $0.hasSuffix(".meta.json") }.compactMap { n -> (URL, Date)? in
                let u = dir.appendingPathComponent(n)
                guard let data = try? Data(contentsOf: u),
                      let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      o["description"] as? String == d else { return nil }
                let when = (try? fm.attributesOfItem(atPath: u.path)[.modificationDate] as? Date) ?? .distantPast
                return (u, when)
            }
            guard let newest = metas.max(by: { $0.1 < $1.1 })?.0 else { return nil }
            log = newest.deletingLastPathComponent()
                .appendingPathComponent(newest.lastPathComponent.replacingOccurrences(of: ".meta.json", with: ".jsonl"))
        }
        // The first answer sits after large attachment lines (hundreds of KB), so read a good head of the file.
        guard let h = try? FileHandle(forReadingFrom: log), let data = try? h.read(upToCount: 4 * 1024 * 1024) else { return nil }
        try? h.close()
        return model(inLog: data)
    }

    /// `message.model` of the first assistant line. Other lines mention models too (an attachment's
    /// `advisorModel` is the advisor's, not this subagent's), so this reads lines, not text.
    static func model(inLog data: Data) -> String? {
        for raw in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            guard raw.starts(with: Array(#"{"#.utf8)), let v = try? JSONValue.parse(Data(raw)),
                  v["type"]?.stringValue == "assistant", let m = v["message"]?["model"]?.stringValue,
                  !m.isEmpty, m != "<synthetic>" else { continue }
            return m
        }
        return nil
    }

    /// "claude-sonnet-5-5" → "sonnet 5.5"; "claude-opus-4-1-20250805" → "opus 4.1"; anything else as it is.
    public static func shortModel(_ id: String) -> String {
        guard id.hasPrefix("claude-") else { return id }
        var parts = id.dropFirst(7).split(separator: "-").map(String.init)
        if let last = parts.last, last.count == 8, Int(last) != nil { parts.removeLast() }
        let name = parts.filter { Int($0) == nil }.joined(separator: " ")
        let nums = parts.filter { Int($0) != nil }.joined(separator: ".")
        return nums.isEmpty ? name : "\(name) \(nums)"
    }
}
