import Foundation

/// A row in a checklist, links, steps, stats, kv or chips block.
/// `text` is the item's main text: the label of a stat, the key of a kv pair, the name of a step.
public struct WidgetItem: Codable, Sendable, Hashable {
    public var text: String
    public var done: Bool?
    public var url: String?
    public var note: String?
    /// steps: done, running, todo, failed or held (see `WidgetState`).
    public var state: String?
    /// stats and kv: the number or text.
    public var value: String?
    /// stats: ok, warn or error.
    public var tone: String?
}

/// A button in a widget. It does exactly one thing: send `action` to the agent as a message, open an
/// http(s) link (`open`) or put text on the clipboard (`copy`).
public struct WidgetButton: Codable, Sendable, Hashable {
    public var label: String
    public var action: String?
    public var open: String?
    public var copy: String?
    /// `copy` is markdown: it goes on the clipboard as markdown text and as rendered HTML (and RTF), so a rich-text field pastes it formatted.
    public var markdown: Bool?
    /// Ask once more before doing it.
    public var confirm: Bool?
    /// Draw as the main button.
    public var primary: Bool?
}

/// One piece of a widget. `type` decides which fields matter:
/// markdown (text), progress (label, fraction, detail), metric (label, value, detail, tone, since, trend),
/// checklist (items, notify), table (columns, rows), compare (columns, rows), links (items), code (text),
/// file (path, label), buttons (buttons), stats (items: text=label, value, tone), steps (items: text, state, note),
/// callout (text, tone, buttons), kv (items: text=key, value), chips (items), log (lines, max).
public struct WidgetBlock: Codable, Sendable, Hashable {
    public var type: String
    /// Optional name, so a later patch can address the block without counting.
    public var id: String?
    public var text: String?
    public var label: String?
    public var value: String?
    public var fraction: Double?
    public var detail: String?
    /// ok, warn, error or nil.
    public var tone: String?
    public var items: [WidgetItem]?
    public var columns: [String]?
    public var rows: [[String]]?
    public var buttons: [WidgetButton]?
    public var path: String?
    /// metric: ISO 8601 time the value has held since, shown as a live age.
    public var since: String?
    /// metric: recent values, drawn as a tiny sparkline.
    public var trend: [Double]?
    /// log: the lines, oldest first.
    public var lines: [String]?
    /// log: how many of the last lines to show.
    public var max: Int?
    /// checklist: a tick in the UI is sent to the agent as a message.
    public var notify: Bool?

    public static let types: Set<String> = ["markdown", "progress", "metric", "checklist", "table", "compare", "links", "code", "file",
                                            "buttons", "stats", "steps", "callout", "kv", "chips", "log"]
}

public struct WidgetSummary: Codable, Sendable, Hashable {
    public var text: String
    /// ok, warn, error or nil.
    public var tone: String?
}

public struct AgentWidget: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String?
    public var blocks: [WidgetBlock]
    public var updatedAt: Date
    /// One short line shown in the card header (and on the Overview card for a pinned widget).
    public var summary: WidgetSummary?
    /// Kept first, and open.
    public var pin: Bool?
    /// The user's choice of open or collapsed; nil follows the default (the newest widget and pinned ones are open).
    public var open: Bool?
    /// After this time the widget is hidden and dropped.
    public var expiresAt: Date?
}

/// The one live line on an agent's card, set through the MCP `set_status` tool.
public struct AgentStatusLine: Codable, Sendable, Hashable {
    public var text: String
    /// 0 to 1.
    public var progress: Double?
    /// Stays after the turn ends (otherwise it shows only while the agent is working).
    public var keep: Bool
    public var at: Date
}

public enum WidgetLimits {
    public static let widgetsPerAgent = 12
    public static let blocksPerWidget = 30
    public static let textLength = 20_000
    public static let rowsPerTable = 200
    public static let itemsPerList = 100
    public static let buttonsPerBlock = 6
    public static let logLines = 200
    public static let trendPoints = 40
    public static let ttlMinutes = 7 * 24 * 60
}

/// What a word like "done" or "failed" means in a steps block or a table cell.
public enum WidgetState: String, Sendable {
    case done, running, todo, failed, held

    public static func classify(_ word: String?) -> WidgetState? {
        switch word?.trimmingCharacters(in: .whitespaces).lowercased() {
        case "done", "ok", "pass", "passed", "fixed", "complete", "completed", "healthy", "green", "success", "merged", "approved": return .done
        case "running", "working", "in progress", "in-progress", "wip", "looking", "investigating", "starting", "building", "deploying": return .running
        case "fail", "failed", "failing", "error", "red", "broken", "rejected", "timeout": return .failed
        case "held", "hold", "blocked", "paused", "skipped", "wait", "waiting": return .held
        case "todo", "pending", "queued", "not started": return .todo
        default: return nil
        }
    }

    /// The tone that goes with a state, for the dot or the colour.
    public var tone: String? {
        switch self {
        case .done: return "ok"
        case .running: return "warn"
        case .failed: return "error"
        case .todo, .held: return nil
        }
    }
}

/// One change to a widget's blocks. A block is addressed by `blockId` or by `index`.
public struct WidgetEdit: Sendable {
    public var index: Int?
    public var blockId: String?
    public var block: WidgetBlock?
    public var remove = false
    public var insert = false
    public var addRows: [[String]]?
    public var addLines: [String]?
    /// Replace the row whose first cell equals `match` (or add it when none does).
    public var updateRow: (match: String, cells: [String])?
}

public extension WidgetBlock {
    /// Read a block from tool input. Strict about the type and the limits, forgiving about number-or-string values.
    static func parse(_ v: JSONValue) throws -> WidgetBlock {
        guard let type = v["type"]?.stringValue, types.contains(type) else {
            throw ControlError("Block type must be one of: \(types.sorted().joined(separator: ", "))")
        }
        func str(_ k: String, max: Int = WidgetLimits.textLength) throws -> String? {
            guard let x = v[k], !x.isNull else { return nil }
            let s = try text(x, k)
            guard s.count <= max else { throw ControlError("\(k) is too long (limit \(max) characters)") }
            return s
        }
        var b = WidgetBlock(type: type)
        b.id = try str("id", max: 40).flatMap { $0.isEmpty ? nil : $0 }
        b.text = try str("text")
        b.label = try str("label", max: 200)
        b.detail = try str("detail", max: 500)
        b.path = try str("path", max: 1000)
        b.tone = try tone(v["tone"])
        if type == "progress" {
            guard let f = v["value"]?.doubleValue else { throw ControlError("progress needs a numeric value from 0 to 1") }
            b.fraction = Swift.min(1, Swift.max(0, f))
        } else {
            b.value = try str("value", max: 200)
        }
        if let s = try str("since", max: 40), !s.isEmpty {
            guard WidgetTime.parse(s) != nil else { throw ControlError("since must be an ISO 8601 time like 2026-11-06T12:20:00+05:30") }
            b.since = s
        }
        if let t = v["trend"]?.arrayValue {
            guard t.count <= WidgetLimits.trendPoints else { throw ControlError("Too many trend points (limit \(WidgetLimits.trendPoints))") }
            let nums = t.compactMap(\.doubleValue)
            guard nums.count == t.count else { throw ControlError("trend must be numbers") }
            b.trend = nums
        }
        if let a = v["items"]?.arrayValue {
            guard a.count <= WidgetLimits.itemsPerList else { throw ControlError("Too many items (limit \(WidgetLimits.itemsPerList))") }
            b.items = try a.map(parseItem)
        }
        if let c = v["columns"]?.arrayValue { b.columns = c.map { $0.stringValue ?? "" } }
        if let r = v["rows"]?.arrayValue { b.rows = try parseRows(r) }
        if let l = v["lines"]?.arrayValue {
            guard l.count <= WidgetLimits.logLines else { throw ControlError("Too many lines (limit \(WidgetLimits.logLines))") }
            b.lines = try l.map { try text($0, "lines") }
        }
        if let m = v["max"]?.intValue { b.max = Swift.min(50, Swift.max(1, m)) }
        b.notify = v["notify"]?.boolValue
        if let a = v["buttons"]?.arrayValue {
            guard a.count <= WidgetLimits.buttonsPerBlock else { throw ControlError("Too many buttons (limit \(WidgetLimits.buttonsPerBlock))") }
            b.buttons = try a.map(parseButton)
        }
        switch type {
        case "markdown", "code", "callout": guard b.text?.isEmpty == false else { throw ControlError("\(type) needs text") }
        case "checklist", "links", "stats", "steps", "chips": guard b.items?.isEmpty == false else { throw ControlError("\(type) needs items") }
        case "kv":
            guard b.items?.isEmpty == false else { throw ControlError("kv needs items") }
            guard b.items?.allSatisfy({ $0.value?.isEmpty == false }) == true else { throw ControlError("Each kv item needs a key (text or key) and a value") }
        case "table": guard b.columns?.isEmpty == false else { throw ControlError("table needs columns") }
        case "compare": guard (b.columns?.count ?? 0) >= 2 else { throw ControlError("compare needs at least two columns, like Test, Before, After") }
        case "buttons": guard b.buttons?.isEmpty == false else { throw ControlError("buttons needs at least one button") }
        case "file": guard b.path?.isEmpty == false else { throw ControlError("file needs a path") }
        case "metric": guard b.value?.isEmpty == false else { throw ControlError("metric needs a value") }
        case "log": guard b.lines?.isEmpty == false else { throw ControlError("log needs lines") }
        default: break
        }
        return b
    }

    private static func text(_ x: JSONValue, _ k: String) throws -> String {
        switch x {
        case .string(let t): return t
        case .int(let i): return String(i)
        case .double(let d): return d == d.rounded() ? String(Int(d)) : String(d)
        case .bool(let b): return String(b)
        default: throw ControlError("\(k) must be text")
        }
    }

    private static func tone(_ x: JSONValue?) throws -> String? {
        guard let t = x?.stringValue, !t.isEmpty else { return nil }
        guard ["ok", "warn", "error"].contains(t) else { throw ControlError("tone must be ok, warn or error") }
        return t
    }

    private static func parseItem(_ i: JSONValue) throws -> WidgetItem {
        if let s = i.stringValue { return WidgetItem(text: s) }
        guard let text = i["text"]?.stringValue ?? i["title"]?.stringValue ?? i["label"]?.stringValue ?? i["key"]?.stringValue else {
            throw ControlError("Each item needs text (or a label or key)")
        }
        guard text.count <= 500 else { throw ControlError("An item is too long (limit 500 characters)") }
        let value = i["value"].flatMap { $0.isNull ? nil : ($0.stringValue ?? $0.compactString) }
        return WidgetItem(text: text, done: i["done"]?.boolValue, url: i["url"]?.stringValue, note: i["note"]?.stringValue,
                          state: i["state"]?.stringValue.map { String($0.prefix(40)) }, value: value, tone: try tone(i["tone"]))
    }

    private static func parseButton(_ i: JSONValue) throws -> WidgetButton {
        func s(_ k: String) -> String? { i[k]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } }
        guard let l = s("label") else { throw ControlError("A button needs a label") }
        let (action, open, copy) = (s("action"), s("open"), s("copy"))
        guard [action, open, copy].compactMap({ $0 }).count == 1 else {
            throw ControlError("A button needs exactly one of action (the message it sends), open (a link of any scheme) or copy (text for the clipboard)")
        }
        if let open {
            guard let u = URL(string: open), u.scheme != nil else { throw ControlError("open must be a link with a scheme (https://, msteams://, file://, ...)") }
        }
        if let copy { guard copy.count <= 4000 else { throw ControlError("copy is too long (limit 4000 characters)") } }
        if i["markdown"]?.boolValue == true && copy == nil { throw ControlError("markdown only applies to a copy button") }
        return WidgetButton(label: String(l.prefix(40)), action: action, open: open, copy: copy, markdown: i["markdown"]?.boolValue,
                            confirm: i["confirm"]?.boolValue, primary: i["primary"]?.boolValue)
    }

    static func parseRows(_ r: [JSONValue]) throws -> [[String]] {
        guard r.count <= WidgetLimits.rowsPerTable else { throw ControlError("Too many rows (limit \(WidgetLimits.rowsPerTable))") }
        return r.map { row in (row.arrayValue ?? []).map { cell in
            switch cell {
            case .string(let s): return s
            case .null: return ""
            default: return cell.compactString
            }
        } }
    }
}

public enum WidgetTime {
    public static func parse(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s)
    }

    /// "3h 12m", "14m", "40s": how long ago, for a metric's `since`.
    public static func age(from start: Date, now: Date = Date()) -> String {
        let s = Swift.max(0, Int(now.timeIntervalSince(start)))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m" }
        if s < 86_400 { return "\(s / 3600)h \((s % 3600) / 60)m" }
        return "\(s / 86_400)d \((s % 86_400) / 3600)h"
    }
}

public extension WidgetSummary {
    /// Read `summary` from tool input: a string, or an object with text and tone. Empty text means "clear it".
    static func parse(_ v: JSONValue?) throws -> WidgetSummary? {
        guard let v, !v.isNull else { return nil }
        let text: String, tone: String?
        if let s = v.stringValue {
            (text, tone) = (s, nil)
        } else if let t = v["text"]?.stringValue {
            (text, tone) = (t, v["tone"]?.stringValue)
        } else {
            throw ControlError("summary must be text, or an object with text and tone")
        }
        guard text.count <= 60 else { throw ControlError("summary is too long (limit 60 characters)") }
        if let tone, !["ok", "warn", "error"].contains(tone) { throw ControlError("summary tone must be ok, warn or error") }
        return WidgetSummary(text: text, tone: tone)
    }
}

public extension ToolCallState {
    /// The widget an agent put inline in the chat with `widget_show`, read back from the call's own input
    /// (so it also shows after a resume). Nil for other tools, and for input that doesn't validate or is still arriving.
    var inlineWidget: AgentWidget? {
        guard let name = toolName, name.hasSuffix("dashy__widget_show"), let raw = rawInput else { return nil }
        return try? AgentWidget.parse(id: "inline", title: raw["title"]?.stringValue, blocks: raw["blocks"])
    }
}

public extension AgentWidget {
    static func parse(id: String, title: String?, blocks: JSONValue?, summary: JSONValue? = nil, pin: Bool? = nil, ttlMinutes: Int? = nil) throws -> AgentWidget {
        let id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, id.count <= 80 else { throw ControlError("Widget id must be 1 to 80 characters") }
        guard let list = blocks?.arrayValue, !list.isEmpty else { throw ControlError("A widget needs at least one block") }
        guard list.count <= WidgetLimits.blocksPerWidget else { throw ControlError("Too many blocks (limit \(WidgetLimits.blocksPerWidget))") }
        var w = AgentWidget(id: id, title: title, blocks: try list.map(WidgetBlock.parse), updatedAt: Date())
        try w.checkBlockIds()
        w.summary = try WidgetSummary.parse(summary).flatMap { $0.text.isEmpty ? nil : $0 }
        w.pin = pin == true ? true : nil
        w.expiresAt = try Self.expiry(ttlMinutes)
        return w
    }

    static func expiry(_ ttlMinutes: Int?) throws -> Date? {
        guard let m = ttlMinutes, m != 0 else { return nil }
        guard (1...WidgetLimits.ttlMinutes).contains(m) else { throw ControlError("ttl_minutes must be 1 to \(WidgetLimits.ttlMinutes) (0 clears it)") }
        return Date().addingTimeInterval(Double(m) * 60)
    }

    func checkBlockIds() throws {
        let ids = blocks.compactMap(\.id)
        if Set(ids).count != ids.count { throw ControlError("Block ids must be unique within a widget") }
    }

    var isPinned: Bool { pin == true }
    func isExpired(_ now: Date = Date()) -> Bool { expiresAt.map { $0 <= now } ?? false }

    /// The header line: what the agent set, else the first callout, progress, metric, steps or checklist.
    var effectiveSummary: WidgetSummary? {
        if let summary, !summary.text.isEmpty { return summary }
        for b in blocks {
            switch b.type {
            case "callout": return WidgetSummary(text: b.text ?? "", tone: b.tone ?? "warn")
            case "progress":
                let pct = "\(Int(((b.fraction ?? 0) * 100).rounded()))%"
                return WidgetSummary(text: [b.label, pct].compactMap { $0 }.joined(separator: " "), tone: b.tone)
            case "metric": return WidgetSummary(text: [b.label, b.value].compactMap { $0 }.joined(separator: " "), tone: b.tone)
            case "steps":
                let states = (b.items ?? []).map { WidgetState.classify($0.state) }
                let done = states.filter { $0 == .done }.count
                return WidgetSummary(text: "\(done)/\(states.count) done", tone: states.contains(.failed) ? "error" : nil)
            case "checklist":
                let items = b.items ?? []
                return WidgetSummary(text: "\(items.filter { $0.done == true }.count)/\(items.count) done", tone: nil)
            default: continue
            }
        }
        return nil
    }

    /// What reads badly in a narrow pane. Returned to the agent after widget_set and widget_patch so it can shorten them.
    var lint: [String] {
        var out: [String] = []
        if blocks.count > 4 { out.append("\(blocks.count) blocks: the pane is narrow, aim for 4 or fewer (or split into two widgets).") }
        for (i, b) in blocks.enumerated() {
            if ["table", "compare"].contains(b.type) {
                if (b.columns?.count ?? 0) > 3 { out.append("Block \(i) (\(b.type)) has \(b.columns?.count ?? 0) columns: use 3 or fewer.") }
                let long = (b.rows ?? []).flatMap { $0 }.filter { $0.count > 16 }
                if let first = long.first { out.append("Block \(i) (\(b.type)) has \(long.count) cells over 16 characters (\"\(first.prefix(20))\"): shorten them.") }
            }
            if b.type == "markdown", (b.text?.count ?? 0) > 300 { out.append("Block \(i) (markdown) is over 300 characters: keep it to a line or two, or use show_file.") }
            if b.type == "code", (b.text?.split(separator: "\n").count ?? 0) > 4 { out.append("Block \(i) (code) is over 4 lines: use show_file for long output.") }
        }
        return Array(out.prefix(4))
    }

    /// Apply one edit to the blocks.
    mutating func apply(_ e: WidgetEdit) throws {
        let count = blocks.count
        var target: Int?
        if let bid = e.blockId {
            guard let i = blocks.firstIndex(where: { $0.id == bid }) else { throw ControlError("No block with id \"\(bid)\"") }
            target = i
        } else {
            target = e.index
        }
        guard let i = target else { throw ControlError("Each edit needs a block id or an index") }
        func tableBlock() throws -> Int {
            guard blocks.indices.contains(i), ["table", "compare"].contains(blocks[i].type) else {
                throw ControlError("Block \(i) is not a table or compare block")
            }
            return i
        }
        if e.remove {
            guard blocks.indices.contains(i) else { throw ControlError("Block index \(i) is out of range (widget has \(count) blocks)") }
            guard count > 1 else { throw ControlError("A widget needs at least one block; use widget_remove to delete it") }
            blocks.remove(at: i)
        } else if let rows = e.addRows {
            let t = try tableBlock()
            let all = (blocks[t].rows ?? []) + rows
            guard all.count <= WidgetLimits.rowsPerTable else { throw ControlError("Too many rows (limit \(WidgetLimits.rowsPerTable))") }
            blocks[t].rows = all
        } else if let u = e.updateRow {
            let t = try tableBlock()
            var all = blocks[t].rows ?? []
            if let r = all.firstIndex(where: { $0.first == u.match }) {
                all[r] = u.cells
            } else {
                guard all.count < WidgetLimits.rowsPerTable else { throw ControlError("Too many rows (limit \(WidgetLimits.rowsPerTable))") }
                all.append(u.cells)
            }
            blocks[t].rows = all
        } else if let lines = e.addLines {
            guard blocks.indices.contains(i), blocks[i].type == "log" else { throw ControlError("Block \(i) is not a log block") }
            blocks[i].lines = Array(((blocks[i].lines ?? []) + lines).suffix(WidgetLimits.logLines))
        } else if let block = e.block {
            if e.insert {
                guard (0...count).contains(i) else { throw ControlError("Block index \(i) is out of range (widget has \(count) blocks)") }
                guard count < WidgetLimits.blocksPerWidget else { throw ControlError("Too many blocks (limit \(WidgetLimits.blocksPerWidget))") }
                blocks.insert(block, at: i)
            } else if i == count {
                guard count < WidgetLimits.blocksPerWidget else { throw ControlError("Too many blocks (limit \(WidgetLimits.blocksPerWidget))") }
                blocks.append(block)
            } else if blocks.indices.contains(i) {
                var b = block
                if b.id == nil { b.id = blocks[i].id }
                blocks[i] = b
            } else {
                throw ControlError("Block index \(i) is out of range (widget has \(count) blocks)")
            }
        } else {
            throw ControlError("An edit needs a block, remove, add_rows, update_row or add_lines")
        }
        try checkBlockIds()
    }
}

public extension WidgetEdit {
    static func parse(_ e: JSONValue) throws -> WidgetEdit {
        var edit = WidgetEdit()
        edit.index = e["index"]?.intValue
        edit.blockId = e["id"]?.stringValue
        if let b = e["block"], !b.isNull { edit.block = try WidgetBlock.parse(b) }
        edit.remove = e["remove"]?.boolValue ?? false
        edit.insert = e["insert"]?.boolValue ?? false
        if let r = e["add_rows"]?.arrayValue { edit.addRows = try WidgetBlock.parseRows(r) }
        if let l = e["add_lines"]?.arrayValue { edit.addLines = l.map { $0.stringValue ?? $0.compactString } }
        if let u = e["update_row"], let m = u["match"]?.stringValue, let row = u["row"]?.arrayValue {
            edit.updateRow = (m, try WidgetBlock.parseRows([.array(row)])[0])
        } else if e["update_row"] != nil {
            throw ControlError("update_row needs match (the first cell of the row) and row (all its cells)")
        }
        guard edit.index != nil || edit.blockId != nil else { throw ControlError("Each edit needs a block id or an index") }
        return edit
    }
}

public extension AgentRecord {
    /// Widgets that haven't expired.
    var liveWidgets: [AgentWidget] { (widgets ?? []).filter { !$0.isExpired() } }

    /// Pinned first, then the order they were first put up in (newest first); a patch never moves a card.
    var orderedWidgets: [AgentWidget] {
        let live = liveWidgets
        return live.filter(\.isPinned) + live.filter { !$0.isPinned }
    }

    /// The user's choice, else open for pinned widgets and the most recently changed one.
    func isWidgetOpen(_ w: AgentWidget) -> Bool {
        if let open = w.open { return open }
        if w.isPinned { return true }
        return liveWidgets.max(by: { $0.updatedAt < $1.updatedAt })?.id == w.id
    }

    /// One line for the Overview card: the first open callout, else a pinned widget's summary.
    var widgetHighlight: (text: String, tone: String?, callout: Bool)? {
        for w in orderedWidgets {
            if let c = w.blocks.first(where: { $0.type == "callout" }), let t = c.text { return (t, c.tone ?? "warn", true) }
        }
        if let w = orderedWidgets.first(where: \.isPinned), let s = w.effectiveSummary {
            return ("\(w.title ?? w.id): \(s.text)", s.tone, false)
        }
        return nil
    }
}

@MainActor
public extension AgentSession {
    /// The status line to show now: while the agent works, or until cleared when it asked to keep it.
    var visibleStatus: AgentStatusLine? {
        guard let s = record.statusLine, s.keep || isWorking else { return nil }
        return s
    }
}

/// Markdown checkbox lines ("- [ ] text", "- [x] text") inside a markdown block. A tick rewrites the line in the
/// block's text, so it persists per block and per line and widget_list sees it without a second store.
public enum WidgetMarkdown {
    public enum Segment: Equatable, Sendable {
        /// Consecutive non-checkbox lines, joined back with newlines.
        case text(String)
        /// A checkbox line: its index among the block's lines, whether it is ticked and the text after the box.
        case check(line: Int, done: Bool, text: String)
    }

    /// The box at the start of a line: (done, text after it), or nil for any other line.
    static func box(_ line: Substring) -> (done: Bool, text: String)? {
        let t = line.drop { $0 == " " || $0 == "\t" }
        guard let m = ["- [ ] ", "- [x] ", "- [X] ", "* [ ] ", "* [x] ", "* [X] "].first(where: { t.hasPrefix($0) }) else { return nil }
        return (m.dropFirst(3).first != " ", String(t.dropFirst(m.count)))
    }

    public static func segments(_ text: String) -> [Segment] {
        var out: [Segment] = []
        var run: [Substring] = []
        func flush() { if !run.isEmpty { out.append(.text(run.joined(separator: "\n"))); run = [] } }
        for (n, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            if let b = box(line) { flush(); out.append(.check(line: n, done: b.done, text: b.text)) } else { run.append(line) }
        }
        flush()
        return out
    }

    /// The text with the checkbox on `line` flipped, or nil when that line has no checkbox.
    public static func toggling(_ text: String, line: Int) -> (text: String, label: String, done: Bool)? {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.indices.contains(line), let b = box(Substring(lines[line])),
              let r = lines[line].range(of: b.done ? "[x]" : "[ ]", options: .caseInsensitive) else { return nil }
        lines[line].replaceSubrange(r, with: b.done ? "[ ]" : "[x]")
        return (lines.joined(separator: "\n"), b.text, !b.done)
    }
}
