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

extension AppSettings {
    /// The message a chip sends: your own wording when set, else the default.
    public func prompt(_ chip: ChipPrompt) -> String {
        let custom = chipPrompts?[chip.rawValue]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return custom.flatMap { $0.isEmpty ? nil : $0 } ?? chip.defaultPrompt
    }

    /// Sets a chip's wording; empty text goes back to the default.
    public mutating func setPrompt(_ text: String, for chip: ChipPrompt) {
        var all = chipPrompts ?? [:]
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { all[chip.rawValue] = nil } else { all[chip.rawValue] = text }
        chipPrompts = all.isEmpty ? nil : all
    }
}
