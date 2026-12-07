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
    /// Set when the comment was made on selected text in a rendered document (markdown or HTML): the selected
    /// text and a little of what surrounds it. `startLine`/`endLine` are then the best match in the source.
    public var doc: DocQuote?

    public init(path: String, startLine: Int, endLine: Int, onOldSide: Bool = false, change: String? = nil,
                commitId: String? = nil, changeSubject: String? = nil, quoted: [String], repoRoot: String? = nil,
                doc: DocQuote? = nil)
    {
        self.doc = doc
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

    /// The comment is about the file as it is on disk, not a fixed commit: no change at all, or a working copy
    /// (jj's has a change id but no commit id to pin). These get the "lines changed" hint after a turn.
    public var pointsAtWorkingFile: Bool { change == nil || commitId == nil }

    public var lineLabel: String { startLine == endLine ? "line \(startLine)" : "lines \(startLine)–\(endLine)" }
}

/// Text selected in a rendered document, as the page reports it.
public struct DocQuote: Codable, Sendable, Hashable {
    public var text: String
    /// Up to ~40 characters of rendered text on each side, to tell repeats apart.
    public var before: String
    public var after: String
    public init(text: String, before: String = "", after: String = "") {
        self.text = text
        self.before = before
        self.after = after
    }
}

/// Finds a rendered-text selection in the source of a document.
public enum DocAnchoring {
    /// The 1-based line range in `source` where `quote` starts and ends, tolerating markup between words
    /// (`**`, tags, link syntax). `before` picks between repeats. Nil when the words aren't found.
    public static func sourceLines(of quote: DocQuote, in source: String) -> (start: Int, end: Int)? {
        let words = quote.text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return nil }
        let ns = source as NSString
        func find(_ ws: [String], from: Int = 0) -> [NSRange] {
            let gap = "[\\s\\S]{0,24}?"
            let pattern = ws.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: gap)
            guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
            return re.matches(in: source, range: NSRange(location: from, length: ns.length - from)).map(\.range)
        }
        let head = Array(words.prefix(4))
        var starts = find(head)
        guard !starts.isEmpty else { return nil }
        if starts.count > 1 {
            let tail = quote.before.split(whereSeparator: \.isWhitespace).suffix(2).map(String.init)
            if !tail.isEmpty {
                let near = starts.filter { r in
                    let from = max(0, r.location - 120)
                    let ctx = ns.substring(with: NSRange(location: from, length: r.location - from))
                    return tail.allSatisfy { ctx.contains($0) }
                }
                if let first = near.first { starts = [first] }
            }
        }
        let s = starts[0]
        var endLoc = s.location + s.length
        if words.count > 4 {
            let tailWords = Array(words.suffix(4))
            if let e = find(tailWords, from: s.location).first, e.location + e.length >= endLoc { endLoc = e.location + e.length }
        }
        func lineOf(_ loc: Int) -> Int { ns.substring(to: min(loc, ns.length)).reduce(1) { $1 == "\n" ? $0 + 1 : $0 } }
        return (lineOf(s.location), lineOf(max(endLoc - 1, s.location)))
    }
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

    /// Your follow-ups written since the thread last went to the agent: what "Send" would carry and "Discard" drops.
    /// Everything counts on a comment that was never sent.
    public var pendingReplies: [CommentReply] {
        guard state == .draft else { return [] }
        guard let sentAt else { return replies }
        return replies.filter { $0.author == "You" && $0.date > sentAt }
    }

    /// Adds your follow-up to a thread. It starts a new round, so the thread is a draft again until it is sent
    /// (the prompt carries the original as context).
    public mutating func addFollowUp(_ text: String, date: Date = Date()) {
        replies.append(CommentReply(author: "You", text: text, date: date))
        state = .draft
        resolvedAt = nil
    }

    /// Discards what hasn't been sent. A comment that never went out is to be deleted (returns true). A thread that
    /// did go out keeps its original and the replies so far: only the pending follow-ups go, and it is `sent` again.
    public mutating func discardPending() -> Bool {
        guard state == .draft else { return false }
        guard sentAt != nil else { return true }
        let pending = Set(pendingReplies.map(\.id))
        replies.removeAll { pending.contains($0.id) }
        state = .sent
        return false
    }
}

/// How marks and comments name the commit they belong to.
public enum ReviewKeys {
    /// The `change` of a file or commit mark. jj's working copy is a change with a stable id, so marks made on it
    /// stay with it once it is described and a new one started; git's has no identity, so it is `FileMark.workingCopy`.
    public static func markChange(_ c: Commit, kind: VCSKind?) -> String {
        c.isWorkingCopy && kind != .jj ? FileMark.workingCopy : c.id
    }

    /// The `change` of a comment anchor made on a commit's diff; nil for git's working copy (the file as it is).
    public static func commentChange(_ c: Commit, kind: VCSKind?) -> String? {
        c.isWorkingCopy && kind != .jj ? nil : c.id
    }

    /// Whether a comment anchored at `anchorChange` shows on this commit's diff. Anchors without a change (made in
    /// the Files tab, by the agent, on git's working copy, or on jj's before it was keyed by change id) point at
    /// the files as they are, so they show on the working copy.
    public static func shows(_ anchorChange: String?, on c: Commit, kind: VCSKind?) -> Bool {
        if let anchorChange { return anchorChange == commentChange(c, kind: kind) }
        return c.isWorkingCopy
    }
}

extension AgentStore {
    /// Moves marks made on "the working copy" (`FileMark.workingCopy`) to the commit they now belong to:
    /// - jj's working copy: marks stored before it was keyed by change id.
    /// - a commit (git, or jj marks from before): the working copy was committed as it was, so the file's diff,
    ///   and with it the fingerprint, is the same.
    /// A mark the commit already has wins. Call when a commit's files have been read.
    public func adoptWorkingCopyMarks(agent: UUID, repoRoot: String, commit: Commit, kind: VCSKind?, files: [FileDiff]) {
        let key = ReviewKeys.markChange(commit, kind: kind)
        guard key != FileMark.workingCopy else { return }
        var marks = fileMarks
        var moved = false
        for f in files {
            guard let i = marks.lastIndex(where: { $0.agentId == agent && $0.repoRoot == repoRoot && $0.change == FileMark.workingCopy && $0.path == f.path }),
                  commit.isWorkingCopy || marks[i].fingerprint == FileMark.fingerprint(f),
                  !marks.contains(where: { $0.agentId == agent && $0.repoRoot == repoRoot && $0.change == key && $0.path == f.path })
            else { continue }
            marks[i].change = key
            moved = true
        }
        if moved { fileMarks = marks }
    }
}

/// Saving a file edited in the Files tab without losing what someone else (the agent) wrote meanwhile.
public enum FileEdits {
    public enum SaveResult: Sendable, Equatable {
        case saved
        /// The file is no longer what the edit started from; nothing was written. `disk` is what it holds now
        /// (nil when it is gone or isn't text).
        case changedOnDisk(disk: String?)
        case failed(String)
    }

    /// The file as text, when it exists and is UTF-8.
    public static func read(_ path: String) -> String? {
        FileManager.default.contents(atPath: path).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// Writes `text` to `path` if the file still holds `base` (what the editor loaded), or anyway with `force`.
    public static func save(_ text: String, to path: String, base: String?, force: Bool = false) -> SaveResult {
        if !force {
            let disk = read(path)
            if disk != base { return .changedOnDisk(disk: disk) }
        }
        do {
            try text.write(toFile: path, atomically: false, encoding: .utf8)
            return .saved
        } catch {
            return .failed(error.localizedDescription)
        }
    }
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
        // The same bytes as hashing line by line, fed one hunk at a time (stored marks depend on the exact value).
        var buf = ""
        for hunk in f.hunks {
            buf.removeAll(keepingCapacity: true)
            for l in hunk.lines {
                switch l.kind {
                case .context: buf += "context|"
                case .added: buf += "added|"
                case .removed: buf += "removed|"
                }
                buf += String(l.oldLine ?? -1)
                buf += "|"
                buf += String(l.newLine ?? -1)
                buf += "|"
                buf += l.text
                buf += "\n"
            }
            var bytes = buf
            bytes.withUTF8 { h.update(bufferPointer: UnsafeRawBufferPointer($0)) }
        }
        let digest = h.finalize()
        let hex: [UInt8] = Array("0123456789abcdef".utf8)
        var out = [UInt8]()
        out.reserveCapacity(24)
        for b in digest.prefix(12) { out.append(hex[Int(b >> 4)]); out.append(hex[Int(b & 0xf)]) }
        return String(decoding: out, as: UTF8.self)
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
            if let d = c.anchor.doc {
                // A selection in the rendered document: the text the reader saw, not source lines.
                block += "(on selected text in the rendered document; \(c.anchor.startLine == c.anchor.endLine ? "source line \(c.anchor.startLine)" : "source lines \(c.anchor.startLine)-\(c.anchor.endLine)") is the nearest match)\n"
                block += "Selected: \u{201C}\(d.text.prefix(600))\u{201D}\n"
            } else if !c.anchor.quoted.isEmpty {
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
