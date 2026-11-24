import Foundation
import Observation

/// Where each agent's chat was left: scroll position, how much history was loaded and which tool cards were
/// opened or closed by hand. Kept outside the view because the pane is rebuilt for every agent, so view state
/// would reset on every switch. In memory only; nothing is saved across launches.
@MainActor @Observable final class TranscriptMemory {
    static let shared = TranscriptMemory()

    struct Scroll {
        /// Entries loaded, counted from the newest (`TranscriptView.windowSize`).
        var windowSize: Int
        var atBottom = true
        /// Top offset and the number of entries above the loaded window when last scrolled. The window is
        /// counted from the bottom, so after new entries the same `hidden` keeps the same rows at the top.
        var offset: CGFloat = 0
        var hidden = 0
        /// Entries in the chat when you scrolled up, for the dot on "↓ Latest".
        var countWhenLeft: Int?
    }

    /// Written on every scroll frame, so not observed: nothing redraws from it, it's only read when a chat appears.
    @ObservationIgnored private var scrolls: [UUID: Scroll] = [:]
    /// Tool cards toggled by hand, by agent and tool call id. Observed: a toggle redraws its card.
    private var expanded: [UUID: [String: Bool]] = [:]

    func scroll(_ agent: UUID) -> Scroll? { scrolls[agent] }
    func setScroll(_ agent: UUID, _ s: Scroll) { scrolls[agent] = s }

    func expanded(_ agent: UUID, _ tool: String) -> Bool? { expanded[agent]?[tool] }
    func setExpanded(_ agent: UUID, _ tool: String, _ open: Bool) { expanded[agent, default: [:]][tool] = open }
}
