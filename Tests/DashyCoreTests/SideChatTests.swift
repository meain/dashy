import Foundation
import Testing
@testable import DashyCore

@Test func sideChatRecordRoundTrips() throws {
    let tool = SideToolRecord(id: "t1", kind: "read", name: "Read", title: "Read", subject: "a.go", failed: false, refused: false)
    let rec = SideChatRecord(id: UUID(), sessionId: "s1", createdAt: Date(timeIntervalSince1970: 1000), turns: [
        SideTurnRecord(question: "why?\nmore", answer: "because", askedAt: Date(timeIntervalSince1970: 2000), error: nil, tools: [tool]),
    ])
    let back = try JSONDecoder().decode(SideChatRecord.self, from: JSONEncoder().encode(rec))
    #expect(back == rec)
    #expect(back.title == "why?")
    #expect(back.updatedAt == Date(timeIntervalSince1970: 2000))
}

@MainActor @Test func sideChatIsRebuiltFromItsRecord() {
    let rec = SideChatRecord(id: UUID(), sessionId: "s1", createdAt: Date(), turns: [
        SideTurnRecord(question: "q", answer: "a", askedAt: Date(), error: nil, tools: [
            SideToolRecord(id: "t", kind: "edit", name: "Edit", title: "Edit", subject: "x", failed: false, refused: true),
        ]),
    ])
    let chat = SideChat(agentId: UUID(), agentTitle: "t", record: rec) { _ in throw ControlError("no") }
    #expect(chat.id == rec.id)
    #expect(chat.turns.count == 1)
    #expect(chat.turns[0].tools[0].refused)
    #expect(chat.transcript == "Q: q\nA: a")
    #expect(chat.record == rec)
}
