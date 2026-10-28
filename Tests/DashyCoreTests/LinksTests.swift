import Foundation
import Testing
@testable import DashyCore

@Suite struct LinkTests {
    @Test func scansAndTrimsUrls() {
        let t = "See (https://github.com/a/b/pull/12), and https://acme.atlassian.net/browse/DP-42. Also `https://x.io/a`"
        #expect(LinkScanner.urls(in: t) == ["https://github.com/a/b/pull/12", "https://acme.atlassian.net/browse/DP-42", "https://x.io/a"])
    }

    @Test func scansFileUrls() {
        let t = "Wrote file:///tmp/report.html and [the plan](file:///tmp/plan.md)."
        let links = LinkScanner.links(in: t)
        #expect(links.map(\.url) == ["file:///tmp/report.html", "file:///tmp/plan.md"])
        #expect(links[1].title == "the plan")
        #expect(LinkClassifier.label("file:///tmp/report.html") == "report.html")
    }

    @Test func groupsFollowRuleOrderAndKeepAppearanceOrder() {
        let urls = ["https://github.com/a/b/pull/1", "https://acme.atlassian.net/browse/DP-1", "https://x.io", "https://github.com/a/b/pull/2",
                    "https://acme.atlassian.net/wiki/spaces/X/pages/1/Title"]
        let g = LinkClassifier.group(urls, rules: LinkRule.builtIns)
        #expect(g.map(\.name) == ["Jira", "Confluence", "Pull requests", "Other"])
        #expect(g[2].urls == ["https://github.com/a/b/pull/1", "https://github.com/a/b/pull/2"])
    }

    @Test func labels() {
        #expect(LinkClassifier.label("https://acme.atlassian.net/browse/DP-42") == "DP-42")
        #expect(LinkClassifier.label("https://github.com/a/b/pull/12") == "b#12")
    }

    @Test func capturesMarkdownTitles() {
        let t = """
        Fixed in [Fix org anchoring race](https://github.com/a/b/pull/12), see also [`DP-42`](https://acme.atlassian.net/browse/DP-42).
        Plain https://x.io/a and [https://y.io/b](https://y.io/b) and [**Design**](https://acme.atlassian.net/wiki/spaces/X/pages/1).
        [runbook]: https://docs.io/runbook
        """
        let links = LinkScanner.links(in: t)
        #expect(links.map(\.url) == LinkScanner.urls(in: t))
        func title(_ u: String) -> String?? { links.first { $0.url == u }.map(\.title) }
        #expect(title("https://github.com/a/b/pull/12") == .some("Fix org anchoring race"))
        #expect(title("https://acme.atlassian.net/browse/DP-42") == .some("DP-42"))
        #expect(title("https://x.io/a") == .some(nil))
        #expect(title("https://y.io/b") == .some(nil))
        #expect(title("https://acme.atlassian.net/wiki/spaces/X/pages/1") == .some("Design"))
        #expect(title("https://docs.io/runbook") == .some("runbook"))
    }

    @Test func indexKeepsTheLatestTitleAndFillsGaps() {
        var idx = LinkIndex()
        let e = [TranscriptEntry(id: "1", kind: .agent, text: "see https://a.io/x"),
                 TranscriptEntry(id: "2", kind: .agent, text: "again [First](https://a.io/x)"),
                 TranscriptEntry(id: "3", kind: .agent, text: "and [Second](https://a.io/x)"),
                 TranscriptEntry(id: "4", kind: .agent, text: "bare https://a.io/x once more")]
        idx.update(e)
        #expect(idx.urls == ["https://a.io/x"])
        #expect(idx.titles == ["https://a.io/x": "Second"])
        #expect(idx.items[0].count == 4)
        #expect(LinkClassifier.title("https://a.io/x", titles: idx.titles) == "Second")
        #expect(LinkClassifier.title("https://github.com/a/b/pull/12", titles: idx.titles) == "b#12")
    }

    @Test func indexOrdersByLastMention() {
        var idx = LinkIndex()
        let e = [TranscriptEntry(id: "1", kind: .agent, text: "https://a.io/x https://b.io/y", turn: 1),
                 TranscriptEntry(id: "2", kind: .user, text: "https://c.io/z https://a.io/x", turn: 2)]
        idx.update(e)
        #expect(idx.urls == ["https://a.io/x", "https://c.io/z", "https://b.io/y"])
        #expect(idx.latestTurn == 2)
        #expect(idx.items.map(\.lastTurn) == [2, 2, 1])
    }

    @Test func indexRescansOnlyChangedEntriesAndDedupes() {
        var idx = LinkIndex()
        var e = [TranscriptEntry(id: "1", kind: .agent, text: "see https://a.io/x")]
        let first = idx.update(e)
        let again = idx.update(e)
        #expect(first)
        #expect(!again)
        e.append(TranscriptEntry(id: "2", kind: .user, text: "https://a.io/x https://b.io/y"))
        let third = idx.update(e)
        #expect(third)
        #expect(idx.urls == ["https://b.io/y", "https://a.io/x"])
    }
}
