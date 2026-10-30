import Foundation

/// Commands behind the `dashy` MCP tools. They act on one agent (`agent` is its id) and are small on
/// purpose: an agent can show things and set its own status, nothing that grants permissions or deletes.
extension ControlHandler {
    func agentToolCommand(_ cmd: String, _ args: JSONValue) throws -> JSONValue? {
        switch cmd {
        case "whoami":
            let s = try resolve(args)
            var o = summary(s).objectValue ?? [:]
            o["widgets"] = .int(s.record.widgets?.count ?? 0)
            return .object(o)
        case "status":
            let s = try resolve(args)
            store.setStatus(s, text: args["text"]?.stringValue, progress: args["progress"]?.doubleValue, keep: args["keep"]?.boolValue ?? false)
            return ["ok": true]
        case "notify":
            let s = try resolve(args)
            guard let body = args["body"]?.stringValue, !body.isEmpty else { throw ControlError("notify needs a body") }
            let level = ["info", "warn", "error"].contains(args["level"]?.stringValue ?? "") ? args["level"]!.stringValue! : "info"
            store.onNotify?(s, String((args["title"]?.stringValue ?? s.title).prefix(120)), String(body.prefix(400)), level)
            return ["ok": true]
        case "open":
            let s = try resolve(args)
            let target = args["target"]?.stringValue ?? "agent"
            guard ["agent", "thread", "widgets", "files", "review"].contains(target) else {
                throw ControlError("target must be agent, thread, widgets, files or review")
            }
            store.onOpen?(s, target)
            return ["ok": true]
        case "widget.set":
            let s = try resolve(args)
            let w = try AgentWidget.parse(id: args["id"]?.stringValue ?? "", title: args["title"]?.stringValue, blocks: args["blocks"])
            try store.setWidget(s, w)
            return ["id": .string(w.id), "blocks": .int(w.blocks.count)]
        case "widget.patch":
            let s = try resolve(args)
            guard let id = args["id"]?.stringValue else { throw ControlError("Missing widget id") }
            let edits = try (args["blocks"]?.arrayValue ?? []).map { e -> (Int, WidgetBlock) in
                guard let i = e["index"]?.intValue, let b = e["block"] else { throw ControlError("Each edit needs an index and a block") }
                return (i, try WidgetBlock.parse(b))
            }
            guard !edits.isEmpty || args["title"]?.stringValue != nil else { throw ControlError("Nothing to change: pass blocks or a title") }
            try store.patchWidget(s, id: id, title: args["title"]?.stringValue, blocks: edits)
            return ["id": .string(id)]
        case "widget.rm":
            let s = try resolve(args)
            guard let id = args["id"]?.stringValue else { throw ControlError("Missing widget id") }
            guard store.removeWidget(s, id: id) else { throw ControlError("No widget \"\(id)\"") }
            return ["removed": .string(id)]
        case "widget.ls":
            let s = try resolve(args)
            return .array((s.record.widgets ?? []).map { w in
                ["id": .string(w.id), "title": .string(w.title ?? ""), "blocks": .int(w.blocks.count),
                 "types": .array(w.blocks.map { .string($0.type) })]
            })
        case "file.show":
            let s = try resolve(args)
            guard let raw = args["path"]?.stringValue, !raw.isEmpty else { throw ControlError("Missing path") }
            let expanded = (raw as NSString).expandingTildeInPath
            let path = URL(fileURLWithPath: expanded, relativeTo: URL(fileURLWithPath: s.record.cwd)).standardized.path
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else {
                throw ControlError("No file at \(path)")
            }
            var block = WidgetBlock(type: "file")
            block.path = path
            block.label = args["title"]?.stringValue
            let w = AgentWidget(id: "file:\(path)", title: args["title"]?.stringValue ?? URL(fileURLWithPath: path).lastPathComponent,
                                blocks: [block], updatedAt: Date())
            try store.setWidget(s, w)
            if args["focus"]?.boolValue ?? true { store.onOpen?(s, "widgets") }
            return ["id": .string(w.id)]
        default:
            return nil
        }
    }
}
