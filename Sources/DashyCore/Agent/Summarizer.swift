import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Short text from Apple's on-device model: one-line turn summaries, suggested replies and workspace
/// names. Every call returns nil when the model isn't there (older macOS, Apple Intelligence off, still
/// downloading), when it refuses, or when it takes too long, so callers always keep a fallback.
public enum Summarizer {
    public static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26, *), case .available = SystemLanguageModel.default.availability { return true }
        #endif
        return false
    }

    /// Tuned on a small corpus of tricky final messages (pending work, questions, failures, cancelled runs):
    /// the old "what was done" wording reported plans as done ("Opened the file" for "I'll open it soon").
    static let outcomeInstructions = """
        You write the one-line status for a card showing a coding agent's final message. Describe where things stand \
        when the message ends, using only facts the message states.
        Rules:
        - Say something happened only if the message says it is finished. Anything planned, pending, waiting on \
        another task, or "I'll do X" is not done: say it is pending or leave it out.
        - If the agent asks a question or needs approval or input, say what it needs.
        - If something failed, is unfinished, or was not changed, say so; never turn it into success.
        - Lead with the most important fact. Keep concrete names and numbers. Keep the key action verbs \
        (committed, pushed, deleted) when they are true.
        One plain sentence, at most 20 words. No markdown, no quotes, no preamble.

        Examples (message, then your reply):
        "I've written the report to out.md. I'll open it once the linter finishes."
        Report written to out.md; not opened yet, waiting on the linter.
        "Tests pass except TestAuth, which still times out. Want me to raise the timeout?"
        TestAuth still times out; asks whether to raise the timeout.
        "Removed the unused config keys and committed."
        Removed the unused config keys and committed.
        "I found 3 old branches. I haven't deleted anything. Say the word and I'll remove them."
        Found 3 old branches; nothing deleted, waiting for your go-ahead.
        """

    /// What the agent just did, or what it needs from you, in one sentence.
    public static func outcome(prompt: String?, reply: String) async -> String? {
        var input = ""
        if let prompt, !prompt.isEmpty { input += "The user asked:\n\(head(prompt, 400))\n\n" }
        input += "The agent's final message:\n\(tail(reply, 2500))"
        let raw = await generate(instructions: outcomeInstructions, input: input)
        return raw.flatMap(cleanLine)
    }

    /// Up to three short commands you might send next. `existing` are the chips the card already shows, which
    /// the model is told to avoid and which are dropped from its answer if it suggests them anyway.
    public static func replies(to reply: String, excluding existing: [String] = []) async -> [String] {
        var instructions = """
            Output 3 short commands a developer might type to their AI coding agent next, based on its last \
            message. One per line, 1-4 words each, imperative mood. No numbering, no quotes, no headings, no \
            questions. Output only the 3 lines.

            If the agent asked a question or offered options, the first two lines answer it using its own \
            options, and the third line is a different next step. Otherwise all three lines are next steps for \
            the work it described.
            """
        if !existing.isEmpty {
            instructions += "\n\nThe interface already has buttons for: \(existing.joined(separator: ", ")). "
                + "Never suggest those or anything close to them."
        }
        let raw = await generate(instructions: instructions, input: "The agent's message:\n\(tail(reply, 2500))")
        return raw.map { cleanReplies($0, excluding: existing) } ?? []
    }

    /// A short kebab-case name for the workspace an agent will work in.
    public static func workspaceName(for prompt: String) async -> String? {
        let raw = await generate(instructions: """
            You name git branches. Reply with two to four lowercase words separated by hyphens that describe \
            the task, such as fix-login-timeout. Nothing else.
            """, input: head(prompt, 800), timeout: 4)
        return raw.flatMap(cleanSlug)
    }

    /// A short name for a conversation branch by what it does differently from the one it came from.
    public static func versionLabel(parent: String, firstMessage: String, reply: String) async -> String? {
        let raw = await generate(instructions: """
            You name branches of a coding conversation. Reply with a name of two to five words that says what this \
            branch does differently from the one it came from, not the topic. No quotes, no trailing punctuation, \
            nothing else. Example: Streaming reader instead
            """, input: """
            The branch came from one called "\(parent)".

            First message in the branch:
            \(head(firstMessage, 500))

            Start of the reply:
            \(head(reply, 700))
            """, timeout: 6)
        return raw.flatMap { VersionLabel.clean($0) }
    }

    // MARK: Cleaning (the model adds markdown, quotes and bullets however it is asked not to)

    static func cleanLine(_ s: String) -> String? {
        let first = s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        var t = stripDecoration(first)
        // The model sometimes copies a "Status:" label from the prompt.
        for label in ["status:", "summary:", "state:"] where t.lowercased().hasPrefix(label) {
            t = String(t.dropFirst(label.count)).trimmingCharacters(in: .whitespaces)
        }
        guard !t.isEmpty else { return nil }
        return t.count > 160 ? String(t.prefix(157)) + "…" : t
    }

    static func cleanReplies(_ s: String, excluding existing: [String] = []) -> [String] {
        let taken = existing.map(normalized)
        var seen = Set<String>()
        var out: [String] = []
        for line in s.split(whereSeparator: \.isNewline) {
            var t = stripDecoration(String(line))
            // "1. Run tests" and "- Run tests"
            while let c = t.first, c.isNumber || c == "." || c == ")" || c == "-" || c == "•" { t.removeFirst() }
            t = stripDecoration(t)
            while t.hasSuffix(".") { t.removeLast() }
            guard !t.isEmpty, t.count <= 40, !taken.contains(where: { normalized(t).contains($0) }),
                  seen.insert(t.lowercased()).inserted else { continue }
            out.append(t)
            if out.count == 3 { break }
        }
        return out
    }

    /// Lowercase without filler words, so "Run the tests" matches a "Run tests" chip.
    private static func normalized(_ s: String) -> String {
        s.lowercased().split { !$0.isLetter }.filter { !["the", "a", "an", "it", "now", "again"].contains($0) }.joined(separator: " ")
    }

    static func cleanSlug(_ s: String) -> String? {
        let words = stripDecoration(s.split(whereSeparator: \.isNewline).first.map(String.init) ?? "")
            .lowercased().split { !$0.isLetter && !$0.isNumber }.prefix(4)
        return words.isEmpty ? nil : words.joined(separator: "-")
    }

    private static func stripDecoration(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
        t = t.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"'“”‘’*_#>")))
        return t
    }

    private static func head(_ s: String, _ n: Int) -> String { String(s.prefix(n)) }
    /// The end of a message is where the result or the question usually is.
    private static func tail(_ s: String, _ n: Int) -> String { String(s.suffix(n)) }

    // MARK: Model

    private static func generate(instructions: String, input: String, timeout: Double = 8) async -> String? {
        #if canImport(FoundationModels)
        guard #available(macOS 26, *), isAvailable else { return nil }
        return await withTaskGroup(of: String?.self) { group in
            group.addTask {
                let session = LanguageModelSession(instructions: instructions)
                return try? await session.respond(to: input).content
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeout))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        #else
        return nil
        #endif
    }
}
