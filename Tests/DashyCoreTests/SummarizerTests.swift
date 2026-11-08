import Foundation
import Testing
@testable import DashyCore

@Test func cleansASummaryLine() {
    #expect(Summarizer.cleanLine("**Fixed** the login `timeout`.\nSecond line") == "Fixed the login timeout.")
    #expect(Summarizer.cleanLine("  \"Needs your OK to delete 3 files\"  ") == "Needs your OK to delete 3 files")
    #expect(Summarizer.cleanLine("   \n  ") == nil)
    #expect(Summarizer.cleanLine("Status: Tests pass") == "Tests pass")
    #expect(Summarizer.cleanLine(String(repeating: "word ", count: 80))!.count <= 160)
}

@Test func cleansSuggestedReplies() {
    let raw = "1. Run the tests.\n- Yes, go ahead\n• \"Commit it\"\n2) run the tests\n"
    #expect(Summarizer.cleanReplies(raw) == ["Run the tests", "Yes, go ahead", "Commit it"])
    #expect(Summarizer.cleanReplies("A reply that is far too long to fit on a quick reply chip at all").isEmpty)
    #expect(Summarizer.cleanReplies("a\nb\nc\nd") == ["a", "b", "c"])
}

@Test func cleansAWorkspaceName() {
    #expect(Summarizer.cleanSlug("`Fix-Login_Timeout`\n") == "fix-login-timeout")
    #expect(Summarizer.cleanSlug("add retry logic to the http client now") == "add-retry-logic-to")
    #expect(Summarizer.cleanSlug("!!!") == nil)
}

@Test func dropsRepliesThatDuplicateChips() {
    let raw = "Run the tests.\nCommit changes\nShow the diff\nSummarize it\nExplain why"
    #expect(Summarizer.cleanReplies(raw, excluding: ["Run tests", "Commit", "Summarize"]) == ["Show the diff", "Explain why"])
}
