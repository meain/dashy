import Foundation

/// Limits for the message board, in one place so the tool descriptions and the checks agree.
public enum BoardLimits {
    public static let entries = 2000
    public static let textLength = 20_000
    public static let titleLength = 120
    public static let summaryLength = 140
    public static let repliesPerEntry = 50
    public static let postsPerAgentPerDay = 12
    public static let buttons = 3
    public static let links = 10
    /// How long a plain "fyi" post stays when the agent gives no `ttl_days`.
    public static let fyiDays = 14
    public static let kinds = ["fyi", "result", "decision", "alert"]
}

/// One reply in an entry's thread: from the user, or from the agent that posted (or one it was handed the id of).
public struct BoardReply: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    /// "user" or "agent".
    public var author: String
    /// The title of the agent that wrote it, for agent replies.
    public var agentTitle: String?
    public var text: String
    public var date: Date

    public init(author: String, agentTitle: String? = nil, text: String, date: Date = Date()) {
        id = UUID()
        self.author = author
        self.agentTitle = agentTitle
        self.text = text
        self.date = date
    }

    public var isUser: Bool { author == "user" }
}

/// A button on a decision entry. Pressing it sends `text` to the agent as a reply.
public struct BoardButton: Codable, Sendable, Hashable {
    public var label: String
    public var text: String
    public init(label: String, text: String) {
        self.label = label
        self.text = text
    }
}

/// Something a background agent posted for the user to read later. Entries outlive the agent that wrote
/// them (the title is a snapshot), so a feed isn't emptied when an archived agent is deleted.
public struct BoardEntry: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var agentId: UUID
    public var agentTitle: String
    public var scheduleId: UUID?
    /// The project the agent ran in, so a follow-up can start there if the agent is gone.
    public var projectPath: String
    /// A new post with the same key from the same source replaces this one.
    public var key: String?
    /// fyi, result, decision or alert.
    public var kind: String
    public var title: String
    public var summary: String
    /// Markdown.
    public var body: String
    public var links: [String]
    public var buttons: [BoardButton]
    public var createdAt: Date
    public var updatedAt: Date
    public var expiresAt: Date?
    /// New, or has a reply the user hasn't seen.
    public var unread: Bool
    public var done: Bool
    public var replies: [BoardReply]

    public init(agentId: UUID, agentTitle: String, scheduleId: UUID?, projectPath: String, key: String?, kind: String, title: String,
                summary: String, body: String, links: [String] = [], buttons: [BoardButton] = [], expiresAt: Date? = nil, now: Date = Date())
    {
        id = UUID()
        self.agentId = agentId
        self.agentTitle = agentTitle
        self.scheduleId = scheduleId
        self.projectPath = projectPath
        self.key = key
        self.kind = kind
        self.title = title
        self.summary = summary
        self.body = body
        self.links = links
        self.buttons = buttons
        createdAt = now
        updatedAt = now
        self.expiresAt = expiresAt
        unread = true
        done = false
        replies = []
    }

    /// The 8 characters an agent or the prompt refers to it by.
    public var shortId: String { String(id.uuidString.prefix(8)).lowercased() }

    public func isExpired(_ now: Date = Date()) -> Bool { expiresAt.map { $0 <= now } ?? false }

    /// The latest activity: the last reply, or the post itself.
    public var lastActivity: Date { replies.last?.date ?? updatedAt }
}

extension AgentStore {
    /// Entries the user hasn't read yet (done ones don't count).
    public var unreadBoardCount: Int { board.filter { $0.unread && !$0.done }.count }

    /// Newest activity first.
    public var boardSorted: [BoardEntry] { board.sorted { $0.lastActivity > $1.lastActivity } }

    /// An entry by its id, or by a unique prefix of 4+ characters.
    public func boardEntry(_ ref: String) -> BoardEntry? {
        let r = ref.trimmingCharacters(in: CharacterSet(charactersIn: "[] ")).lowercased()
        if let u = UUID(uuidString: r) { return board.first { $0.id == u } }
        guard r.count >= 4 else { return nil }
        let hits = board.filter { $0.id.uuidString.lowercased().hasPrefix(r) }
        return hits.count == 1 ? hits[0] : nil
    }

    /// Whether the entry came from the same source as this agent: the agent itself, or any run of its schedule.
    func isOwn(_ e: BoardEntry, _ s: AgentSession) -> Bool {
        e.agentId == s.id || (e.scheduleId != nil && e.scheduleId == s.scheduleId)
    }

    // MARK: Posting

    /// Add an entry for `s`. Returns it with anything that will read badly. A post with the same `key` from
    /// the same source replaces the older one.
    @discardableResult
    public func postBoard(from s: AgentSession, title rawTitle: String, summary rawSummary: String?, body rawBody: String, kind rawKind: String?,
                          key: String?, links: [String], buttons: [BoardButton], ttlDays: Double?, now: Date = Date()) throws -> (BoardEntry, [String])
    {
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = rawBody.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw ControlError("board_post needs a title") }
        guard title.count <= BoardLimits.titleLength else { throw ControlError("The title is limited to \(BoardLimits.titleLength) characters") }
        guard !body.isEmpty else { throw ControlError("board_post needs a body: the post must stand on its own, because the reader may never open this chat") }
        guard body.count <= BoardLimits.textLength else { throw ControlError("The body is limited to \(BoardLimits.textLength) characters; write the long version to a note and post the short one") }
        let kind = (rawKind ?? "fyi").lowercased()
        guard BoardLimits.kinds.contains(kind) else { throw ControlError("kind must be one of \(BoardLimits.kinds.joined(separator: ", "))") }
        guard buttons.count <= BoardLimits.buttons else { throw ControlError("At most \(BoardLimits.buttons) buttons") }
        guard links.count <= BoardLimits.links else { throw ControlError("At most \(BoardLimits.links) links") }
        let trimmedKey = key?.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80).description
        let dayAgo = now.addingTimeInterval(-86400)
        let recent = board.filter { $0.createdAt > dayAgo && isOwn($0, s) }.count
        guard recent < BoardLimits.postsPerAgentPerDay else {
            throw ControlError("This source already posted \(BoardLimits.postsPerAgentPerDay) times in 24 hours; fold this into one post with a key")
        }

        var warnings: [String] = []
        var summary = (rawSummary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if summary.isEmpty {
            summary = String(body.split(separator: "\n").first(where: { !$0.hasPrefix("#") }).map(String.init)?.prefix(BoardLimits.summaryLength) ?? "")
            warnings.append("No summary, so the first line of the body is shown in the list. Give a one-sentence summary.")
        } else if summary.count > BoardLimits.summaryLength {
            summary = String(summary.prefix(BoardLimits.summaryLength - 1)) + "…"
            warnings.append("The summary was cut to \(BoardLimits.summaryLength) characters; it is the only thing the list shows.")
        }
        if kind == "decision", buttons.isEmpty { warnings.append("A decision with no buttons: add up to \(BoardLimits.buttons) so the user can answer in one click.") }

        var expires: Date?
        if let d = ttlDays, d > 0 { expires = now.addingTimeInterval(d * 86400) } else if kind == "fyi" { expires = now.addingTimeInterval(Double(BoardLimits.fyiDays) * 86400) }
        var e = BoardEntry(agentId: s.id, agentTitle: s.title, scheduleId: s.scheduleId, projectPath: s.record.projectPath, key: (trimmedKey?.isEmpty ?? true) ? nil : trimmedKey,
                           kind: kind, title: title, summary: summary, body: body, links: links, buttons: buttons, expiresAt: expires, now: now)
        if let k = e.key, let old = board.first(where: { $0.key == k && $0.scheduleId == e.scheduleId && ($0.scheduleId != nil || $0.agentId == e.agentId) }) {
            e.createdAt = old.createdAt
            board.removeAll { $0.id == old.id }
        }
        board.append(e)
        pruneBoard(now: now)
        return (e, warnings)
    }

    /// Move expired entries, then the oldest finished or read ones past the cap, to the archive folder.
    /// They leave the list but their files are kept.
    func pruneBoard(now: Date = Date()) {
        let expired = board.filter { $0.isExpired(now) }
        if !expired.isEmpty {
            boardToArchive.formUnion(expired.map(\.id))
            board.removeAll { $0.isExpired(now) }
        }
        while board.count > BoardLimits.entries {
            let victim = board.filter(\.done).min { $0.lastActivity < $1.lastActivity }
                ?? board.filter { !$0.unread }.min { $0.lastActivity < $1.lastActivity }
                ?? board.min { $0.lastActivity < $1.lastActivity }
            guard let v = victim else { break }
            boardToArchive.insert(v.id)
            board.removeAll { $0.id == v.id }
        }
    }

    /// Mirror a change of `board` to its per-entry files: only entries that differ are rewritten, removed
    /// ones are deleted, and pruned ones (`boardToArchive`) are moved to the archive folder.
    func boardChanged(from old: [BoardEntry]) {
        guard !boardLoading, let files = boardFiles else { boardToArchive = []; return }
        let before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let after = Set(board.map(\.id))
        for e in board where before[e.id] != e { files.write(e) }
        for (id, e) in before where !after.contains(id) {
            if boardToArchive.contains(id) { files.archive(e) } else { files.remove(e) }
        }
        boardToArchive = []
    }

    /// An agent's reply in a thread. It makes the entry unread again.
    @discardableResult
    public func replyBoard(_ ref: String, from s: AgentSession, text raw: String) throws -> BoardEntry {
        guard let e = boardEntry(ref), let i = board.firstIndex(where: { $0.id == e.id }) else {
            throw ControlError("No board entry \"\(ref)\". board_list shows ids.")
        }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ControlError("board_reply needs text") }
        guard text.count <= BoardLimits.textLength else { throw ControlError("A reply is limited to \(BoardLimits.textLength) characters") }
        guard board[i].replies.count < BoardLimits.repliesPerEntry else { throw ControlError("This thread already has \(BoardLimits.repliesPerEntry) replies") }
        board[i].replies.append(BoardReply(author: "agent", agentTitle: s.title, text: text))
        board[i].unread = true
        if boardWakes[s.id] == e.id { boardWakes[s.id] = nil }
        return board[i]
    }

    /// Edit an entry the agent's source posted, in place: same id, thread and creation date. Only the given
    /// fields change. It becomes unread and not done again, so the user sees that it moved.
    @discardableResult
    public func updateBoard(_ ref: String, from s: AgentSession, title: String?, summary: String?, body: String?, kind: String?,
                            links: [String]?, buttons: [BoardButton]?, ttlDays: Double?, now: Date = Date()) throws -> (BoardEntry, [String])
    {
        guard let e = boardEntry(ref), let i = board.firstIndex(where: { $0.id == e.id }) else {
            throw ControlError("No board entry \"\(ref)\". board_list shows ids.")
        }
        guard isOwn(e, s) else { throw ControlError("That entry was posted by another agent") }
        var warnings: [String] = []
        var n = board[i]
        if let t = title?.trimmingCharacters(in: .whitespacesAndNewlines) {
            guard !t.isEmpty, t.count <= BoardLimits.titleLength else { throw ControlError("The title must be 1 to \(BoardLimits.titleLength) characters") }
            n.title = t
        }
        if let b = body?.trimmingCharacters(in: .whitespacesAndNewlines) {
            guard !b.isEmpty, b.count <= BoardLimits.textLength else { throw ControlError("The body must be 1 to \(BoardLimits.textLength) characters") }
            n.body = b
        }
        if var sm = summary?.trimmingCharacters(in: .whitespacesAndNewlines), !sm.isEmpty {
            if sm.count > BoardLimits.summaryLength {
                sm = String(sm.prefix(BoardLimits.summaryLength - 1)) + "…"
                warnings.append("The summary was cut to \(BoardLimits.summaryLength) characters; it is the only thing the list shows.")
            }
            n.summary = sm
        } else if body != nil, summary == nil {
            warnings.append("The body changed but not the summary: check the list line is still true.")
        }
        if let k = kind?.lowercased() {
            guard BoardLimits.kinds.contains(k) else { throw ControlError("kind must be one of \(BoardLimits.kinds.joined(separator: ", "))") }
            n.kind = k
        }
        if let links {
            guard links.count <= BoardLimits.links else { throw ControlError("At most \(BoardLimits.links) links") }
            n.links = links
        }
        if let buttons {
            guard buttons.count <= BoardLimits.buttons else { throw ControlError("At most \(BoardLimits.buttons) buttons") }
            n.buttons = buttons
        }
        if let d = ttlDays { n.expiresAt = d > 0 ? now.addingTimeInterval(d * 86400) : nil }
        n.updatedAt = now
        n.unread = true
        n.done = false
        board[i] = n
        return (n, warnings)
    }

    /// Withdraw an entry the agent's source posted.
    public func retractBoard(_ ref: String, from s: AgentSession) throws {
        guard let e = boardEntry(ref) else { throw ControlError("No board entry \"\(ref)\"") }
        guard isOwn(e, s) else { throw ControlError("That entry was posted by another agent") }
        board.removeAll { $0.id == e.id }
    }

    // MARK: Reading

    public func markBoard(_ id: UUID, unread: Bool? = nil, done: Bool? = nil) {
        guard let i = board.firstIndex(where: { $0.id == id }) else { return }
        if let unread, board[i].unread != unread { board[i].unread = unread }
        if let done, board[i].done != done { board[i].done = done }
    }

    public func removeBoard(_ id: UUID) { board.removeAll { $0.id == id } }

    /// The user ticked or unticked a "- [ ]" line in an entry's body. Nothing is sent to the agent.
    public func toggleBoardLine(_ id: UUID, line: Int) {
        guard let i = board.firstIndex(where: { $0.id == id }), let r = WidgetMarkdown.toggling(board[i].body, line: line) else { return }
        board[i].body = r.text
    }

    // MARK: User replies

    /// The user's reply: stored in the thread and sent to the agent that posted. An archived agent is brought
    /// back first; one that is gone gets a new agent in the same project with the entry as context. Returns
    /// an error message, or nil. Never waits for the agent.
    @discardableResult
    public func replyToBoard(_ id: UUID, text raw: String) -> String? {
        guard let i = board.firstIndex(where: { $0.id == id }) else { return "That entry is gone" }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        guard text.count <= BoardLimits.textLength else { return "A reply is limited to \(BoardLimits.textLength) characters" }
        guard board[i].replies.count < BoardLimits.repliesPerEntry else { return "This thread already has \(BoardLimits.repliesPerEntry) replies" }
        board[i].replies.append(BoardReply(author: "user", text: text))
        board[i].unread = false
        let e = board[i]
        if agent(e.agentId) == nil, archived.contains(where: { $0.id == e.agentId }) { unarchive(e.agentId) }
        if let s = agent(e.agentId) {
            boardWakes[s.id] = e.id
            send(Self.wakePrompt(e, text), to: s)
        } else {
            startFollowUp(e, text: text)
        }
        return nil
    }

    /// Start a new agent on this entry (the poster is gone, or the user wants a fresh one) with its thread as context.
    public func startFollowUp(_ e: BoardEntry, text: String?) {
        guard !e.projectPath.isEmpty else { lastError = "No project known for \"\(e.title)\", so it can't be followed up"; return }
        let prompt = Self.followUpPrompt(e, text: text)
        Task {
            let req = NewAgentRequest(prompt: prompt, projectPath: e.projectPath, title: "Re: \(e.title)")
            if let s = await create(req, keepSelection: true) { boardWakes[s.id] = e.id }
        }
    }

    /// The turn that answered a user's reply is over. If the agent never called `board_reply`, its last
    /// message becomes the reply, so the answer isn't lost in a chat the user may never open.
    public func boardTurnEnded(_ s: AgentSession) {
        guard let eid = boardWakes.removeValue(forKey: s.id), let i = board.firstIndex(where: { $0.id == eid }) else { return }
        guard let last = s.entries.last(where: { $0.kind == .agent }), !last.text.isEmpty else { return }
        board[i].replies.append(BoardReply(author: "agent", agentTitle: s.title, text: String(last.text.prefix(BoardLimits.textLength))))
        board[i].unread = true
    }

    static func thread(_ e: BoardEntry) -> String {
        e.replies.map { "\($0.isUser ? "User" : "You"): \($0.text)" }.joined(separator: "\n\n")
    }

    static func wakePrompt(_ e: BoardEntry, _ text: String) -> String {
        """
        The user replied on your board entry [\(e.shortId)] "\(e.title)":

        \(text)

        Answer with the board_reply tool (id \(e.shortId)) so the answer shows in the thread, not only here. \
        You may archive yourself afterwards with archive_when_done, or stay if there is more to do.
        """
    }

    static func followUpPrompt(_ e: BoardEntry, text: String?) -> String {
        var p = """
        A background agent (\(e.agentTitle)) posted this to the user's message board, and the user wants to follow up on it. \
        That agent is no longer around, so you continue from what it left.

        Title: \(e.title)

        \(e.body)
        """
        if !e.replies.isEmpty { p += "\n\nThread so far:\n\n\(thread(e))" }
        if let text, !text.isEmpty { p += "\n\nThe user now says:\n\n\(text)" }
        p += "\n\nAnswer with the board_reply tool (id \(e.shortId)) so the answer shows in the thread. You may archive yourself afterwards with archive_when_done."
        return p
    }
}
