import Foundation
import Testing
@testable import DashyCore

@Suite struct DocCommentTests {
    private let md = """
    # Rollout

    Canary runs **for 30 minutes** before widening
    to all regions.

    ## Rollback

    Canary runs for 10 minutes in staging.
    """

    @Test func findsQuoteAcrossMarkupAndLineBreaks() {
        let q = DocQuote(text: "Canary runs for 30 minutes before widening to all regions.")
        let r = DocAnchoring.sourceLines(of: q, in: md)
        #expect(r?.start == 3)
        #expect(r?.end == 4)
    }

    @Test func contextPicksBetweenRepeats() {
        let q = DocQuote(text: "Canary runs for 10 minutes", before: "Rollback")
        #expect(DocAnchoring.sourceLines(of: q, in: md)?.start == 8)
        let both = DocQuote(text: "Canary runs", before: "Rollback")
        #expect(DocAnchoring.sourceLines(of: both, in: md)?.start == 8)
    }

    @Test func missingQuoteIsNil() {
        #expect(DocAnchoring.sourceLines(of: DocQuote(text: "nothing like this"), in: md) == nil)
        #expect(DocAnchoring.sourceLines(of: DocQuote(text: "  "), in: md) == nil)
    }

    @Test func promptQuotesTheSelectionAndOldAnchorsStillDecode() throws {
        var a = CommentAnchor(path: "r.md", startLine: 3, endLine: 4, quoted: ["x"])
        a.doc = DocQuote(text: "for 30 minutes")
        let c = ReviewComment(agentId: UUID(), anchor: a, body: "make it an hour")
        let p = ReviewPrompt.build([c], replyTool: true)
        #expect(p.contains("Selected: \u{201C}for 30 minutes\u{201D}"))
        #expect(p.contains("source lines 3-4"))
        #expect(!p.contains("```"))
        let data = try JSONEncoder().encode(c)
        #expect(try JSONDecoder().decode(ReviewComment.self, from: data).anchor.doc?.text == "for 30 minutes")
        let old = ReviewComment(agentId: UUID(), anchor: CommentAnchor(path: "a", startLine: 1, endLine: 1, quoted: []), body: "b")
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as! [String: Any]
        var anchor = json["anchor"] as! [String: Any]
        anchor["doc"] = nil
        json["anchor"] = anchor
        let stripped = try JSONSerialization.data(withJSONObject: json)
        #expect(try JSONDecoder().decode(ReviewComment.self, from: stripped).anchor.doc == nil)
    }

    @Test func localImagesStayOnlyWhenAsked() {
        let md = "![shot](img.png)"
        #expect(!MarkdownHTML.html(md, web: true).contains("<img"))
        #expect(MarkdownHTML.html(md, web: true, localImages: true).contains("src=\"img.png\""))
        #expect(!MarkdownHTML.html("![x](javascript:alert(1))", web: true, localImages: true).contains("<img"))
    }
}
