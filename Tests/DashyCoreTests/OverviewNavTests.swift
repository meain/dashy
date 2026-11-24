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

    // MARK: Hotkey

    @Test func aHotkeyNeedsCommandControlOrOption() {
        #expect(!HotKeyChord.isUsable(modifiers: 0))
        #expect(!HotKeyChord.isUsable(modifiers: HotKeyChord.shift))
        #expect(HotKeyChord.isUsable(modifiers: HotKeyChord.command))
        #expect(HotKeyChord.isUsable(modifiers: HotKeyChord.control | HotKeyChord.option))
        #expect(HotKeyChord.isUsable(modifiers: HotKeyChord.shift | HotKeyChord.option))
    }
}
