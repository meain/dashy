import Foundation

/// The message board behind the `board_*` tools, and `archive_when_done`. Posting and archiving are two
/// separate calls on purpose: an agent decides for itself whether to go away after it has posted.
extension ControlHandler {
    func boardCommand(_ cmd: String, _ args: JSONValue) throws -> JSONValue? {
        let iso = ISO8601DateFormatter()
        func line(_ e: BoardEntry) -> JSONValue {
            ["id": .string(e.shortId), "title": .string(e.title), "summary": .string(e.summary), "kind": .string(e.kind),
             "key": e.key.map { .string($0) } ?? .null, "source": .string(e.agentTitle),
             "status": .string(e.done ? "done" : e.unread ? "unread" : "read"), "replies": .int(e.replies.count),
             "posted": .string(iso.string(from: e.createdAt))]
        }
        func entry() throws -> BoardEntry {
            guard let ref = args["id"]?.stringValue, !ref.isEmpty else { throw ControlError("Missing board entry id") }
            guard let e = store.boardEntry(ref) else { throw ControlError("No board entry \"\(ref)\". board_list shows ids.") }
            return e
        }
        switch cmd {
        case "archive.later":
            let s = try resolve(args)
            store.onArchiveWhenDone?(s)
            return ["ok": true, "note": "You will be archived when this turn ends. Sending you a message cancels it."]
        case "board.post":
            let s = try resolve(args)
            guard let title = args["title"]?.stringValue else { throw ControlError("board_post needs a title") }
            guard let body = args["body"]?.stringValue else { throw ControlError("board_post needs a body") }
            let links = (args["links"]?.arrayValue ?? []).compactMap(\.stringValue)
            let buttons: [BoardButton] = try (args["buttons"]?.arrayValue ?? []).map {
                guard let label = $0["label"]?.stringValue, !label.isEmpty, let text = $0["text"]?.stringValue, !text.isEmpty else {
                    throw ControlError("A button needs a label and the text to send")
                }
                return BoardButton(label: String(label.prefix(30)), text: text)
            }
            let (e, warnings) = try store.postBoard(from: s, title: title, summary: args["summary"]?.stringValue, body: body, kind: args["kind"]?.stringValue,
                                                    key: args["key"]?.stringValue, links: links, buttons: buttons,
                                                    ttlDays: args["ttl_days"]?.doubleValue)
            if e.kind == "alert" { store.onNotify?(s, String(e.title.prefix(120)), String(e.summary.prefix(400)), "warn") }
            var o: JSONValue = ["id": .string(e.shortId)]
            if !warnings.isEmpty { o = o.setting("warnings", .array(warnings.map { .string($0) })) }
            return o
        case "board.update":
            let s = try resolve(args)
            let buttons: [BoardButton]? = try args["buttons"]?.arrayValue.map {
                try $0.map {
                    guard let label = $0["label"]?.stringValue, !label.isEmpty, let text = $0["text"]?.stringValue, !text.isEmpty else {
                        throw ControlError("A button needs a label and the text to send")
                    }
                    return BoardButton(label: String(label.prefix(30)), text: text)
                }
            }
            let (e, warnings) = try store.updateBoard(args["id"]?.stringValue ?? "", from: s, title: args["title"]?.stringValue, summary: args["summary"]?.stringValue,
                                                      body: args["body"]?.stringValue, kind: args["kind"]?.stringValue,
                                                      links: args["links"]?.arrayValue?.compactMap(\.stringValue), buttons: buttons,
                                                      ttlDays: args["ttl_days"]?.doubleValue)
            var o: JSONValue = ["id": .string(e.shortId), "replies": .int(e.replies.count)]
            if !warnings.isEmpty { o = o.setting("warnings", .array(warnings.map { .string($0) })) }
            return o
        case "board.reply":
            let s = try resolve(args)
            let e = try store.replyBoard(args["id"]?.stringValue ?? "", from: s, text: args["text"]?.stringValue ?? "")
            return ["id": .string(e.shortId), "replies": .int(e.replies.count)]
        case "board.ls":
            // From an agent: its own source (itself, or its schedule) unless `all`. Without an agent: everything.
            let mine = (try? resolve(args)).flatMap { s in (args["all"]?.boolValue ?? false) ? nil : s }
            let status = args["status"]?.stringValue
            let limit = min(50, max(1, args["limit"]?.intValue ?? 20))
            let list = store.boardSorted.filter { e in
                (mine.map { store.isOwn(e, $0) } ?? true) && (status == nil || (e.done ? "done" : e.unread ? "unread" : "read") == status)
            }
            return .array(list.prefix(limit).map(line))
        case "board.read":
            let e = try entry()
            var o = line(e).objectValue ?? [:]
            o["body"] = .string(e.body)
            o["links"] = .array(e.links.map { .string($0) })
            o["buttons"] = .array(e.buttons.map { ["label": .string($0.label), "text": .string($0.text)] })
            o["poster"] = .string(store.agent(e.agentId) != nil ? "live" : store.archived.contains { $0.id == e.agentId } ? "archived" : "gone")
            o["thread"] = .array(e.replies.map { ["author": .string($0.isUser ? "user" : "agent"), "text": .string($0.text), "date": .string(iso.string(from: $0.date))] })
            return .object(o)
        case "board.rm":
            let s = try resolve(args)
            try store.retractBoard(args["id"]?.stringValue ?? "", from: s)
            return ["ok": true]
        // The user's side (`dashy-cli board`): reply, mark, delete and fork. No agent argument.
        case "board.say":
            let e = try entry()
            guard let text = args["text"]?.stringValue, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ControlError("board reply needs text") }
            if let err = store.replyToBoard(e.id, text: text) { throw ControlError(err) }
            return ["id": .string(e.shortId), "title": .string(e.title), "woke": .string(store.agent(e.agentId) != nil ? "agent" : "new agent")]
        case "board.mark":
            let e = try entry()
            store.markBoard(e.id, unread: args["unread"]?.boolValue, done: args["done"]?.boolValue)
            return ["id": .string(e.shortId), "title": .string(e.title)]
        case "board.delete":
            let e = try entry()
            store.removeBoard(e.id)
            return ["deleted": .string(e.title), "id": .string(e.shortId)]
        case "board.fork":
            let e = try entry()
            store.startFollowUp(e, text: args["text"]?.stringValue)
            return ["id": .string(e.shortId), "title": .string(e.title)]
        default:
            return nil
        }
    }
}
