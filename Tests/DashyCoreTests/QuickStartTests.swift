import Foundation
import Testing
@testable import DashyCore

private func cand(_ path: String, _ slugs: [String] = [], jj: Bool = false, git: Bool = true) -> QuickStart.Candidate {
    .init(path: path, slugs: slugs, hasJJ: jj, hasGit: git)
}

@Test func slugsFromRemotesAndLinks() {
    #expect(QuickStart.slug(fromRemote: "git@github.com:Meain/Dashy.git") == "meain/dashy")
    #expect(QuickStart.slug(fromRemote: "https://github.com/meain/dashy") == "meain/dashy")
    #expect(QuickStart.slug(fromRemote: "https://github.com/o/r/pull/42") == "o/r")
    #expect(QuickStart.slug(fromRemote: "/local/path") == nil)
    #expect(QuickStart.slugs(in: "review (https://github.com/o/r/pull/42), please") == ["o/r"])
}

@Test func linkPicksTheRepoWithThatRemote() {
    let all = [cand("/a", ["x/y"]), cand("/b", ["o/r"])]
    #expect(QuickStart.matches(for: "review https://github.com/o/r/pull/1", in: all).map(\.path) == ["/b"])
    #expect(QuickStart.matches(for: "no link", in: all).isEmpty)
}

@Test func parsesAndValidatesTheAnswer() throws {
    let all = [cand("/a"), cand("/b", jj: true)]
    let plan = try QuickStart.parse("""
        Sure: {"project": "/b", "model": "opus", "mode": "bogus", "effort": "default", "isolation": "jj", "context": "  big PR "}
        """, candidates: all, linked: [])
    #expect(plan == QuickStartPlan(projectPath: "/b", model: "opus", mode: nil, effort: nil, isolation: .jjWorkspace, context: "big PR"))
}

@Test func fallsBackToTheLinkMatchAndDefaults() throws {
    let all = [cand("/a", ["o/r"])]
    let defaults = QuickStart.Defaults(isolation: .gitWorktree)
    let plan = try QuickStart.parse(#"{"project": "/nope", "isolation": "default"}"#, defaults: defaults, candidates: all, linked: all)
    #expect(plan.projectPath == "/a")
    #expect(plan.isolation == .gitWorktree)
    #expect(throws: QuickStart.Failure.self) { try QuickStart.parse(#"{"project": "/nope"}"#, candidates: all, linked: []) }
    #expect(throws: QuickStart.Failure.self) { try QuickStart.parse("not json", candidates: all, linked: []) }
}

@Test func isolationFollowsWhatTheRepoHas() throws {
    let gitOnly = [cand("/g")]
    let plan = try QuickStart.parse(#"{"project": "/g", "isolation": "jj"}"#, candidates: gitOnly, linked: [])
    #expect(plan.isolation == .gitWorktree)
    let plain = [cand("/p", git: false)]
    #expect(try QuickStart.parse(#"{"project": "/p", "isolation": "jj"}"#, candidates: plain, linked: []).isolation == .sameDirectory)
}

@Test func answersAreReturnedUnlessAnAgentWasForced() throws {
    let all = [cand("/a")]
    let raw = #"{"kind":"answer","answer":" About **1.4 billion**. ","sources":["https://x.org",""]}"#
    #expect(try QuickStart.outcome(raw, candidates: all, linked: []) == .answer("About **1.4 billion**.", sources: ["https://x.org"]))
    #expect(throws: QuickStart.Failure.self) { try QuickStart.outcome(#"{"kind":"answer","answer":""}"#, candidates: all, linked: []) }
    // ⌘↩: an answer is ignored and the agent fields are used (here missing, so it falls to the only link match).
    #expect(throws: QuickStart.Failure.self) { try QuickStart.outcome(raw, candidates: all, linked: [], forceAgent: true) }
    let agent = try QuickStart.outcome(#"{"kind":"agent","project":"/a","model":"opus"}"#, candidates: all, linked: [])
    // ⌘⇧↩: never an agent; a reply that is not JSON is the answer.
    #expect(try QuickStart.outcome("Just text.", candidates: all, linked: [], forceAnswer: true) == .answer("Just text.", sources: []))
    #expect(try QuickStart.outcome(raw, candidates: all, linked: [], forceAnswer: true) == .answer("About **1.4 billion**.", sources: ["https://x.org"]))
    #expect(agent == .agent(QuickStartPlan(projectPath: "/a", model: "opus")))
}

@Test func readsTheAnswerWhileItIsStillBeingWritten() {
    #expect(QuickStart.partialAnswer(in: #"{"kind":"agent","project":"/a"#) == nil)
    #expect(QuickStart.partialAnswer(in: #"{"kind":"answer","answer":"About **1.4"#) == "About **1.4")
    #expect(QuickStart.partialAnswer(in: #"{"kind":"answer","answer":"a \"b\"\nc é","sources":["x"]}"#) == "a \"b\"\nc é")
}

@Test func skipsChatterBeforeTheJSON() throws {
    let all = [cand("/a")]
    let raw = #"Let me look that up. {not json} {"kind":"answer","answer":"ok"}"#
    #expect(try QuickStart.outcome(raw, candidates: all, linked: []) == .answer("ok", sources: []))
}

@Test func helperMetaNarrowsTheTools() {
    let m = QuickStart.sessionMeta(system: "s", forceAgent: false)
    #expect(m["claudeCode"]?["options"]?["tools"]?.arrayValue?.compactMap(\.stringValue) == ["Bash", "WebSearch", "WebFetch"])
    #expect(m["claudeCode"]?["options"]?["persistSession"]?.boolValue == false)
    let allowed = m["claudeCode"]?["options"]?["allowedTools"]?.arrayValue?.compactMap(\.stringValue) ?? []
    #expect(allowed.contains("Bash(dashy-cli agents:*)") && allowed.contains("Bash(wc:*)") && allowed.contains("Bash(gh pr view:*)"))
    #expect(!allowed.contains { $0.hasPrefix("Bash(rm") || $0.hasPrefix("Bash(find") || $0.hasPrefix("Bash(fd") })
    #expect(m["systemPrompt"]?.stringValue == "s")
    let agent = QuickStart.sessionMeta(system: "s", forceAgent: true)
    #expect(agent["claudeCode"]?["options"]?["tools"]?.arrayValue?.compactMap(\.stringValue) == ["Bash"])
    #expect(agent["claudeCode"]?["options"]?["allowedTools"]?.arrayValue?.compactMap(\.stringValue).contains("Bash(wc:*)") == false)
    let open = QuickStart.sessionMeta(system: "s", forceAgent: false, forceAnswer: true)
    #expect(open["claudeCode"]?["options"]?["tools"] == nil)
    #expect(open["claudeCode"]?["options"]?["allowedTools"] == nil)
}

@Test func readsAStartTimeOnlyWhenItIsInTheFuture() throws {
    let all = [cand("/a")]
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = .current
    let now = cal.date(from: DateComponents(year: 2026, month: 11, day: 27, hour: 11, minute: 40))!
    let later = try QuickStart.parse(#"{"project": "/a", "startAt": "2026-11-28T09:00"}"#, candidates: all, linked: [], now: now)
    #expect(later.startAt == cal.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 9, minute: 0)))
    // Past, malformed, empty and absurdly far times are ignored: the agent just starts as usual.
    for bad in ["2026-11-27T09:00", "tomorrow", "", "2099-01-01T09:00"] {
        let plan = try QuickStart.parse(#"{"project": "/a", "startAt": "\#(bad)"}"#, candidates: all, linked: [], now: now)
        #expect(plan.startAt == nil)
    }
    #expect(try QuickStart.parse(#"{"project": "/a"}"#, candidates: all, linked: [], now: now).startAt == nil)
}

@Test func theHelperIsToldWhatTimeItIs() {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = .current
    let now = cal.date(from: DateComponents(year: 2026, month: 11, day: 27, hour: 11, minute: 40))!
    let text = QuickStart.input(text: "check the PR tomorrow", candidates: [cand("/a")], linked: [], now: now)
    #expect(text.contains("Now: Fri 2026-11-27 11:40 (UTC"))
    #expect(QuickStart.instructions.contains("startAt"))
}
