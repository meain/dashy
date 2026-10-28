import Foundation
import Testing
@testable import DashyCore

@Test func summaryBlockRoundTripsThroughTheLog() {
    let body = ConversationSummary.body(summary: "  Did X.\n", userMessages: ["first", "second"])
    let parts = ConversationSummary.split(ConversationSummary.block(for: body) + "next message")
    #expect(parts?.summary == body)
    #expect(parts?.rest == "next message")
}

@Test func splitLeavesOrdinaryMessagesAlone() {
    #expect(ConversationSummary.split("just a message") == nil)
    // An opening line without its closing line isn't a summary block.
    #expect(ConversationSummary.split(ConversationSummary.opening + "\nno end") == nil)
}

@Test func requestQuotesTheStartOfTheAnchorOnOneLine() {
    let anchor = "Line one of the reply that is long enough to be cut somewhere after the eightieth character.\nLine two"
    let req = ConversationSummary.request(anchor: anchor, firstUserMessage: nil, userMessageCount: 0)
    let firstLine = String(anchor.split(separator: "\n")[0])
    #expect(firstLine.count > 80)
    #expect(req.contains("began \"\(firstLine.prefix(80))\"."))
    #expect(!req.contains(String(firstLine.prefix(81))))
    #expect(!req.contains("Line two"))
    // A quote inside the anchor can't end the quoted part early.
    let quoted = ConversationSummary.request(anchor: "He said \"hi\" and left", firstUserMessage: nil, userMessageCount: 0)
    #expect(quoted.contains("began \"He said 'hi' and left\""))
}

@Test func requestNamesTheRangeByItsFirstUserMessageAndSize() {
    // Agent replies are often identical ("ok"), so the first user message in the range is quoted too.
    let one = ConversationSummary.request(anchor: "ok", firstUserMessage: "Decision: the TTL is 90", userMessageCount: 1)
    #expect(one.contains("after your message that began \"ok\""))
    #expect(one.contains("starts with the user's message that began \"Decision: the TTL is 90\""))
    #expect(one.contains("holds 1 user message in all"))
    let many = ConversationSummary.request(anchor: "ok", firstUserMessage: "a\nb", userMessageCount: 3)
    #expect(many.contains("began \"a b\""))
    #expect(many.contains("holds 3 user messages in all"))
}

@Test func bodyQuotesUserMessagesWordForWordAndCapsLongOnes() {
    let long = String(repeating: "x", count: ConversationSummary.quoteLimit + 50)
    let body = ConversationSummary.body(summary: "Summary.", userMessages: ["one\ntwo", "  ", long])
    #expect(body.hasPrefix("Summary.\n\nThe user's messages in that part, word for word:\n- one\n  two\n- "))
    #expect(body.hasSuffix(String(repeating: "x", count: ConversationSummary.quoteLimit) + "…"))
    #expect(!body.contains("- \n"))
    // No user messages, no section.
    #expect(ConversationSummary.body(summary: "Only this.\n", userMessages: []) == "Only this.")
}

@MainActor
@Test func pendingSummaryGoesInFrontOfTheNextPromptOnce() {
    let s = AgentSession.fixture(record: rec(), updates: [])
    let plain = s.takePromptBlocks([.text("hi")])
    #expect(plain.count == 1)

    s.record.pendingSummary = "S"
    let first = s.takePromptBlocks([.text("hi")])
    #expect(first.count == 2)
    #expect(first[0].text == ConversationSummary.block(for: "S"))
    #expect(first[1].text == "hi")
    #expect(s.record.pendingSummary == nil)
    #expect(s.takePromptBlocks([.text("again")]).count == 1)
}

@MainActor
@Test func summarizeIsOnlyOfferedWhereMessagesFollow() {
    let read = SessionUpdate.toolCall(ToolCallFields(toolCallId: "t1", title: "Read", kind: .read, status: .completed))
    let s = AgentSession.fixture(record: rec(), updates: [
        chunk("agent_message_chunk", "one", "m1"), read, chunk("agent_message_chunk", "two", "m2"),
    ], prompts: ["hi"])
    #expect(s.entries.map(\.kind) == [.user, .agent, .tool("t1"), .agent])
    #expect(s.canSummarize(from: s.entries[1].id))
    // Nothing follows the last message, and a user message can't anchor.
    #expect(!s.canSummarize(from: s.entries[3].id))
    #expect(!s.canSummarize(from: s.entries[0].id))
    #expect(s.summarizableEntryIds() == [s.entries[1].id])

    // The anchor needs a message id to fork at.
    let noId = AgentSession.fixture(record: rec(), updates: [
        chunk("agent_message_chunk", "one"), read, chunk("agent_message_chunk", "two", "m2"),
    ], prompts: ["hi"])
    #expect(noId.entries[1].messageId == nil)
    #expect(!noId.canSummarize(from: noId.entries[1].id))
    #expect(noId.summarizableEntryIds().isEmpty)
}

@MainActor
@Test func summarizeIsNotOfferedWhileTheAgentWorks() {
    let s = AgentSession.fixture(record: rec(), updates: [
        chunk("agent_message_chunk", "one", "m1"), chunk("agent_message_chunk", "two", "m2"),
    ], prompts: ["hi"], working: true)
    #expect(!s.canSummarize(from: s.entries[1].id))
    #expect(s.summarizableEntryIds().isEmpty)
}

@MainActor
@Test func summaryMessagesInTheLogBecomeSummaryEntries() {
    let sent = ConversationSummary.block(for: "S") + "next"
    let s = AgentSession.fixture(record: rec(), updates: [], prompts: [sent, "plain", ConversationSummary.block(for: "T")])
    s.splitSummaryMessages()
    #expect(s.entries.map(\.kind) == [.summary, .user, .user, .summary])
    #expect(s.entries.map(\.text) == ["S", "next", "plain", "T"])
}

@Test func pendingSummarySurvivesPersistence() throws {
    var r = rec()
    let plain = try JSONDecoder().decode(AgentRecord.self, from: JSONEncoder().encode(r))
    #expect(plain.pendingSummary == nil)
    r.pendingSummary = "S"
    let back = try JSONDecoder().decode(AgentRecord.self, from: JSONEncoder().encode(r))
    #expect(back.pendingSummary == "S")
}
