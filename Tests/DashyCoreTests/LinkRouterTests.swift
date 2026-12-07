import Foundation
import Testing
@testable import DashyCore

@Suite struct LinkRouterTests {
    private func parse(_ s: String) throws -> LinkAction { try LinkRouter.parse(URL(string: s)!) }

    @Test func newLinkCarriesEveryField() throws {
        let a = try parse("dashy://new?project=%2FUsers%2Fme%2Fapp&isolation=jj&mode=plan&model=sonnet&effort=low&title=PR%20review&tag=oncall&prompt=Review%20my%20PRs%20%26%20list%20blockers")
        #expect(a == .new(LinkNew(prompt: "Review my PRs & list blockers", project: "/Users/me/app", isolation: .jjWorkspace,
                                  mode: "plan", model: "sonnet", effort: "low", title: "PR review", tag: "oncall")))
    }

    @Test func newLinkNeedsOnlyAPrompt() throws {
        #expect(try parse("dashy://new?prompt=hi") == .new(LinkNew(prompt: "hi")))
        #expect(throws: LinkError.self) { try parse("dashy://new?project=%2Ftmp") }
        #expect(throws: LinkError.self) { try parse("dashy://new?prompt=%20%20") }
    }

    @Test func unknownChoicesAreRefused() {
        #expect(throws: LinkError.self) { try parse("dashy://new?prompt=x&mode=bypassPermissions") }
        #expect(throws: LinkError.self) { try parse("dashy://new?prompt=x&model=gpt") }
        #expect(throws: LinkError.self) { try parse("dashy://new?prompt=x&isolation=docker") }
    }

    @Test func quickLink() throws {
        #expect(try parse("dashy://quick?prompt=Review%20https%3A%2F%2Fgithub.com%2Fo%2Fr%2Fpull%2F7") == .quick(prompt: "Review https://github.com/o/r/pull/7"))
        #expect(throws: LinkError.self) { try parse("dashy://quick") }
        let a = LinkAction.quick(prompt: "Fix CI on https://github.com/o/r/pull/7 & stop")
        #expect(try LinkRouter.parse(try LinkRouter.url(for: a)) == a)
    }

    @Test func sendAndOpen() throws {
        #expect(try parse("dashy://send?agent=a1b2&text=Draft%20reminders") == .send(agent: "a1b2", text: "Draft reminders"))
        #expect(try parse("dashy://open?agent=oncall&tab=widgets") == .open(agent: "oncall", tab: "widgets"))
        #expect(throws: LinkError.self) { try parse("dashy://send?agent=a1b2") }
        #expect(throws: LinkError.self) { try parse("dashy://open?agent=a&tab=nope") }
    }

    @Test func limitsAndUnknownLinks() {
        let long = String(repeating: "a", count: LinkRouter.maxText + 1)
        #expect(throws: LinkError.self) { try parse("dashy://send?agent=a1b2&text=\(long)") }
        #expect(throws: LinkError.self) { try parse("dashy://run/standup") }
        #expect(throws: LinkError.self) { try parse("dashy://pair?node=abc&code=1") }
        #expect(throws: LinkError.self) { try parse("https://example.com/new?prompt=x") }
    }

    @Test func agentHostPointsToOpen() {
        do { _ = try parse("dashy://agent/abcd1234"); Issue.record("should throw") }
        catch { #expect(String(describing: error).contains("dashy://open?agent=")) }
    }

    @Test func debugSchemeWorksToo() throws {
        #expect(try parse("dashy-debug://new?prompt=x") == .new(LinkNew(prompt: "x")))
    }

    @Test func builtLinksRoundTrip() throws {
        let actions: [LinkAction] = [
            .new(LinkNew(prompt: "Fix CI & make it green: 100% 100%\nthen stop", project: "/Users/me/my app", isolation: .gitWorktree,
                         mode: "plan", model: "opus", effort: "high", title: "CI → green")),
            .new(LinkNew(prompt: "hi")),
            .send(agent: "a1b2", text: "Picked: 1, 3\n\nNotes: use ?x=1&y=2"),
            .open(agent: "oncall", tab: "files"),
        ]
        for a in actions {
            let url = try LinkRouter.url(for: a)
            #expect(try LinkRouter.parse(url) == a)
        }
        #expect(try LinkRouter.url(for: .send(agent: "a", text: "x"), scheme: "dashy-debug").scheme == "dashy-debug")
        #expect(throws: LinkError.self) { try LinkRouter.url(for: .new(LinkNew(prompt: "x", mode: "bypass"))) }
        #expect(throws: LinkError.self) { try LinkRouter.url(for: .send(agent: "a", text: "")) }
    }

    @Test func agentMatching() throws {
        let a = UUID(), b = UUID()
        let agents = [(id: a, title: "PR report"), (id: b, title: "oncall triage")]
        #expect(try LinkRouter.match(a.uuidString, in: agents) == a)
        #expect(try LinkRouter.match(String(b.uuidString.prefix(6)), in: agents) == b)
        #expect(try LinkRouter.match("ONCALL TRIAGE", in: agents) == b)
        #expect(try LinkRouter.match("report", in: agents) == a)
        #expect(throws: LinkError.self) { try LinkRouter.match("nothing", in: agents) }
        #expect(throws: LinkError.self) { try LinkRouter.match("r", in: agents) }
    }
}
