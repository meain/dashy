import Foundation

/// A row in a checklist or links block.
public struct WidgetItem: Codable, Sendable, Hashable {
    public var text: String
    public var done: Bool?
    public var url: String?
    public var note: String?
}

/// A button in a widget. Clicking sends `action` to the agent as a message.
public struct WidgetButton: Codable, Sendable, Hashable {
    public var label: String
    public var action: String
}

/// One piece of a widget. `type` decides which fields matter:
/// markdown (text), progress (label, fraction, detail), metric (label, value, detail, tone), checklist (items),
/// table (columns, rows), links (items), code (text), file (path, label), buttons (buttons).
public struct WidgetBlock: Codable, Sendable, Hashable {
    public var type: String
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

    public static let types: Set<String> = ["markdown", "progress", "metric", "checklist", "table", "links", "code", "file", "buttons"]
}

public struct AgentWidget: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String?
    public var blocks: [WidgetBlock]
    public var updatedAt: Date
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
}

public extension WidgetBlock {
    /// Read a block from tool input. Strict about the type and the limits, forgiving about number-or-string values.
    static func parse(_ v: JSONValue) throws -> WidgetBlock {
        guard let type = v["type"]?.stringValue, types.contains(type) else {
            throw ControlError("Block type must be one of: \(types.sorted().joined(separator: ", "))")
        }
        func str(_ k: String, max: Int = WidgetLimits.textLength) throws -> String? {
            guard let x = v[k], !x.isNull else { return nil }
            let s: String
            switch x {
            case .string(let t): s = t
            case .int(let i): s = String(i)
            case .double(let d): s = d == d.rounded() ? String(Int(d)) : String(d)
            case .bool(let b): s = String(b)
            default: throw ControlError("\(k) must be text")
            }
            guard s.count <= max else { throw ControlError("\(k) is too long (limit \(max) characters)") }
            return s
        }
        var b = WidgetBlock(type: type)
        b.text = try str("text")
        b.label = try str("label", max: 200)
        b.detail = try str("detail", max: 500)
        b.path = try str("path", max: 1000)
        if let t = try str("tone", max: 10) {
            guard ["ok", "warn", "error"].contains(t) else { throw ControlError("tone must be ok, warn or error") }
            b.tone = t
        }
        if type == "progress" {
            guard let f = v["value"]?.doubleValue else { throw ControlError("progress needs a numeric value from 0 to 1") }
            b.fraction = min(1, max(0, f))
        } else {
            b.value = try str("value", max: 200)
        }
        if let a = v["items"]?.arrayValue {
            guard a.count <= WidgetLimits.itemsPerList else { throw ControlError("Too many items (limit \(WidgetLimits.itemsPerList))") }
            b.items = try a.map { i in
                if let s = i.stringValue { return WidgetItem(text: s) }
                guard let text = i["text"]?.stringValue ?? i["title"]?.stringValue else { throw ControlError("Each item needs text") }
                return WidgetItem(text: text, done: i["done"]?.boolValue, url: i["url"]?.stringValue, note: i["note"]?.stringValue)
            }
        }
        if let c = v["columns"]?.arrayValue { b.columns = c.map { $0.stringValue ?? "" } }
        if let r = v["rows"]?.arrayValue {
            guard r.count <= WidgetLimits.rowsPerTable else { throw ControlError("Too many rows (limit \(WidgetLimits.rowsPerTable))") }
            b.rows = r.map { row in (row.arrayValue ?? []).map { cell in
                switch cell {
                case .string(let s): return s
                case .null: return ""
                default: return cell.compactString
                }
            } }
        }
        if let a = v["buttons"]?.arrayValue {
            guard a.count <= WidgetLimits.buttonsPerBlock else { throw ControlError("Too many buttons (limit \(WidgetLimits.buttonsPerBlock))") }
            b.buttons = try a.map { i in
                guard let l = i["label"]?.stringValue, let act = i["action"]?.stringValue, !l.isEmpty, !act.isEmpty else {
                    throw ControlError("A button needs a label and an action (the message it sends)")
                }
                return WidgetButton(label: l, action: act)
            }
        }
        switch type {
        case "markdown", "code": guard b.text?.isEmpty == false else { throw ControlError("\(type) needs text") }
        case "checklist", "links": guard b.items?.isEmpty == false else { throw ControlError("\(type) needs items") }
        case "table": guard b.columns?.isEmpty == false else { throw ControlError("table needs columns") }
        case "buttons": guard b.buttons?.isEmpty == false else { throw ControlError("buttons needs at least one button") }
        case "file": guard b.path?.isEmpty == false else { throw ControlError("file needs a path") }
        case "metric": guard b.value?.isEmpty == false else { throw ControlError("metric needs a value") }
        default: break
        }
        return b
    }
}

public extension AgentWidget {
    static func parse(id: String, title: String?, blocks: JSONValue?) throws -> AgentWidget {
        let id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, id.count <= 80 else { throw ControlError("Widget id must be 1 to 80 characters") }
        guard let list = blocks?.arrayValue, !list.isEmpty else { throw ControlError("A widget needs at least one block") }
        guard list.count <= WidgetLimits.blocksPerWidget else { throw ControlError("Too many blocks (limit \(WidgetLimits.blocksPerWidget))") }
        return AgentWidget(id: id, title: title, blocks: try list.map(WidgetBlock.parse), updatedAt: Date())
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
