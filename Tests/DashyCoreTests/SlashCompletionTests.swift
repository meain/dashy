import Foundation
import Testing
@testable import DashyCore

@Suite struct SlashCompletionTests {
    private func cmd(_ n: String) -> AvailableCommand { AvailableCommand(name: n, description: "") }

    @Test func tokenAtStart() {
        let t = SlashCompletion.token(in: "/ji", caret: 3)
        #expect(t?.range == NSRange(location: 0, length: 3))
        #expect(t?.query == "ji")
    }

    @Test func bareSlash() {
        #expect(SlashCompletion.token(in: "/", caret: 1)?.query == "")
    }

    @Test func midText() {
        let t = SlashCompletion.token(in: "please run /ji now", caret: 14)
        #expect(t?.range == NSRange(location: 11, length: 3))
        #expect(t?.query == "ji")
    }

    @Test func afterNewline() {
        #expect(SlashCompletion.token(in: "hi\n/ba", caret: 6)?.query == "ba")
    }

    @Test func caretBeforeSlashIsOutside() {
        #expect(SlashCompletion.token(in: "/foo", caret: 0) == nil)
        #expect(SlashCompletion.token(in: "hello /world", caret: 6) == nil)
    }

    @Test func caretPastEndIsClamped() {
        #expect(SlashCompletion.token(in: "/ji", caret: 99)?.query == "ji")
        #expect(SlashCompletion.token(in: "", caret: 5) == nil)
        #expect(SlashCompletion.token(in: "abc", caret: -4) == nil)
    }

    @Test func caretInsideWordKeepsWholeRange() {
        let t = SlashCompletion.token(in: "/jira now", caret: 3)
        #expect(t?.query == "ji")
        #expect(t?.range == NSRange(location: 0, length: 5))
    }

    @Test func pathsAndUrlsDontTrigger() {
        #expect(SlashCompletion.token(in: "see src/foo", caret: 11) == nil)
        #expect(SlashCompletion.token(in: "https://x.com/a", caret: 15) == nil)
    }

    @Test func emojiBeforeSlash() {
        let text = "😀 /ba"
        #expect(SlashCompletion.token(in: text, caret: (text as NSString).length)?.query == "ba")
    }

    @Test func applyKeepsSurroundingText() {
        let r = SlashCompletion.apply(cmd("jira"), to: "run /ji now", caret: 7)
        #expect(r.text == "run /jira  now")
        #expect(r.caret == 10)
    }

    @Test func applyWithoutTokenInsertsAtCaret() {
        let r = SlashCompletion.apply(cmd("bro"), to: "abc", caret: 0)
        #expect(r.text == "/bro abc")
        #expect(r.caret == 5)
    }

    @Test func matchesPrefixFirstAndCapped() {
        let all = ["jira", "bjix", "ji", "x1", "x2", "x3", "x4", "x5", "x6", "x7"].map(cmd)
        #expect(SlashCompletion.matches("/ji", caret: 3, in: all).map(\.name) == ["jira", "ji", "bjix"])
        #expect(SlashCompletion.matches("/", caret: 1, in: all).count == 8)
        #expect(SlashCompletion.matches("no slash", caret: 3, in: all).isEmpty)
    }
}
