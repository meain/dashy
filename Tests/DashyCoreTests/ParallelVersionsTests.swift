import Foundation
import Testing
@testable import DashyCore

@MainActor
private func session(_ title: String, session id: String, working: Bool = false, cardId: UUID? = nil) -> AgentSession {
    var r = AgentRecord(id: cardId ?? UUID(), title: title, cwd: "/tmp", projectPath: "/tmp")
    r.sessionId = id
    return AgentSession.fixture(record: r, updates: [], prompts: ["hi"], working: working)
}

@MainActor
@Suite struct ParallelVersions {
    @Test func aSessionSaysWhatItIsDoing() {
        let idle = session("a", session: "s1")
        #expect(idle.activity == .idle)
        let working = session("a", session: "s1", working: true)
        #expect(working.activity.isWorking)
        #expect(working.activity.word()?.hasPrefix("working") == true)
        let waiting = session("a", session: "s1")
        waiting.addFixturePending(.url(message: "open this", url: "https://example.com"))
        #expect(waiting.activity.needsYou)
        #expect(waiting.activity.word() == "needs you")
        let unread = session("a", session: "s1", working: false)
        unread.unread = true
        #expect(unread.activity.isFinished)
    }

    @Test func theMostUrgentActivityWins() {
        #expect(VersionActivity.combined([.idle, .working(since: nil), .finished]).isWorking)
        #expect(VersionActivity.combined([.working(since: nil), .needsYou("x"), .finished]).needsYou)
        #expect(VersionActivity.combined([.finished, .idle]).isFinished)
        #expect(VersionActivity.combined([]) == .idle)
    }

    /// A card with a version running in the background: the card on screen is idle, the detached one isn't.
    private func cardWithDetached(_ detached: AgentSession, store: AgentStore, on screen: AgentSession) {
        store.load(fixtures: [screen])
        store.versionSessions[screen.id] = ["v-detached": detached]
        store.wire(screen)
    }

    @Test func aVersionThatNeedsYouMakesTheCardNeedYou() {
        let id = UUID()
        let onScreen = session("card", session: "s-screen", cardId: id)
        let background = session("card", session: "s-bg", cardId: id)
        let store = AgentStore(persistence: nil)
        cardWithDetached(background, store: store, on: onScreen)
        #expect(onScreen.state == .idle)
        background.addFixturePending(.url(message: "open this", url: "https://example.com"))
        #expect(onScreen.state == .needsYou)
    }

    @Test func aVersionThatWorksOrFinishesShowsOnTheCard() {
        let id = UUID()
        let onScreen = session("card", session: "s-screen", cardId: id)
        let background = session("card", session: "s-bg", working: true, cardId: id)
        let store = AgentStore(persistence: nil)
        cardWithDetached(background, store: store, on: onScreen)
        #expect(onScreen.state == .working)
        #expect(store.versionsActivity(of: onScreen).isWorking)
        // It finishes while you aren't looking.
        let finished = session("card", session: "s-bg", cardId: id)
        finished.unread = true
        store.versionSessions[id] = ["v-detached": finished]
        #expect(onScreen.state == .unread)
        #expect(store.versionsActivity(of: onScreen).isFinished)
        // The card's own work wins over a quiet other version.
        let busy = session("card", session: "s-screen", working: true, cardId: id)
        store.load(fixtures: [busy])
        store.versionSessions[id] = ["v-detached": background]
        store.wire(busy)
        #expect(busy.state == .working)
    }

    @Test func swappingKeepsOneWriterForCardFields() {
        let id = UUID()
        let first = session("Fix importer", session: "s1", working: true, cardId: id)
        first.record.recordBranch(from: "s1", to: "s2", kind: .rewind, leavingTurns: 2)
        let leavingVersion = first.record.currentVersion?.id
        // The new version's session has its own copy of the record, stale in card-level fields and with its own summary.
        var staleRecord = AgentRecord(id: id, title: "stale title", cwd: "/tmp", projectPath: "/tmp")
        staleRecord.sessionId = "s2"
        staleRecord.pendingSummary = "summary for s2"
        let second = AgentSession.fixture(record: staleRecord, updates: [], prompts: ["hi"], working: false)
        let store = AgentStore(persistence: nil)
        store.load(fixtures: [first])

        // `first` is busy, so it keeps running when `second` takes its place.
        store.putOnScreen(second, replacing: first, keepOutgoing: true)
        #expect(store.agents.first === second && store.agent(id) === second)
        #expect(second.record.title == "Fix importer", "card-level fields come from the session that was on screen")
        #expect(second.record.sessionId == "s2" && second.record.pendingSummary == "summary for s2", "per-conversation fields stay")
        #expect(second.record.versions?.count == 2)
        #expect(first.isDetached && store.versionSessions[id]?[leavingVersion ?? ""] === first)

        // The detached session writes card-level changes through the one on screen, and reads them from it.
        first.updateCard { $0.title = "Importer, renamed" }
        #expect(second.record.title == "Importer, renamed")
        #expect(first.cardRecord.title == "Importer, renamed")
        first.updateCard { $0.updateVersion(leavingVersion ?? "") { $0.label = "Kept going" } }
        #expect(second.record.versions?.first { $0.id == leavingVersion }?.label == "Kept going")

        // Back again: the card's fields follow, and nothing is left in the side table.
        store.putOnScreen(first, replacing: second, keepOutgoing: false)
        #expect(store.agent(id) === first && !first.isDetached)
        #expect(first.record.title == "Importer, renamed")
        #expect(first.record.sessionId == "s1")
        #expect(store.versionSessions[id] == nil)
    }

    @Test func theOutlineAndCostKnowWhatEachVersionCost() {
        var r = AgentRecord(title: "t", cwd: "/tmp", projectPath: "/tmp")
        r.sessionId = "s1"
        r.recordBranch(from: "s1", to: "s2", kind: .rewind, leavingTurns: 3)
        r.noteLeavingCurrentVersion(turns: 3, cost: 0.25)  // s1 is left… but sessionId is still s1 here
        r.sessionId = "s2"
        #expect(r.savedCostOfOtherVersions(excluding: []) == 0.25)
        // A version with a live session reports its own cost, so its saved one isn't counted twice.
        #expect(r.savedCostOfOtherVersions(excluding: ["s1"]) == 0)
    }

    @Test func switchingIsBlockedWithAReasonInsteadOfNothing() {
        let s = session("card", session: "s2", cardId: UUID())
        s.record.recordBranch(from: "s1", to: "s2", kind: .rewind, leavingTurns: 1)
        let other = s.record.versions!.first { $0.sessionId == "s1" }!
        let current = s.record.versions!.first { $0.sessionId == "s2" }!
        #expect(s.switchBlockedReason(current.id) == "This is the version on screen")
        #expect(s.switchBlockedReason("nope") == "That version no longer exists")
        // Not blocked while the agent works or when it is paused: the click is for the store to handle.
        #expect(s.switchBlockedReason(other.id) == nil)
        s.record.updateVersion(other.id) { $0.gone = true }
        #expect(s.switchBlockedReason(other.id)?.contains("session log") == true)
        s.record.updateVersion(other.id) { $0.gone = false; $0.archived = true }
        #expect(s.switchBlockedReason(other.id) == "This version is hidden")
    }
}
