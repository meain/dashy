import DashyCore
import Foundation
import Observation

/// The entries and tool calls a chat shows, republished at most ten times a second.
///
/// While an agent streams, its transcript changes on every chunk flush and on every tool update, which come
/// from different timers. Each change re-ran the chat's body and a layout pass of the whole window, and that
/// fixed cost per update (not the rows) was most of the main thread's time. Reading the transcript from here
/// caps the chat at one update per `interval`; the first change after a quiet spell still shows at once, and
/// it lands in the same run-loop pass as the change, so it never adds a pass of its own.
@MainActor @Observable final class TranscriptFeed {
    private(set) var entries: [TranscriptEntry]
    private(set) var tools: [String: ToolCallState]

    @ObservationIgnored private weak var agent: AgentSession?
    @ObservationIgnored private var lastPublish = Date.distantPast
    @ObservationIgnored private var trailing: DispatchWorkItem?
    @ObservationIgnored private var queued = false

    static let interval: TimeInterval = 0.1

    private static var feeds: [UUID: TranscriptFeed] = [:]

    /// The shared feed for an agent; a pop-out chat and the pane read the same one.
    static func feed(for agent: AgentSession) -> TranscriptFeed {
        if let f = feeds[agent.id], f.agent === agent { return f }
        feeds = feeds.filter { $0.value.agent != nil }
        let f = TranscriptFeed(agent)
        feeds[agent.id] = f
        return f
    }

    private init(_ agent: AgentSession) {
        self.agent = agent
        entries = agent.shownEntries
        tools = agent.shownTools
        track()
    }

    private func track() {
        guard let agent else { return }
        withObservationTracking {
            _ = agent.shownEntries
            _ = agent.shownTools
        } onChange: { [weak self] in
            // Called before the change is stored: read it once the current work on the main thread is done.
            MainActor.assumeIsolated { self?.changed() }
        }
    }

    private func changed() {
        guard !queued else { return }
        // A block on the main run loop runs before it goes back to sleep, so the chat updates in the same pass
        // as the rest of the window instead of in one of its own.
        queued = true
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { [weak self] in
            MainActor.assumeIsolated { self?.settle() }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    /// After a change: show it now, or, too soon after the last update, keep watching and catch up later unless
    /// another change gets there first.
    private func settle() {
        queued = false
        let wait = Self.interval - Date().timeIntervalSince(lastPublish)
        if wait <= 0 { publish(); return }
        track()
        guard trailing == nil else { return }
        let item = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.publish() } }
        trailing = item
        DispatchQueue.main.asyncAfter(deadline: .now() + wait + Self.interval / 2, execute: item)
    }

    private func publish() {
        trailing?.cancel()
        trailing = nil
        guard let agent else { return }
        lastPublish = Date()
        entries = agent.shownEntries
        tools = agent.shownTools
        track()
    }
}
