import Foundation
import Testing
@testable import DashyCore

@Suite struct LinkTests {
    @Test func scansAndTrimsUrls() {
        let t = "See (https://github.com/a/b/pull/12), and https://acme.atlassian.net/browse/DP-42. Also `https://x.io/a`"
        #expect(LinkScanner.urls(in: t) == ["https://github.com/a/b/pull/12", "https://acme.atlassian.net/browse/DP-42", "https://x.io/a"])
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
        #expect(idx.urls == ["https://a.io/x", "https://b.io/y"])
    }
}
