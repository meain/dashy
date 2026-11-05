import Foundation

/// One compaction of an agent's conversation, kept so it can be undone. The compaction happens inside the
/// session (Claude Code appends a boundary to its log and hides the older messages from the model), so the
/// older messages are still in that session's log. Undo forks them back into a new session.
public struct CompactionMark: Codable, Sendable, Hashable, Identifiable {
    public enum Trigger: String, Codable, Sendable {
        /// Dashy compacted an idle agent just before its prompt cache expired.
        case idle
        /// The user asked for it (`/compact`, a button, `dashy-cli compact`).
        case manual
        /// Claude Code compacted because the context was full.
        case auto
    }

    /// The adapter's compaction id.
    public var id: String
    public var at: Date
    public var trigger: Trigger
    /// The session that was compacted. It keeps the boundary, so redo loads it again.
    public var sessionId: String
    /// The last agent message before the compaction. Undo forks the session here.
    public var lastMessageId: String?
    public var tokensBefore: Int?
    public var tokensAfter: Int?
    public var summary: String?
    /// Set by undo: the session that holds the restored history.
    public var restoredSessionId: String?
    /// The agent's turn count when it was restored, so redo is only offered until the next message.
    public var restoredAtTurn: Int?

    public init(id: String, at: Date = Date(), trigger: Trigger, sessionId: String, lastMessageId: String?,
                tokensBefore: Int? = nil)
    {
        self.id = id
        self.at = at
        self.trigger = trigger
        self.sessionId = sessionId
        self.lastMessageId = lastMessageId
        self.tokensBefore = tokensBefore
    }

    public var isRestored: Bool { restoredSessionId != nil }
    /// Undo needs a message to fork at. Compactions seen before Dashy tracked them have none.
    public var canUndo: Bool { lastMessageId != nil && !isRestored }

    public var triggerLabel: String {
        switch trigger {
        case .idle: return "while idle"
        case .manual: return "manually"
        case .auto: return "automatically"
        }
    }
}

/// Text helpers for compaction.
public enum CompactionText {
    /// Claude Code opens the message that carries the summary after a compaction with this sentence.
    static let continuationOpening = "This session is being continued from a previous conversation"

    public static func isContinuation(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(continuationOpening)
    }

    /// The summary inside Claude Code's continuation message, without the framing sentences.
    public static func summary(fromContinuation text: String) -> String {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = body.range(of: "Summary:") { body = String(body[r.upperBound...]) }
        for trailer in ["If you need specific details from before compaction", "Please continue the conversation from where"] {
            if let r = body.range(of: trailer) { body = String(body[..<r.lowerBound]) }
        }
        return body.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 152_300 -> "152K", 1_240_000 -> "1.2M".
    public static func tokens(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        if n >= 1000 { return "\(Int((Double(n) / 1000).rounded()))K" }
        return "\(n)"
    }

    /// "152K → 13K", or just the first number while the second isn't known yet.
    public static func sizes(before: Int?, after: Int?) -> String? {
        switch (before, after) {
        case let (b?, a?): return "\(tokens(b)) → \(tokens(a))"
        case let (b?, nil): return tokens(b)
        default: return nil
        }
    }

    /// The first text of a compaction summary update: a list of content blocks, or a plain string.
    static func summaryText(_ v: JSONValue?) -> String? {
        if let s = v?.stringValue, !s.isEmpty { return s }
        let parts = (v?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }
}
