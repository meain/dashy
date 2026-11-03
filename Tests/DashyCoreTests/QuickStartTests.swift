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
