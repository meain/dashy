import Foundation
import Testing
@testable import DashyCore

@Test func sideChatAllowsOnlyReadOnlyCommands() {
    for ok in ["ls -la", "rg -n foo src | head -20", "git log --oneline -5", "git -C x diff", "jj log -r @", "cat a.txt 2>/dev/null",
               "find . -name '*.go'", "jj bookmark list", "git status && jj st"]
    {
        #expect(SideChat.isReadOnly(command: ok), "\(ok)")
    }
    for bad in ["rm -rf x", "echo hi > f", "cat a | tee b", "git commit -m x", "git push", "jj squash", "find . -delete", "ls $(rm x)",
                "jj bookmark set main", "curl http://x", "sed -i s/a/b/ f", "ls; rm x", ""]
    {
        #expect(!SideChat.isReadOnly(command: bad), "\(bad)")
    }
}

@Test func sideChatToolPolicy() {
    #expect(SideChat.allows(name: "Read", kind: .read, command: nil))
    #expect(SideChat.allows(name: "WebFetch", kind: .fetch, command: nil))
    #expect(SideChat.allows(name: "Bash", kind: .execute, command: "ls"))
    #expect(!SideChat.allows(name: "Bash", kind: .execute, command: "make"))
    #expect(!SideChat.allows(name: "Bash", kind: .execute, command: nil))
    #expect(!SideChat.allows(name: "Edit", kind: .edit, command: nil))
    #expect(!SideChat.allows(name: "Write", kind: .edit, command: nil))
    #expect(!SideChat.allows(name: "mcp__dashy__widget_show", kind: .other, command: nil))
    #expect(!SideChat.allows(name: nil, kind: .other, command: nil))
}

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
