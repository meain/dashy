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

    /// What the agent just did, or what it needs from you, in one sentence.
    public static func outcome(prompt: String?, reply: String) async -> String? {
        var input = ""
        if let prompt, !prompt.isEmpty { input += "The user asked:\n\(head(prompt, 400))\n\n" }
        input += "The agent's final message:\n\(tail(reply, 2500))"
        let raw = await generate(instructions: """
            You summarize the final message of a coding agent for a status card. Reply with one plain sentence \
            of at most 20 words: what was done, or what the agent needs from the user. No markdown, no quotes, \
            no preamble.
            """, input: input)
        return raw.flatMap(cleanLine)
    }

    /// A few short replies you might send next, such as "Yes, go ahead" or "Run the tests".
    public static func replies(to reply: String) async -> [String] {
        let raw = await generate(instructions: """
            You suggest what a user could reply to a coding agent's last message. Give 3 short replies, one \
            per line, each 2 to 5 words, written as the user speaking to the agent. If the agent asked a \
            question, the replies are answers to it. No numbering, no quotes, no explanations.
            """, input: "The agent's message:\n\(tail(reply, 2500))")
        return raw.map(cleanReplies) ?? []
    }

    /// A short kebab-case name for the workspace an agent will work in.
    public static func workspaceName(for prompt: String) async -> String? {
        let raw = await generate(instructions: """
            You name git branches. Reply with two to four lowercase words separated by hyphens that describe \
            the task, such as fix-login-timeout. Nothing else.
            """, input: head(prompt, 800), timeout: 4)
        return raw.flatMap(cleanSlug)
    }

    // MARK: Cleaning (the model adds markdown, quotes and bullets however it is asked not to)

    static func cleanLine(_ s: String) -> String? {
        let first = s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        let t = stripDecoration(first)
        guard !t.isEmpty else { return nil }
        return t.count > 160 ? String(t.prefix(157)) + "…" : t
    }

    static func cleanReplies(_ s: String) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for line in s.split(whereSeparator: \.isNewline) {
            var t = stripDecoration(String(line))
            // "1. Run tests" and "- Run tests"
            while let c = t.first, c.isNumber || c == "." || c == ")" || c == "-" || c == "•" { t.removeFirst() }
            t = stripDecoration(t)
            while t.hasSuffix(".") { t.removeLast() }
            guard !t.isEmpty, t.count <= 40, seen.insert(t.lowercased()).inserted else { continue }
            out.append(t)
            if out.count == 3 { break }
        }
        return out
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
