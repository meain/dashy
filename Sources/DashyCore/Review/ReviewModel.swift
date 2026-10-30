import CryptoKit
import Foundation

/// Where a comment points. Paths are relative to `repoRoot`.
public struct CommentAnchor: Codable, Sendable, Hashable {
    /// The repository the path is relative to. Nil on comments made before reviews covered several repos:
    /// those belong to the agent's own directory.
    public var repoRoot: String?
    public var path: String
    public var startLine: Int
    public var endLine: Int
    /// The side of the diff the lines are on (new for added/context, old for removed lines).
    public var onOldSide: Bool
    /// jj change id / git sha when the comment was made on a commit in History; nil for working changes.
    public var change: String?
    /// The commit id the change had when the comment was written.
    public var commitId: String?
    public var changeSubject: String?
    /// The lines the comment was written against, quoted in the prompt and used to spot changes.
    public var quoted: [String]

    public init(path: String, startLine: Int, endLine: Int, onOldSide: Bool = false, change: String? = nil,
                commitId: String? = nil, changeSubject: String? = nil, quoted: [String], repoRoot: String? = nil)
    {
        self.repoRoot = repoRoot
        self.path = path
        self.startLine = startLine
        self.endLine = endLine
        self.onOldSide = onOldSide
        self.change = change
        self.commitId = commitId
        self.changeSubject = changeSubject
        self.quoted = quoted
    }

    public var lineLabel: String { startLine == endLine ? "line \(startLine)" : "lines \(startLine)–\(endLine)" }
}

public struct CommentReply: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var author: String
    public var text: String
    public var date: Date
    public init(author: String, text: String, date: Date = Date()) {
        id = UUID()
        self.author = author
        self.text = text
        self.date = date
    }
}

public struct ReviewComment: Codable, Sendable, Hashable, Identifiable {
    public enum State: String, Codable, Sendable { case draft, sent, resolved }
    /// Hint computed after a turn; never changes `state` by itself.
    public enum Hint: String, Codable, Sendable { case none, linesChanged, outdated }

    public var id: UUID
    public var agentId: UUID
    public var anchor: CommentAnchor
    public var body: String
    public var state: State
    public var hint: Hint
    public var createdAt: Date
    public var sentAt: Date?
    public var sentTurn: Int?
    public var resolvedAt: Date?
    public var replies: [CommentReply]
    /// The prompt that carried this comment asked the agent to answer through the `reply_to_comment` tool,
    /// so its answer is in `replies` and the transcript isn't scraped for one. Nil on older comments.
    public var repliesByTool: Bool?
    /// Who wrote the comment: nil is you; "Claude" is a note the agent left itself through `comment_on_code`.
    public var author: String?

    /// The id the agent sees and quotes back: the first 8 characters of the UUID.
    public var shortId: String { String(id.uuidString.prefix(8)).lowercased() }

    public init(agentId: UUID, anchor: CommentAnchor, body: String) {
        id = UUID()
        self.agentId = agentId
        self.anchor = anchor
        self.body = body
        state = .draft
        hint = .none
        createdAt = Date()
        replies = []
    }

    public var isOpen: Bool { state != .resolved }
}

/// "I reviewed this commit at this version."
public struct ReviewMark: Codable, Sendable, Hashable {
    public var agentId: UUID
    /// Nil on marks made before reviews covered several repos: the agent's own directory.
    public var repoRoot: String?
    public var change: String
    public var commitId: String
    public var date: Date
    public init(agentId: UUID, change: String, commitId: String, date: Date = Date(), repoRoot: String? = nil) {
        self.agentId = agentId
        self.repoRoot = repoRoot
        self.change = change
        self.commitId = commitId
        self.date = date
    }
}

/// "I reviewed this file in this commit." `fingerprint` hashes the file's diff, so it covers both the new content
/// and the base it was compared against: a mark goes stale when either moves.
public struct FileMark: Codable, Sendable, Hashable {
    public var agentId: UUID
    public var repoRoot: String
    /// The commit the diff belongs to (jj change id / git sha); `FileMark.workingCopy` for uncommitted changes.
    public var change: String
    /// The commit id when reviewed, so a rewritten commit can show an interdiff for just this file (jj).
    public var commitId: String?
    public var path: String
    public var fingerprint: String
    public var date: Date

    public static let workingCopy = "@"

    public init(agentId: UUID, repoRoot: String, change: String, commitId: String?, path: String, fingerprint: String, date: Date = Date()) {
        self.agentId = agentId
        self.repoRoot = repoRoot
        self.change = change
        self.commitId = commitId
        self.path = path
        self.fingerprint = fingerprint
        self.date = date
    }

    /// Stable hash of a file's diff (hunk headers and lines, not the commit it came from).
    public static func fingerprint(_ f: FileDiff) -> String {
        var h = SHA256()
        h.update(data: Data("\(f.status.rawValue)|\(f.oldPath ?? "")|\(f.isBinary)\n".utf8))
        for hunk in f.hunks {
            for l in hunk.lines { h.update(data: Data("\(l.kind)|\(l.oldLine ?? -1)|\(l.newLine ?? -1)|\(l.text)\n".utf8)) }
        }
        return h.finalize().prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}

public enum ReviewPrompt {
    /// The prompt sent for a batch of comments.
    /// With `replyTool`, each comment carries its id and the prompt asks for the answer through `reply_to_comment`.
    public static func build(_ comments: [ReviewComment], replyTool: Bool = false) -> String {
        var parts: [String] = []
        parts.append(comments.count == 1
            ? "Please address this review comment:"
            : "Please address these \(comments.count) review comments:")
        for (i, c) in comments.enumerated() {
            var head = "\(i + 1). " + (replyTool ? "[comment \(c.shortId)] " : "")
            let repo = c.anchor.repoRoot
            if repo != nil || c.anchor.change != nil { head += "In " }
            if let repo { head += repo + (c.anchor.change != nil ? ", " : ": ") }
            if let change = c.anchor.change {
                head += "commit \(change)"
                if let s = c.anchor.changeSubject, !s.isEmpty { head += " \"\(s)\"" }
                head += ", "
            }
            head += "\(c.anchor.path):\(c.anchor.startLine)"
            if c.anchor.endLine != c.anchor.startLine { head += "-\(c.anchor.endLine)" }
            var block = head + "\n"
            if !c.anchor.quoted.isEmpty {
                let code = c.anchor.quoted.prefix(20).joined(separator: "\n")
                let fence = code.contains("```") ? "~~~~" : "```"
                block += fence + "\n" + code + "\n" + fence + "\n"
            }
            if !c.replies.isEmpty {
                block += "Earlier comment: \(c.body)\n" + c.replies.map { "\($0.author == "You" ? "Follow-up" : $0.author): \($0.text)" }
                    .joined(separator: "\n")
            } else {
                block += c.body
            }
            parts.append(block)
        }
        parts.append(comments.contains { $0.anchor.repoRoot != nil }
            ? "Paths are relative to the repository named in each comment."
            : "Paths are relative to the repository root.")
        if comments.contains(where: { $0.anchor.change != nil }) {
            parts.append("Where a comment names a commit, amend that commit rather than adding a new one.")
        }
        if replyTool {
            parts.append("""
            Answer every comment by calling the dashy tool `reply_to_comment` with its id (the one in brackets) and a short \
            note on what you changed, or why you didn't. The reply is attached to that thread in the reviewer's diff, so \
            don't rely on your final message to answer them.
            """)
        }
        return parts.joined(separator: "\n\n")
    }

    /// After a turn: did the commented lines change, or is the code gone?
    public static func hint(for c: ReviewComment, currentFile: String?) -> ReviewComment.Hint {
        guard let text = currentFile else { return .outdated }
        // Compare without CR so CRLF files don't always look changed.
        let lines = LineDiff.lines(text).map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        let quoted = c.anchor.quoted
        guard !quoted.isEmpty else { return .none }
        let start = c.anchor.startLine - 1
        if start >= 0, start + quoted.count <= lines.count, Array(lines[start..<(start + quoted.count)]) == quoted {
            return .none
        }
        // Moved but unchanged?
        if quoted.count <= lines.count {
            for i in 0...(lines.count - quoted.count) where Array(lines[i..<(i + quoted.count)]) == quoted {
                return .none
            }
        }
        return .linesChanged
    }
}
