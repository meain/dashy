import Foundation

/// The quick-reply chips on an Overview card that send a canned message. Stop is left out: it sends nothing.
public enum ChipPrompt: String, CaseIterable, Sendable {
    case keepGoing, summarizeWorking, runTests, commit, summarizeDone

    public var label: String {
        switch self {
        case .keepGoing: return "Keep going"
        case .summarizeWorking, .summarizeDone: return "Summarize"
        case .runTests: return "Run tests"
        case .commit: return "Commit"
        }
    }

    /// Which cards show the chip, for the settings list.
    public var shownWhen: String {
        switch self {
        case .keepGoing, .summarizeWorking: return "while working"
        case .runTests, .commit, .summarizeDone: return "when finished or idle"
        }
    }

    public var defaultPrompt: String {
        switch self {
        case .keepGoing: return "Keep going."
        case .summarizeWorking: return "Summarize what you've done so far and what's left."
        case .runTests: return "Run the tests and report the result."
        case .commit: return "Commit your changes with a short, descriptive message."
        case .summarizeDone: return "Summarize what you did and anything I should check."
        }
    }
}

/// One quick-reply chip on a card: what it says, what it sends and in which state it shows.
public struct QuickReplyChip: Codable, Sendable, Hashable, Identifiable {
    public enum When: String, Codable, Sendable { case working, idle }
    public var id: String
    public var label: String
    public var prompt: String
    public var when: When

    public init(id: String = UUID().uuidString, label: String, prompt: String, when: When) {
        self.id = id; self.label = label; self.prompt = prompt; self.when = when
    }

    public var shownWhen: String { when == .working ? "while working" : "when finished or idle" }
}

extension AppSettings {
    /// The chips to show: your own list when you've edited it, else the built-ins (with any old per-chip wording).
    public var quickReplyChips: [QuickReplyChip] { quickReplies ?? defaultQuickReplyChips }

    /// The built-in chips, with wording from the older `chipPrompts` setting applied.
    public var defaultQuickReplyChips: [QuickReplyChip] {
        ChipPrompt.allCases.map { c in
            let custom = chipPrompts?[c.rawValue]?.trimmingCharacters(in: .whitespacesAndNewlines)
            return QuickReplyChip(id: c.rawValue, label: c.label,
                                  prompt: custom.flatMap { $0.isEmpty ? nil : $0 } ?? c.defaultPrompt,
                                  when: c.shownWhen == "while working" ? .working : .idle)
        }
    }

    public func quickReplyChips(for when: QuickReplyChip.When) -> [QuickReplyChip] {
        quickReplyChips.filter { $0.when == when && !$0.label.trimmingCharacters(in: .whitespaces).isEmpty
            && !$0.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// Edits the list, starting from the built-ins the first time. An edit that lands on the defaults goes back to nil.
    public mutating func editQuickReplies(_ body: (inout [QuickReplyChip]) -> Void) {
        var list = quickReplyChips
        body(&list)
        quickReplies = list == defaultQuickReplyChips ? nil : list
    }

    public mutating func resetQuickReplies() { quickReplies = nil; chipPrompts = nil }
}
