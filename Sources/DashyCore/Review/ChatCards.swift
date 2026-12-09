import Foundation

/// A review comment as the chat shows it, read back from the prompt `ReviewPrompt.build` wrote.
public struct SentComment: Equatable, Sendable {
    public var shortId: String?
    public var repo: String?
    public var commit: String?
    public var commitSubject: String?
    public var path: String
    public var startLine: Int
    public var endLine: Int
    public var code: [String]
    public var selected: String?
    /// What the card leads with: the comment, or the newest message of a thread.
    public var body: String
    /// The messages before `body` when this is a follow-up, oldest first.
    public var earlier: [Message] = []

    public struct Message: Equatable, Sendable {
        public var author: String
        public var text: String
        public var isYou: Bool
    }

    public var lineLabel: String { startLine == endLine ? "line \(startLine)" : "lines \(startLine)–\(endLine)" }
    public var fileLabel: String { (path as NSString).lastPathComponent + ":" + (startLine == endLine ? "\(startLine)" : "\(startLine)–\(endLine)") }
}

public enum ChatCards {
    /// The comments in a review prompt, or nil when the text isn't one. Old sessions parse too: the format is fixed.
    public static func reviewComments(in text: String) -> [SentComment]? {
        guard text.hasPrefix("Please address this review comment:") || text.hasPrefix("Please address these ") else { return nil }
        var lines = text.components(separatedBy: "\n")
        // Drop the trailer (paths, commit and reply-tool notes) from the first of its lines on.
        if let cut = lines.firstIndex(where: { $0.hasPrefix("Paths are relative to the repository") }) { lines = Array(lines[..<max(cut, 0)]) }
        lines.removeFirst()
        var blocks: [[String]] = []
        for l in lines {
            if l.range(of: #"^\d+\. (\[comment \w+\] )?(In |[^\s]+:\d+)"#, options: .regularExpression) != nil, hasLocation(l) {
                blocks.append([l])
            } else if !blocks.isEmpty {
                blocks[blocks.count - 1].append(l)
            }
        }
        let out = blocks.compactMap(parse)
        return out.isEmpty ? nil : out
    }

    private static func hasLocation(_ l: String) -> Bool {
        l.range(of: #":\d+(-\d+)?$"#, options: .regularExpression) != nil
    }

    private static func parse(_ block: [String]) -> SentComment? {
        var head = block[0]
        if let r = head.range(of: #"^\d+\. "#, options: .regularExpression) { head.removeSubrange(r) }
        var id: String?
        if let r = head.range(of: #"^\[comment (\w+)\] "#, options: .regularExpression) {
            id = String(head[r].dropFirst("[comment ".count).dropLast("] ".count))
            head.removeSubrange(r)
        }
        guard let loc = head.range(of: #":(\d+)(-(\d+))?$"#, options: .regularExpression) else { return nil }
        let nums = head[loc].dropFirst().split(separator: "-").compactMap { Int($0) }
        guard let start = nums.first else { return nil }
        var left = String(head[..<loc.lowerBound])
        var repo: String?, commit: String?, subject: String?, path = left
        let hadIn = left.hasPrefix("In ")
        if hadIn { left.removeFirst(3) }
        if let m = left.range(of: #"^(?:(.+?), )?commit (\S+)(?: "(.*)")?, (.+)$"#, options: .regularExpression) {
            let re = try! NSRegularExpression(pattern: #"^(?:(.+?), )?commit (\S+)(?: "(.*)")?, (.+)$"#)
            let s = String(left[m])
            if let g = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) {
                func grp(_ i: Int) -> String? { Range(g.range(at: i), in: s).map { String(s[$0]) } }
                repo = grp(1); commit = grp(2); subject = grp(3); path = grp(4) ?? left
            }
        } else if hadIn, let r = left.range(of: ": ") {
            repo = String(left[..<r.lowerBound]); path = String(left[r.upperBound...])
        } else {
            path = left
        }
        var rest = Array(block.dropFirst())
        var code: [String] = []
        var selected: String?
        if rest.first?.hasPrefix("(on selected text") == true { rest.removeFirst() }
        if let sel = rest.first, sel.hasPrefix("Selected: ") {
            selected = String(sel.dropFirst("Selected: ".count)).trimmingCharacters(in: CharacterSet(charactersIn: "\u{201C}\u{201D}"))
            rest.removeFirst()
        }
        if let f = rest.first, f == "```" || f == "~~~~" {
            if let end = rest.dropFirst().firstIndex(of: f) {
                code = Array(rest[1..<end])
                rest = Array(rest[(end + 1)...])
            }
        }
        var body = rest.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        var msgs: [SentComment.Message] = []
        if body.hasPrefix("Earlier comment: ") {
            // The follow-up prompt: the comment, then one "Claude:" or "Follow-up:" line per reply (a reply may run on).
            let lines = String(body.dropFirst("Earlier comment: ".count)).components(separatedBy: "\n")
            var cur = SentComment.Message(author: "You", text: lines[0], isYou: true)
            for l in lines.dropFirst() {
                if let who = ["Follow-up", "Claude"].first(where: { l.hasPrefix($0 + ": ") }) {
                    msgs.append(cur)
                    cur = SentComment.Message(author: who == "Follow-up" ? "You" : who, text: String(l.dropFirst(who.count + 2)), isYou: who == "Follow-up")
                } else {
                    cur.text += "\n" + l
                }
            }
            msgs.append(cur)
        }
        if msgs.count > 1 {
            let last = msgs.removeLast()
            return SentComment(shortId: id, repo: repo, commit: commit, commitSubject: subject, path: path,
                               startLine: start, endLine: nums.count > 1 ? nums[1] : start, code: code, selected: selected,
                               body: last.text.trimmingCharacters(in: .whitespacesAndNewlines), earlier: msgs)
        }
        if let only = msgs.first { body = only.text }
        return SentComment(shortId: id, repo: repo, commit: commit, commitSubject: subject, path: path,
                           startLine: start, endLine: nums.count > 1 ? nums[1] : start, code: code, selected: selected, body: body)
    }

    /// A message from another agent, as `send_agent_message` wraps it for the receiver.
    public struct AgentMessage: Equatable, Sendable {
        public var fromId: String
        public var text: String
    }

    public static func agentMessage(in text: String) -> AgentMessage? {
        guard text.hasPrefix("[Message from another Dashy agent, id "),
              let close = text.range(of: "]\n\n") else { return nil }
        let head = text[text.index(text.startIndex, offsetBy: "[Message from another Dashy agent, id ".count)..<close.lowerBound]
        guard let id = head.split(whereSeparator: { $0 == "." || $0 == " " || $0 == "," }).first else { return nil }
        return AgentMessage(fromId: String(id), text: String(text[close.upperBound...]))
    }
}
