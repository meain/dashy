import Foundation
import Testing
@testable import DashyCore

@Suite struct LinkRouterTests {
    private func parse(_ s: String) throws -> LinkAction { try LinkRouter.parse(URL(string: s)!) }

    @Test func newLinkCarriesEveryField() throws {
        let a = try parse("dashy://new?project=%2FUsers%2Fme%2Fapp&isolation=jj&mode=plan&model=sonnet&effort=low&title=PR%20review&prompt=Review%20my%20PRs%20%26%20list%20blockers")
        #expect(a == .new(LinkNew(prompt: "Review my PRs & list blockers", project: "/Users/me/app", isolation: .jjWorkspace,
                                  mode: "plan", model: "sonnet", effort: "low", title: "PR review")))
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

    @Test func debugSchemeWorksToo() throws {
        #expect(try parse("dashy-debug://new?prompt=x") == .new(LinkNew(prompt: "x")))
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
