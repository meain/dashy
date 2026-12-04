import Foundation

/// A chat turned into one markdown or HTML file. Both renderers read the same `Block` list, so they show the same
/// things: turns, tool calls with input and output, edits as diffs, subagents under the call that started them.
public enum ChatExport {
    public enum Format: String, Codable, Sendable, CaseIterable { case html, markdown }

    public struct Options: Codable, Sendable, Equatable {
        public var format: Format = .html
        /// Everything is on unless the user turns it off.
        public var tools = true
        public var truncateOutput = false
        public var subagents = true
        public var thinking = true
        public var diffs = true
        public var redact = false
        public init() {}
        public static let truncateLines = 40
    }

    public struct DiffBlock: Sendable, Equatable {
        public var path: String
        /// Unified-style lines, each prefixed with "+", "-" or " ".
        public var lines: [String]
        public var added: Int, removed: Int
        public init(path: String, lines: [String], added: Int, removed: Int) {
            self.path = path; self.lines = lines; self.added = added; self.removed = removed
        }
    }

    public struct ToolBlock: Sendable, Equatable {
        public var label: String
        public var title: String
        public var command: String?
        public var failed: Bool
        public var exitCode: Int?
        public var seconds: Double?
        public var output: String
        public var diffs: [DiffBlock]
        public init(label: String, title: String, command: String? = nil, failed: Bool = false, exitCode: Int? = nil,
                    seconds: Double? = nil, output: String = "", diffs: [DiffBlock] = [])
        {
            self.label = label; self.title = title; self.command = command; self.failed = failed
            self.exitCode = exitCode; self.seconds = seconds; self.output = output; self.diffs = diffs
        }
    }

    public indirect enum Block: Sendable, Equatable {
        case user(String, Date)
        case agent(String, Date)
        case thought(String)
        case tool(ToolBlock)
        case subagent(name: String, task: String, state: String, blocks: [Block])
        case notice(String)
    }

    public struct Meta: Sendable, Equatable {
        public var title: String
        public var cwd: String
        public var model: String?
        public var start: Date?
        public var end: Date?
        public var cost: Double?
        public var sessionId: String?
        public init(title: String, cwd: String, model: String? = nil, start: Date? = nil, end: Date? = nil,
                    cost: Double? = nil, sessionId: String? = nil)
        {
            self.title = title; self.cwd = cwd; self.model = model; self.start = start; self.end = end
            self.cost = cost; self.sessionId = sessionId
        }
    }

    /// A file name for the export (no extension): the title without path or shell-unfriendly characters.
    public static func fileName(_ title: String) -> String {
        let bad = CharacterSet(charactersIn: "/:\\?%*|\"<>").union(.controlCharacters)
        let clean = title.components(separatedBy: bad).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? "chat" : String(clean.prefix(80))
    }

    /// Options from a control command's arguments (`export`): each switch left out keeps its default.
    public static func options(_ args: JSONValue) -> Options {
        var o = Options()
        if let f = args["format"]?.stringValue.flatMap(Format.init(rawValue:)) { o.format = f }
        if args["format"]?.stringValue == "md" { o.format = .markdown }
        if let b = args["tools"]?.boolValue { o.tools = b }
        if let b = args["truncateOutput"]?.boolValue { o.truncateOutput = b }
        if let b = args["subagents"]?.boolValue { o.subagents = b }
        if let b = args["thinking"]?.boolValue { o.thinking = b }
        if let b = args["diffs"]?.boolValue { o.diffs = b }
        if let b = args["redact"]?.boolValue { o.redact = b }
        return o
    }

    // MARK: Building blocks from an agent

    @MainActor public static func render(_ agent: AgentSession, options: Options) -> String {
        let blocks = blocks(of: agent)
        let meta = Meta(title: agent.title, cwd: agent.record.cwd, model: agent.record.model,
                        start: agent.record.createdAt, end: agent.record.lastActivityAt,
                        cost: agent.persistedRecord.cost, sessionId: agent.sessionId)
        return render(blocks, meta: meta, options: options)
    }

    @MainActor static func blocks(of agent: AgentSession) -> [Block] {
        var out: [Block] = []
        var used = Set<String>()
        for e in agent.entries {
            switch e.kind {
            case .user: out.append(.user(e.text, e.date))
            case .agent: out.append(.agent(e.text, e.date))
            case .thought: out.append(.thought(e.text))
            case .summary: out.append(.notice("Earlier messages were summarized: \(e.text)"))
            case .compaction: out.append(.notice("Conversation compacted"))
            case .notice, .error: if !e.text.isEmpty { out.append(.notice(e.text)) }
            case .turnEnd: break
            case .tool(let id):
                guard let t = agent.tools[id] else { continue }
                if let child = subagent(for: t, in: agent, used: &used) {
                    out.append(.subagent(name: child.subagentLabel, task: child.subagentPrompt ?? child.subagentTask ?? "",
                                         state: child.subagentState ?? "", blocks: blocks(of: child)))
                } else {
                    out.append(.tool(toolBlock(t)))
                }
            }
        }
        return out
    }

    @MainActor private static func subagent(for t: ToolCallState, in agent: AgentSession, used: inout Set<String>) -> AgentSession? {
        guard t.toolName == "Agent" || t.toolName == "Task" else { return nil }
        let prompt = t.rawInput?["prompt"]?.stringValue ?? ""
        let child = agent.children.first { c in
            guard let sid = c.sessionId, !used.contains(sid) else { return false }
            if t.id == "subagent-\(sid)" { return true }
            let task = c.subagentTask ?? ""
            return !prompt.isEmpty && !task.isEmpty && (prompt == task || prompt.hasPrefix(task) || task.hasPrefix(prompt))
        }
        if let sid = child?.sessionId { used.insert(sid) }
        return child
    }

    static func toolBlock(_ t: ToolCallState) -> ToolBlock {
        func prefixed(_ l: DiffLine) -> String {
            let mark: String
            switch l.kind {
            case .added: mark = "+"
            case .removed: mark = "-"
            default: mark = " "
            }
            return mark + l.text
        }
        var diffs: [DiffBlock] = []
        for fd in t.fileDiffs {
            let lines: [String] = fd.hunks.flatMap { $0.lines }.map(prefixed)
            diffs.append(DiffBlock(path: fd.path, lines: lines, added: fd.added, removed: fd.removed))
        }
        let output: String
        if let o = t.terminalOutput, !o.isEmpty { output = o }
        else if !t.textContent.isEmpty { output = t.textContent }
        else if diffs.isEmpty, let raw = t.rawInput { output = raw.prettyString }
        else { output = "" }
        let label = t.toolName.map { $0.lowercased() } ?? t.kind.rawValue
        return ToolBlock(label: t.kind == .execute ? "run" : label, title: t.title, command: t.command,
                         failed: t.status == .failed || (t.exitCode ?? 0) != 0, exitCode: t.exitCode,
                         seconds: t.finishedAt.map { $0.timeIntervalSince(t.startedAt) }, output: output, diffs: diffs)
    }

    // MARK: Rendering

    public static func render(_ blocks: [Block], meta: Meta, options: Options) -> String {
        let text = options.format == .html ? html(blocks, meta, options) : markdown(blocks, meta, options)
        return options.redact ? redact(text, home: NSHomeDirectory()) : text
    }

    /// Home directory to "~" and the value of anything that looks like a secret assignment to a dot row.
    public static func redact(_ s: String, home: String) -> String {
        var out = home.count > 1 ? s.replacingOccurrences(of: home, with: "~") : s
        if let re = try? NSRegularExpression(pattern: #"(\b[A-Z][A-Z0-9_]*(?:TOKEN|SECRET|KEY|PASSWORD|PASSWD)[A-Z0-9_]*=)[^\s"'&<]+"#) {
            out = re.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "$1•••")
        }
        return out
    }

    /// Output cut to the first lines, with a note on how many were left out.
    static func clip(_ s: String, _ options: Options) -> (text: String, omitted: Int) {
        let lines = s.split(separator: "\n", omittingEmptySubsequences: false)
        guard options.truncateOutput, lines.count > Options.truncateLines else { return (s, 0) }
        return (lines.prefix(Options.truncateLines).joined(separator: "\n"), lines.count - Options.truncateLines)
    }

    static func summary(_ blocks: [Block]) -> (turns: Int, tools: Int, subagents: Int) {
        var turns = 0, tools = 0, subs = 0
        for b in blocks {
            switch b {
            case .user: turns += 1
            case .tool: tools += 1
            case .subagent(_, _, _, let inner):
                subs += 1
                let s = summary(inner)
                tools += s.tools; subs += s.subagents
            default: break
            }
        }
        return (turns, tools, subs)
    }

    private static func duration(_ s: Double) -> String {
        s < 1 ? "<1s" : s < 60 ? "\(Int(s.rounded()))s" : "\(Int(s) / 60)m \(Int(s) % 60)s"
    }

    private static func stamp(_ d: Date?) -> String {
        guard let d else { return "" }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: d)
    }

    private static func fence(_ s: String) -> String {
        // A fence longer than any backtick run inside, so output that contains ``` can't break out.
        var longest = 0, run = 0
        for c in s { if c == "`" { run += 1; longest = max(longest, run) } else { run = 0 } }
        return String(repeating: "`", count: max(3, longest + 1))
    }

    // MARK: Markdown

    static func markdown(_ blocks: [Block], _ meta: Meta, _ o: Options) -> String {
        var out = "# \(meta.title)\n\n"
        var info = ["Dashy", meta.cwd]
        if let s = meta.start { info.append(stamp(s)) }
        if let m = meta.model { info.append(m) }
        if let c = meta.cost { info.append(String(format: "$%.2f", c)) }
        out += info.joined(separator: " · ") + "\n\n"
        out += mdBlocks(blocks, o)
        return out.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    private static func mdBlocks(_ blocks: [Block], _ o: Options) -> String {
        var out = ""
        var lastRole = ""
        for b in blocks {
            var piece = ""
            switch b {
            case .user(let t, _):
                piece = "## You\n\(t)\n"; lastRole = "you"
            case .agent(let t, _):
                piece = lastRole == "claude" ? "\(t)\n" : "## Claude\n\(t)\n"; lastRole = "claude"
            case .thought(let t):
                guard o.thinking else { continue }
                piece = "<details><summary>thinking</summary>\n\n\(t)\n\n</details>\n"
            case .notice(let t):
                piece = "*\(t)*\n"
            case .tool(let t):
                guard o.tools else { continue }
                piece = mdTool(t, o)
            case .subagent(let name, let task, let state, let inner):
                guard o.subagents else { continue }
                let n = summary(inner).tools
                var s = "**subagent: \(name)**" + (task.isEmpty ? "" : " “\(task.split(separator: "\n").first.map(String.init) ?? task)”")
                s += " · \(state.isEmpty ? "done" : state) · \(n) tool\(n == 1 ? "" : "s")\n"
                if o.tools || inner.contains(where: { if case .agent = $0 { return true }; return false }) {
                    let body = mdBlocks(inner, o).trimmingCharacters(in: .whitespacesAndNewlines)
                    s += "\n" + body.split(separator: "\n", omittingEmptySubsequences: false).map { $0.isEmpty ? ">" : "> \($0)" }.joined(separator: "\n") + "\n"
                }
                piece = s
            }
            out += piece + "\n"
        }
        return out
    }

    private static func mdTool(_ t: ToolBlock, _ o: Options) -> String {
        var head = "**\(t.label)** `\(t.command ?? t.title)`"
        if let e = t.exitCode, e != 0 { head += " · exit \(e)" } else if t.failed { head += " · failed" }
        if let s = t.seconds, s >= 1 { head += " · \(duration(s))" }
        var out = head + "\n"
        if o.diffs {
            for d in t.diffs {
                let body = d.lines.joined(separator: "\n")
                out += "\n`\(d.path)` (+\(d.added) −\(d.removed))\n\n\(fence(body))diff\n\(body)\n\(fence(body))\n"
            }
        }
        if t.diffs.isEmpty || !o.diffs, !t.output.isEmpty {
            let (text, omitted) = clip(t.output, o)
            let f = fence(text)
            let lines = t.output.split(separator: "\n", omittingEmptySubsequences: false).count
            out += "\n<details><summary>output (\(lines) line\(lines == 1 ? "" : "s"))</summary>\n\n\(f)\n\(text)\n\(f)\n"
            if omitted > 0 { out += "… \(omitted) more lines\n" }
            out += "\n</details>\n"
        }
        return out
    }

    // MARK: HTML

    private static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func html(_ blocks: [Block], _ meta: Meta, _ o: Options) -> String {
        let s = summary(blocks)
        var chips = [meta.model, "\(s.turns) turn\(s.turns == 1 ? "" : "s")", "\(s.tools) tool call\(s.tools == 1 ? "" : "s")"]
            .compactMap { $0 }
        if s.subagents > 0 { chips.append("\(s.subagents) subagent\(s.subagents == 1 ? "" : "s")") }
        let when = stamp(meta.start)
        // Everything is shown by default; the filters hide parts again without changing the file.
        var page = """
        <!doctype html><html lang="en"><head><meta charset="utf-8"><title>\(esc(meta.title))</title>
        <style>\(css)</style></head><body>
        <header><h1>\(esc(meta.title))</h1>
        <div class="meta">\(esc(meta.cwd))\(when.isEmpty ? "" : " · \(esc(when))")</div>
        <div class="chips">\(chips.map { "<span>\(esc($0))</span>" }.joined())</div>
        <div class="filters">
        <label><input type="checkbox" id="f-tools" \(o.tools ? "checked" : "")> Tool calls</label>
        <label><input type="checkbox" id="f-subagents" \(o.subagents ? "checked" : "")> Subagents</label>
        <label><input type="checkbox" id="f-thinking" \(o.thinking ? "checked" : "")> Thinking</label>
        <button id="expand">Expand all</button><button id="collapse">Collapse all</button></div></header>
        <main>

        """
        page += htmlBlocks(blocks, o)
        var foot = "Exported from Dashy"
        if let id = meta.sessionId { foot += " · session \(esc(String(id.prefix(8))))" }
        if let c = meta.cost { foot += String(format: " · $%.2f", c) }
        page += "</main><footer>\(foot)</footer>\n<script>\(js)</script></body></html>\n"
        return page
    }

    private static func htmlBlocks(_ blocks: [Block], _ o: Options) -> String {
        var out = ""
        for b in blocks {
            switch b {
            case .user(let t, _): out += "<div class=\"me\">\(esc(t))</div>\n"
            case .agent(let t, _): out += "<div class=\"ai\">\(MarkdownHTML.html(t))</div>\n"
            case .thought(let t): out += "<div class=\"think\">\(esc(t))</div>\n"
            case .notice(let t): out += "<div class=\"notice\">\(esc(t))</div>\n"
            case .tool(let t): out += htmlTool(t, o)
            case .subagent(let name, let task, let state, let inner):
                let n = summary(inner).tools
                out += "<details class=\"sub\" open><summary>◆ <b>\(esc(name))</b> <span class=\"task\">\(esc(task.split(separator: "\n").first.map(String.init) ?? ""))</span>"
                out += "<em>\(esc(state.isEmpty ? "done" : state)) · \(n) tool\(n == 1 ? "" : "s")</em></summary><div class=\"in\">\(htmlBlocks(inner, o))</div></details>\n"
            }
        }
        return out
    }

    private static func htmlTool(_ t: ToolBlock, _ o: Options) -> String {
        let cls = t.label == "run" ? "run" : (t.diffs.isEmpty ? "" : "edit")
        var meta = ""
        if let e = t.exitCode, e != 0 { meta = "<span class=\"bad\">exit \(e)</span>" } else if t.failed { meta = "<span class=\"bad\">failed</span>" }
        if !t.diffs.isEmpty { meta += "<span class=\"ok\">+\(t.diffs.reduce(0) { $0 + $1.added }) −\(t.diffs.reduce(0) { $0 + $1.removed })</span>" }
        if let s = t.seconds, s >= 1 { meta += "<span>\(duration(s))</span>" }
        var body = ""
        if o.diffs {
            for d in t.diffs {
                body += "<div class=\"path\">\(esc(d.path))</div><pre>"
                body += d.lines.map { l in
                    let c = l.hasPrefix("+") ? "add" : l.hasPrefix("-") ? "del" : "ctx"
                    return "<span class=\"\(c)\">\(esc(l))</span>"
                }.joined(separator: "\n") + "</pre>"
            }
        }
        if (t.diffs.isEmpty || !o.diffs), !t.output.isEmpty {
            let (text, omitted) = clip(t.output, o)
            body += "<pre>\(esc(text))\(omitted > 0 ? "\n<span class=\"faint\">… \(omitted) more lines</span>" : "")</pre>"
        }
        let open = t.diffs.isEmpty || !o.diffs ? "" : " open"
        return "<details class=\"tool \(cls)\"\(open)><summary><span class=\"ic\">\(esc(t.label))</span><code>\(esc(t.command ?? t.title))</code><em>\(meta)</em></summary>"
            + (body.isEmpty ? "" : "<div class=\"tb\">\(body)</div>") + "</details>\n"
    }

    private static let js = """
    const body=document.body;
    for(const k of ['tools','subagents','thinking']){const el=document.getElementById('f-'+k);
    const apply=()=>body.classList.toggle('no-'+k,!el.checked);el.addEventListener('change',apply);apply();}
    document.getElementById('expand').onclick=()=>document.querySelectorAll('details').forEach(d=>d.open=true);
    document.getElementById('collapse').onclick=()=>document.querySelectorAll('details').forEach(d=>d.open=false);
    """

    private static let css = """
    :root{--line:#e3e3e6;--text:#1d1d1f;--muted:#6e6e73;--faint:#a1a1a6;--accent:#0a66e6;--sub:#efeff2;--ok:#1f9d55;--bad:#c4372c;--warn:#b26a00;--mono:"SF Mono",ui-monospace,Menlo,monospace}
    *{box-sizing:border-box}body{margin:0;font:14px/1.55 -apple-system,BlinkMacSystemFont,"SF Pro Text",sans-serif;color:var(--text);background:#fff}
    header{position:sticky;top:0;background:#fafafb;border-bottom:1px solid var(--line);padding:12px 24px;z-index:2}
    h1{font-size:18px;margin:0}.meta{color:var(--muted);font-size:12px}
    .chips{display:flex;gap:6px;flex-wrap:wrap;margin-top:6px}.chips span{font-size:11px;background:var(--sub);border-radius:999px;padding:1px 9px;color:var(--muted)}
    .filters{display:flex;gap:14px;align-items:center;margin-top:8px;font-size:12px}.filters button{font:inherit;font-size:11.5px;border:1px solid var(--line);background:#fff;border-radius:6px;padding:1px 8px;cursor:pointer;margin-left:auto}.filters button+button{margin-left:0}
    main{max-width:860px;margin:0 auto;padding:20px 24px 40px;display:flex;flex-direction:column;gap:10px}
    .me{align-self:flex-end;max-width:80%;background:var(--sub);border-radius:12px;padding:8px 13px;white-space:pre-wrap}
    .ai code,.ai pre{font-family:var(--mono);font-size:12.5px}.ai code{background:#f0f0f3;border-radius:4px;padding:0 4px}
    .think{color:var(--muted);border-left:2px solid var(--line);padding-left:10px;font-style:italic;white-space:pre-wrap;font-size:13px}
    .notice{color:var(--muted);font-size:12px;text-align:center}
    details.tool{border:1px solid var(--line);border-radius:8px;background:#fafafb;font-size:12.5px}
    details>summary{cursor:pointer;list-style:none;display:flex;gap:8px;align-items:center;padding:5px 10px}details>summary::-webkit-details-marker{display:none}
    .tool .ic{font:10px var(--mono);background:#e8eef9;color:var(--accent);border-radius:4px;padding:0 5px}.tool.run .ic{background:#fdf0dc;color:var(--warn)}.tool.edit .ic{background:#e6f5ec;color:var(--ok)}
    .tool summary code{font:12px var(--mono);overflow:hidden;text-overflow:ellipsis;white-space:nowrap;min-width:0}
    summary em{margin-left:auto;font-style:normal;color:var(--faint);font-size:11px;display:flex;gap:8px;white-space:nowrap}
    .tb{border-top:1px solid var(--line);background:#fff;padding:7px 10px;border-radius:0 0 8px 8px}.tb pre{margin:0;font:11.5px/1.5 var(--mono);white-space:pre-wrap;word-break:break-word}.path{font:11px var(--mono);color:var(--muted);margin:4px 0}
    .add{background:#e9f7ee;display:block}.del{background:#fdeceb;display:block}.ctx{display:block;color:var(--muted)}.ok{color:var(--ok)}.bad{color:var(--bad)}.faint{color:var(--faint)}
    details.sub{border:1px solid #cfdcf3;border-left:3px solid var(--accent);border-radius:8px;background:#f7faff}.sub>summary{font-size:13px}.sub .task{color:var(--muted);overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
    .sub .in{padding:2px 10px 10px;display:flex;flex-direction:column;gap:8px}
    body.no-tools .tool,body.no-subagents .sub,body.no-thinking .think{display:none}
    body.no-tools .sub .in .tool{display:none}
    footer{border-top:1px solid var(--line);padding:10px 24px;font-size:11.5px;color:var(--muted);text-align:center}
    @media print{header{position:static}.filters{display:none}details{break-inside:avoid}}
    """
}

extension JSONValue {
    /// Indented JSON, for showing a tool's input when it has no output.
    public var prettyString: String {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? String(decoding: e.encode(self), as: UTF8.self)) ?? compactString
    }
}
