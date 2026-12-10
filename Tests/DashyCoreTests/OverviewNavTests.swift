import Foundation
import Testing
@testable import DashyCore

@MainActor
@Suite struct OverviewNavTests {
    private func agent(_ title: String, project: String = "/x/api", tag: String? = nil, working: Bool = false) -> AgentSession {
        var r = AgentRecord(title: title, cwd: project, projectPath: project)
        r.tag = tag
        return AgentSession.fixture(record: r, updates: [], prompts: [], working: working)
    }

    // MARK: Filters and reveal

    @Test func providerFilterListsOnlyThatAgentsRuns() {
        var r = AgentRecord(title: "x", cwd: "/x/api", projectPath: "/x/api")
        r.provider = "opencode"
        let oc = AgentSession.fixture(record: r, updates: [], prompts: [], working: false)
        let cl = agent("y", project: "/x/api", tag: nil)
        #expect(OverviewFilters(provider: .opencode).shows(oc))
        #expect(!OverviewFilters(provider: .opencode).shows(cl))
        #expect(OverviewFilters(provider: .claude).shows(cl))
        var f = OverviewFilters(provider: .claude)
        f.clear(hiding: oc)
        #expect(f.provider == nil)
    }

    @Test func filtersListOnlyWhatMatches() {
        let a = agent("Fix token refresh", project: "/x/api", tag: "auth")
        #expect(OverviewFilters().shows(a))
        #expect(OverviewFilters(project: "/x/api", tag: "auth", text: "token").shows(a))
        #expect(!OverviewFilters(project: "/x/web").shows(a))
        #expect(!OverviewFilters(tag: "billing").shows(a))
        #expect(!OverviewFilters(text: "billing").shows(a))
        #expect(!OverviewFilters(state: .working).shows(a))
        // Snoozed and Bookmarks have no State pill, so a leftover state filter doesn't hide anything there.
        #expect(OverviewFilters(state: .working).shows(a, stateApplies: false))
    }

    @Test func revealClearsOnlyTheFiltersThatHideTheAgent() {
        let a = agent("Fix token refresh", project: "/x/api", tag: "auth")
        var f = OverviewFilters(state: .working, project: "/x/api", tag: "billing", text: "token")
        f.clear(hiding: a)
        #expect(f == OverviewFilters(project: "/x/api", text: "token"))
        #expect(f.shows(a))

        var g = OverviewFilters(state: .idle, project: "/x/web", tag: "auth", text: "nothing like it")
        g.clear(hiding: a)
        #expect(g == OverviewFilters(state: .idle, tag: "auth"))
        #expect(g.shows(a))
    }

    @Test func revealLeavesAStateFilterAloneWhereItDoesNotApply() {
        let a = agent("Snoozed one")
        var f = OverviewFilters(state: .working)
        f.clear(hiding: a, stateApplies: false)
        #expect(f.state == .working)
    }

    @Test func revealKeepsFiltersThatAlreadyShowTheAgent() {
        let a = agent("Running", working: true)
        var f = OverviewFilters(state: .working, project: "/x/api", text: "run")
        f.clear(hiding: a)
        #expect(f == OverviewFilters(state: .working, project: "/x/api", text: "run"))
    }

    // MARK: Selection under filters

    @Test func cardJumpsStepAndPickTheNthCard() {
        // ⌘1–9: the nth card, nothing past the end.
        #expect(OverviewNav.jump(nil, .nth(1), total: 3) == 0)
        #expect(OverviewNav.jump(0, .nth(3), total: 3) == 2)
        #expect(OverviewNav.jump(0, .nth(4), total: 3) == nil)
        #expect(OverviewNav.jump(0, .nth(1), total: 0) == nil)
        // ⌘[ / ⌘]: clamped at the ends, the first card when nothing is highlighted.
        #expect(OverviewNav.jump(1, .by(1), total: 3) == 2)
        #expect(OverviewNav.jump(2, .by(1), total: 3) == 2)
        #expect(OverviewNav.jump(0, .by(-1), total: 3) == 0)
        #expect(OverviewNav.jump(nil, .by(-1), total: 3) == 0)
        #expect(OverviewNav.jump(7, .by(1), total: 3) == 0)
        #expect(OverviewNav.jump(nil, .by(1), total: 0) == nil)
    }

    @Test func cursorStaysWhileItIsListed() {
        let ids = [UUID(), UUID(), UUID()]
        #expect(OverviewNav.cursor(ids[1], listed: ids) == ids[1])
    }

    @Test func cursorMovesToTheFirstCardWhenItIsFilteredOut() {
        let ids = [UUID(), UUID()]
        #expect(OverviewNav.cursor(UUID(), listed: ids) == ids[0])
        #expect(OverviewNav.cursor(nil, listed: ids) == ids[0])
    }

    @Test func nothingIsHighlightedWhenNothingIsListed() {
        #expect(OverviewNav.cursor(UUID(), listed: []) == nil)
    }

    // MARK: Showing

    @Test func thePaneShowsTheSelectedAgentOnlyWhileItIsOpen() {
        let a = UUID(), b = UUID()
        #expect(OverviewNav.isShowing(a, expanded: nil, paneOpen: true, selected: a, popped: []))
        #expect(!OverviewNav.isShowing(a, expanded: nil, paneOpen: false, selected: a, popped: []))
        #expect(!OverviewNav.isShowing(b, expanded: nil, paneOpen: true, selected: a, popped: []))
    }

    @Test func theFullWindowViewWinsOverTheSelection() {
        let a = UUID(), b = UUID()
        #expect(OverviewNav.isShowing(b, expanded: b, paneOpen: false, selected: a, popped: []))
        #expect(!OverviewNav.isShowing(a, expanded: b, paneOpen: true, selected: a, popped: []))
    }

    @Test func aChatInItsOwnWindowIsShowing() {
        let a = UUID(), b = UUID()
        #expect(OverviewNav.isShowing(a, expanded: nil, paneOpen: false, selected: b, popped: [a]))
        #expect(OverviewNav.isShowing(a, expanded: b, paneOpen: true, selected: b, popped: [a]))
        #expect(!OverviewNav.isShowing(a, expanded: nil, paneOpen: false, selected: b, popped: [b]))
    }

    // MARK: Needs you

    @Test func erroredAgentsCountAsNeedingYou() {
        let idle = agent("idle"), busy = agent("busy", working: true), broken = agent("broken")
        broken.setFixtureStatus(.failed("adapter exited"))
        #expect(broken.state == .error)
        #expect(OverviewNav.needingYou([idle, broken, busy]).map(\.id) == [broken.id])
    }

    @Test func nextNeedingYouWrapsAround() {
        let ids = [UUID(), UUID(), UUID()]
        #expect(OverviewNav.next(after: nil, in: ids) == ids[0])
        #expect(OverviewNav.next(after: UUID(), in: ids) == ids[0])
        #expect(OverviewNav.next(after: ids[0], in: ids) == ids[1])
        #expect(OverviewNav.next(after: ids[2], in: ids) == ids[0])
        // The only one waiting is already selected: stay on it (the caller still reveals it).
        #expect(OverviewNav.next(after: ids[0], in: [ids[0]]) == ids[0])
        #expect(OverviewNav.next(after: ids[0], in: []) == nil)
    }

    // MARK: Finished, not yet read

    private func finished(_ title: String, ago: TimeInterval) -> AgentSession {
        var r = AgentRecord(title: title, cwd: "/x/api", projectPath: "/x/api")
        r.lastActivityAt = Date().addingTimeInterval(-ago)
        return AgentSession.fixture(record: r, updates: [], prompts: [], unread: true)
    }

    @Test func unreadIsOldestFirstAndSkipsReadSnoozedAndWaiting() {
        let newer = finished("newer", ago: 60), older = finished("older", ago: 600), read = agent("read")
        let snoozed = finished("snoozed", ago: 900)
        snoozed.record.snoozedUntilMessage = true
        let broken = finished("broken", ago: 1200)
        broken.setFixtureStatus(.failed("adapter exited"))
        #expect(newer.state == .unread)
        #expect(OverviewNav.unread([newer, read, snoozed, older, broken]).map(\.id) == [older.id, newer.id])
    }

    @Test func unreadTiesKeepTheStoreOrder() {
        let when = Date()
        let a = finished("a", ago: 0), b = finished("b", ago: 0)
        a.record.lastActivityAt = when
        b.record.lastActivityAt = when
        #expect(OverviewNav.unread([b, a]).map(\.id) == [b.id, a.id])
    }

    @Test func jumpPrefersWaitingThenFallsBackToUnread() {
        let w = [UUID(), UUID()], u = [UUID(), UUID()]
        #expect(OverviewNav.nextJump(after: nil, waiting: w, unread: u) == w[0])
        #expect(OverviewNav.nextJump(after: w[1], waiting: w, unread: u) == w[0])
        #expect(OverviewNav.nextJump(after: nil, waiting: [], unread: u) == u[0])
        #expect(OverviewNav.nextJump(after: u[0], waiting: [], unread: u) == u[1])
        #expect(OverviewNav.nextJump(after: u[0], waiting: [], unread: []) == nil)
    }

    // MARK: Grid movement

    @Test func gridMoveWithNothingListedOrHighlighted() {
        #expect(OverviewNav.move(nil, .down, sections: [0, 0], columns: 3) == nil)
        #expect(OverviewNav.move(nil, .right, sections: [4], columns: 3) == 0)
        #expect(OverviewNav.move(9, .left, sections: [4], columns: 3) == 0)
    }

    @Test func gridMoveInOneGrid() {
        // 3 columns, 7 cards: rows [0 1 2] [3 4 5] [6].
        let s = [7]
        #expect(OverviewNav.move(0, .left, sections: s, columns: 3) == 0)
        #expect(OverviewNav.move(2, .right, sections: s, columns: 3) == 3)
        #expect(OverviewNav.move(6, .right, sections: s, columns: 3) == 6)
        #expect(OverviewNav.move(1, .down, sections: s, columns: 3) == 4)
        // Onto a short last row: its last card.
        #expect(OverviewNav.move(5, .down, sections: s, columns: 3) == 6)
        // Bottom row down: the last card; top row up: the first.
        #expect(OverviewNav.move(6, .down, sections: s, columns: 3) == 6)
        #expect(OverviewNav.move(2, .up, sections: s, columns: 3) == 0)
        #expect(OverviewNav.move(5, .up, sections: s, columns: 3) == 2)
    }

    @Test func gridMoveCrossesBetweenGrids() {
        // Pinned [0 1 2] [3], then Agents [4 5 6] [7 8].
        let s = [4, 5]
        #expect(OverviewNav.move(2, .down, sections: s, columns: 3) == 3)
        #expect(OverviewNav.move(3, .down, sections: s, columns: 3) == 4)
        #expect(OverviewNav.move(6, .up, sections: s, columns: 3) == 3)
        #expect(OverviewNav.move(4, .up, sections: s, columns: 3) == 3)
        #expect(OverviewNav.move(4, .up, sections: [3, 5], columns: 3) == 1)
        #expect(OverviewNav.move(3, .right, sections: s, columns: 3) == 4)
        // A short next grid: the column is clamped to its last card.
        #expect(OverviewNav.move(2, .down, sections: [3, 1], columns: 3) == 3)
        // Empty grids are skipped.
        #expect(OverviewNav.move(1, .down, sections: [2, 0, 2], columns: 3) == 3)
        #expect(OverviewNav.move(2, .up, sections: [2, 0, 2], columns: 3) == 0)
        #expect(OverviewNav.move(0, .up, sections: [0, 2], columns: 3) == 0)
    }

    // MARK: Hotkey

    @Test func aHotkeyNeedsCommandControlOrOption() {
        #expect(!HotKeyChord.isUsable(modifiers: 0))
        #expect(!HotKeyChord.isUsable(modifiers: HotKeyChord.shift))
        #expect(HotKeyChord.isUsable(modifiers: HotKeyChord.command))
        #expect(HotKeyChord.isUsable(modifiers: HotKeyChord.control | HotKeyChord.option))
        #expect(HotKeyChord.isUsable(modifiers: HotKeyChord.shift | HotKeyChord.option))
    }
}
