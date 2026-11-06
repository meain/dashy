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
        let direct = projects.appendingPathComponent(encode(cwd)).appendingPathComponent("\(sessionId).jsonl")
        if FileManager.default.fileExists(atPath: direct.path) { return direct }
        // Symlinked or renamed directories: look the session up by file name.
        let dirs = (try? FileManager.default.contentsOfDirectory(atPath: projects.path)) ?? []
        for d in dirs {
            let f = projects.appendingPathComponent(d).appendingPathComponent("\(sessionId).jsonl")
            if FileManager.default.fileExists(atPath: f.path) { return f }
        }
        return nil
    }

    /// Parse the last `maxLines` lines of a session log into transcript updates.
    public static func preview(sessionId: String, cwd: String, maxLines: Int = 1500) -> SessionPreview? {
        guard let url = file(sessionId: sessionId, cwd: cwd), let data = try? Data(contentsOf: url) else { return nil }
        let rawLines = data.split(separator: 0x0A, omittingEmptySubsequences: true).suffix(maxLines)
        var updates: [SessionUpdate] = []
        var title: String?
        var last: Date?
        var turns = 0
        var toolNames: [String: String] = [:]
        let iso = ISO8601DateFormatter.acp

        for raw in rawLines {
            guard let v = try? JSONValue.parse(Data(raw)) else { continue }
            let type = v["type"]?.stringValue ?? ""
            if type == "ai-title", let t = v["aiTitle"]?.stringValue { title = t; continue }
            if type == "summary", title == nil, let t = v["summary"]?.stringValue { title = t; continue }
            guard type == "user" || type == "assistant" else { continue }
            if v["isSidechain"]?.boolValue == true || v["isMeta"]?.boolValue == true { continue }
            if let ts = v["timestamp"]?.stringValue, let d = iso.date(from: ts) { last = d }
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
