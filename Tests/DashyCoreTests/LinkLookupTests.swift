import Foundation
import Testing
@testable import DashyCore

@Suite struct LinkLookupTests {
    @Test func picksTheToolByUrl() {
        #expect(LinkLookup.kind(of: "https://github.com/a/b/pull/12") == .githubPull)
        #expect(LinkLookup.kind(of: "https://github.com/a/b/issues/3#c") == .githubIssue)
        #expect(LinkLookup.kind(of: "https://github.com/a/b") == .web)
        #expect(LinkLookup.kind(of: "https://acme.atlassian.net/browse/DP-42") == .jira(key: "DP-42"))
        #expect(LinkLookup.kind(of: "https://acme.atlassian.net/browse/DP-42", jiraSite: "acme.atlassian.net") == .jira(key: "DP-42"))
        #expect(LinkLookup.kind(of: "https://other.example/browse/DP-42", jiraSite: "acme.atlassian.net") == .web)
        #expect(LinkLookup.kind(of: "https://acme.atlassian.net/wiki/spaces/DP/pages/123/Some+Page") == .confluence(id: "123"))
        #expect(LinkLookup.kind(of: "https://acme.atlassian.net/wiki/spaces/DP/folder/456") == .confluence(id: "456"))
        #expect(LinkLookup.kind(of: "https://acme.atlassian.net/wiki/spaces/DP/overview") == .web)
        let teams = "https://teams.microsoft.com/l/message/19:abc@thread.tacv2/1795694939603?tenantId=t&channelName=project.EARN"
        #expect(LinkLookup.kind(of: teams) == .teams)
        #expect(LinkLookup.openTarget(teams) == teams.replacingOccurrences(of: "https://", with: "msteams://"))
        #expect(LinkLookup.openTarget("https://acme.zoom.us/j/123456789?pwd=abc") == "zoommtg://acme.zoom.us/join?confno=123456789&pwd=abc")
        #expect(LinkLookup.openTarget("https://zoom.us/j/42") == "zoommtg://zoom.us/join?confno=42")
        #expect(LinkLookup.openTarget("https://app.slack.com/client/T1/C2") == "slack://channel?team=T1&id=C2")
        #expect(LinkLookup.openTarget("https://acme.slack.com/archives/C2/p1") == "https://acme.slack.com/archives/C2/p1")
        #expect(LinkLookup.openTarget("https://github.com/a/b") == "https://github.com/a/b")
        #expect(LinkClassifier.label(teams) == "Teams: project.EARN")
    }

    @Test func onlyTitlelessWebLinksNeedAFetch() {
        let on = LinkLookupConfig(ghPath: "/bin/gh", jiraPath: nil, web: true)
        #expect(LinkLookup.wantsLookup("https://github.com/a/b/pull/1", hasTitle: true, config: on))
        #expect(!LinkLookup.wantsLookup("https://acme.atlassian.net/browse/DP-1", hasTitle: false, config: on))
        #expect(LinkLookup.wantsLookup("https://x.io/a", hasTitle: false, config: on))
        #expect(!LinkLookup.wantsLookup("https://x.io/a", hasTitle: true, config: on))
    }

    @Test func parsesCliOutput() {
        let gh = LinkLookup.parseGitHub(#"{"state":"MERGED","title":"Bump adx client"}"#)
        #expect(gh?.title == "Bump adx client")
        #expect(gh?.status == "Merged")
        let jira = LinkLookup.parseJira(#"{"key":"DP-1","fields":{"summary":"Add retry","status":{"name":"In Progress"}}}"#, key: "DP-1")
        #expect(jira?.title == "DP-1 Add retry")
        #expect(jira?.status == "In Progress")
        #expect(LinkLookup.parseGitHub("not json") == nil)
        let page = LinkLookup.parseConfluence("note\n{\"id\":\"1\",\"title\":\"Oncall Investigations\"}")
        #expect(page?.title == "Oncall Investigations")
        #expect(page?.source == "confluence")
        #expect(LinkLookup.parseConfluence("{}") == nil)
    }

    @Test func parsesPageTitlesAndRejectsSignIn() {
        #expect(LinkLookup.parseTitle(html: "<html><head><TITLE>\n  Kusto &amp; limits \n</TITLE>") == "Kusto & limits")
        #expect(LinkLookup.parseTitle(html: "<title>Sign in to your account</title>") == nil)
        #expect(LinkLookup.parseTitle(html: "<p>no title</p>") == nil)
    }
}

@Suite struct WeakTitleTests {
    @Test func labelsAndBareWordsAreWeak() {
        let pr = "https://github.com/a/b/pull/1410"
        #expect(LinkLookup.isWeakTitle("b#1410", url: pr))
        #expect(LinkLookup.isWeakTitle("#1410", url: pr))
        #expect(LinkLookup.isWeakTitle("PR", url: pr))
        #expect(LinkLookup.isWeakTitle("this pr", url: pr))
        #expect(!LinkLookup.isWeakTitle("Fix org anchoring race", url: pr))
    }
}
