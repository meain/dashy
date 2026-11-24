import Foundation

/// ↑ and ↓ in an empty composer step through the messages you sent to an agent, newest first, like a shell's
/// history. Recall mode lasts while the composer still shows the recalled text unchanged: typing or editing
/// leaves it, and then the arrows move the caret again.
public struct MessageRecall: Equatable, Sendable {
    public enum Key: Sendable { case up, down }

    /// Position in the history (0 = newest) of the message on show; nil when not recalling.
    public private(set) var index: Int?
    /// The text that was put in the composer, to tell whether it was edited since.
    public private(set) var shown: String?

    public init() {}

    /// The composer text after `key`, or nil when the key isn't recall's (the text view handles it as usual).
    /// Acts only on an empty composer or one still showing an unmodified recalled message.
    public mutating func step(_ key: Key, text: String, history: [String]) -> String? {
        let recalling = index != nil && text == shown
        if !recalling { index = nil; shown = nil }
        guard text.isEmpty || recalling else { return nil }
        switch key {
        case .up:
            guard !history.isEmpty else { return nil }
            let next = min((index ?? -1) + 1, history.count - 1)
            // At the oldest already: keep it, and keep the key from moving the caret.
            if next == index { return text }
            index = next
            shown = history[next]
            return shown
        case .down:
            guard let i = index else { return nil }
            guard i > 0, i - 1 < history.count else {
                // Past the newest: back to an empty composer.
                index = nil
                shown = nil
                return ""
            }
            index = i - 1
            shown = history[i - 1]
            return shown
        }
    }

    /// Forget the position (the message was sent, or the agent changed).
    public mutating func reset() {
        index = nil
        shown = nil
    }

    /// The messages you sent, newest first: user entries with their "📎 file" lines dropped, empty ones
    /// skipped, and a message repeated back to back listed once.
    public static func history(_ entries: [TranscriptEntry]) -> [String] {
        var out: [String] = []
        for e in entries.reversed() where e.kind == .user && e.id != "subagent-prompt" {
            let lines = e.text.components(separatedBy: "\n")
            var keep = lines
            while let last = keep.last, last.hasPrefix("📎 ") { keep.removeLast() }
            let text = keep.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, out.last != text else { continue }
            out.append(text)
        }
        return out
    }
}
