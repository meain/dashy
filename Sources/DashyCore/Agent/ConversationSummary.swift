import Foundation

/// "Summarize from here": the agent writes a summary of everything after one of its messages, that part is cut
/// out of the conversation, and the summary goes to the agent in front of the next message you send.
public enum ConversationSummary {
    /// Opens the summary block that goes to the agent in front of your next message.
    public static let opening = "[Summary of earlier work in this conversation]"
    /// Closes it. Whatever follows is the user's own message.
    public static let closing = "[End of summary. The user's message follows.]"

    /// Longest user message quoted word for word in a summary.
    static let quoteLimit = 1500

    /// The start of a message on one line, for naming it in a prompt.
    static func quote(_ text: String) -> String {
        let oneLine = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return String(oneLine.prefix(80)).replacingOccurrences(of: "\"", with: "'")
    }

    /// The prompt asking for the summary. The agent can't be pointed at a message by id, so the range is named
    /// by quoting the anchor and the first user message after it (agent replies alone are often alike, like
    /// "Done."), and by how many user messages it holds.
    public static func request(anchor: String, firstUserMessage: String?, userMessageCount: Int) -> String {
        var range = "Write a summary of everything that has happened in this conversation after your message that began \"\(quote(anchor))\"."
        if let first = firstUserMessage {
            let n = userMessageCount
            range += " That part starts with the user's message that began \"\(quote(first))\" and runs to the end of the "
                + "conversation so far; it holds \(n) user message\(n == 1 ? "" : "s") in all. Don't mix in earlier messages "
                + "that happen to look alike."
        }
        return """
        \(range) Those messages are about to be removed from your memory and replaced by your summary, so it has to \
        stand on its own. Everything up to and including your message that began "\(quote(anchor))" stays as it is and \
        doesn't need summarizing.

        Only cover what was said and done in those messages, not your system instructions or tool descriptions. \
        Do not use any tools. Reply with only the summary, in these sections:
        1. Primary Request and Intent: what the user asked for after that point
        2. Key Technical Concepts: important concepts, technologies and conventions that came up
        3. Files and Code Sections: files examined, modified or created, why each matters, and snippets where they are needed
        4. Errors and fixes: what went wrong and how it was fixed
        5. Problem Solving: problems solved and any troubleshooting still going on
        6. Decisions and things not to do: choices that were made and why, and anything the user said must not be done
        7. Pending Tasks: what is still to do
        8. Current Work: precisely what was being worked on at the end
        9. Optional Next Step: the next step related to the most recent work, with direct quotes from the latest messages

        The user's own messages are added separately, word for word, so don't list them.
        """
    }

    /// The text shown in the chat and kept until the next message: the agent's summary followed by the user's
    /// messages from the cut part, quoted word for word.
    public static func body(summary: String, userMessages: [String]) -> String {
        var text = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let quoted = userMessages.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !quoted.isEmpty else { return text }
        text += "\n\nThe user's messages in that part, word for word:"
        for m in quoted {
            let cut = m.count > quoteLimit ? String(m.prefix(quoteLimit)) + "…" : m
            text += "\n- " + cut.replacingOccurrences(of: "\n", with: "\n  ")
        }
        return text
    }

    /// What goes to the agent in front of the user's message.
    public static func block(for body: String) -> String {
        "\(opening)\n\(body)\n\(closing)\n\n"
    }

    /// The reverse of `block(for:)` on a user message read back from the session log: the summary, and the
    /// user's own text that came with it. Nil when the message doesn't start with a summary block.
    public static func split(_ text: String) -> (summary: String, rest: String)? {
        guard text.hasPrefix(opening), let end = text.range(of: closing) else { return nil }
        let summary = text[text.index(text.startIndex, offsetBy: opening.count)..<end.lowerBound]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rest = text[end.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return (summary, rest)
    }
}
