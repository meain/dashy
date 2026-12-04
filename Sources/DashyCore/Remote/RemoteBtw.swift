import Foundation

/// /btw side questions from the phone. A question starts a throwaway fork on the Mac (the same `SideChat` the Mac
/// and `dashy-cli btw` use, saved on the agent so the Mac lists it under Past too) and returns at once: an
/// answer takes a while and a phone's commands are handled one at a time, so the phone polls `btw.get`.
extension RemoteJSON {
    static func sideChat(_ r: SideChatRecord, answering: Bool) -> JSONValue {
        let iso = ISO8601DateFormatter()
        return [
            "id": .string(r.id.uuidString), "title": .string(r.title), "createdAt": .string(iso.string(from: r.createdAt)),
            "updatedAt": .string(iso.string(from: r.updatedAt)), "answering": .bool(answering),
            "turns": .array(r.turns.map { t in
                var o: [String: JSONValue] = [
                    "question": .string(t.question), "answer": .string(t.answer), "askedAt": .string(iso.string(from: t.askedAt)),
                    "tools": .array(t.tools.map { x in
                        ["id": .string(x.id), "kind": .string(x.kind), "title": .string(x.title), "subject": .string(x.subject),
                         "failed": .bool(x.failed)]
                    }),
                ]
                if let e = t.error { o["error"] = .string(e) }
                return .object(o)
            }),
        ]
    }
}

@MainActor
extension RemoteHost {
    /// `btw {agent, text, chat?}` starts a question (a new chat, or a follow-up in `chat`); `btw.get {agent, chat}`
    /// reads a chat as it streams in; `btw.list {agent}` lists the agent's chats, newest first.
    func btw(_ cmd: String, _ s: AgentSession, _ args: JSONValue) throws -> JSONValue {
        let saved = s.record.sideChats ?? []
        func running(_ c: SideChat) -> JSONValue { RemoteJSON.sideChat(c.record, answering: true) }
        func chatId() throws -> UUID {
            guard let id = args["chat"]?.stringValue.flatMap(UUID.init(uuidString:)) else { throw ControlError("Missing chat") }
            return id
        }
        switch cmd {
        case "btw.list":
            let live = btwRuns.values.filter { $0.agentId == s.id }.sorted { $0.createdAt > $1.createdAt }
            let rest = saved.filter { btwRuns[$0.id] == nil }.map { RemoteJSON.sideChat($0, answering: false) }
            return ["chats": .array(live.map(running) + rest)]
        case "btw.get":
            let id = try chatId()
            if let c = btwRuns[id] { return ["chat": running(c)] }
            guard let r = saved.first(where: { $0.id == id }) else { throw ControlError("That side chat is gone") }
            return ["chat": RemoteJSON.sideChat(r, answering: false)]
        default:
            let q = (args["text"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !q.isEmpty else { throw ControlError("btw needs a question") }
            var record: SideChatRecord?
            if args["chat"]?.stringValue != nil {
                let id = try chatId()
                if btwRuns[id] != nil { throw ControlError("Still answering the last question") }
                guard let r = saved.first(where: { $0.id == id }) else { throw ControlError("That side chat is gone") }
                record = r
            }
            let chat = handler.store.makeSideChat(s, resuming: record)
            guard chat.canAsk else { throw ControlError("That side chat is full (\(SideChat.maxTurns) questions). Start a new one.") }
            chat.headless = true  // no card on the phone to answer a tool's approval on, as for `dashy-cli btw`
            btwRuns[chat.id] = chat
            Task { @MainActor [weak self, chat] in
                await chat.ask(q)
                chat.close()  // saves it on the agent
                self?.btwRuns[chat.id] = nil
            }
            // The turn is added when the task starts; the reply already carries it.
            var r = chat.record
            r.turns.append(SideTurnRecord(question: q, answer: "", askedAt: Date(), error: nil, tools: []))
            return ["chat": RemoteJSON.sideChat(r, answering: true)]
        }
    }
}
