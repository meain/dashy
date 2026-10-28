import Testing
@testable import DashyCore

@Test func markdownCutsAtTheLastBlankLineOutsideFences() {
    let c = MarkdownSplit.stableCut("one\n\ntwo\nmore\n\nthree")
    #expect(c?.head == "one\n\ntwo\nmore")
    #expect(c?.tail == "three")
}

@Test func markdownDoesNotCutInsideAFence() {
    let c = MarkdownSplit.stableCut("intro\n\n```go\nfunc a() {}\n\nfunc b() {}\n```\nafter")
    #expect(c?.head == "intro")
    #expect(c?.tail == "```go\nfunc a() {}\n\nfunc b() {}\n```\nafter")
    // A fence still open (streaming) is never split.
    #expect(MarkdownSplit.stableCut("```\na\n\nb")?.head == nil)
}

@Test func markdownWithoutBlankLinesHasNoCut() {
    #expect(MarkdownSplit.stableCut("just one paragraph\nwith two lines") == nil)
    #expect(MarkdownSplit.stableCut("\n\nleading blank")?.head == "")
    #expect(MarkdownSplit.stableCut("trailing\n  \t") == nil)
    #expect(MarkdownSplit.stableCut("a\r\n\r\nb")?.tail == "b")
}
