import Foundation
import Testing
@testable import DashyCore

@MainActor
private func boardStore(_ titles: [String] = ["Poster"]) -> (AgentStore, [AgentSession], ControlHandler) {
    let store = AgentStore(persistence: nil)
    let sessions = titles.map { AgentSession(record: AgentRecord(title: $0, cwd: "/tmp", projectPath: "/tmp")) }
    store.load(fixtures: sessions)
    return (store, sessions, ControlHandler(store: store))
}

@Suite(.serialized) @MainActor struct BoardTests {
    @Test func postAndReadThroughTheHandler() async throws {
        let (store, ss, h) = boardStore()
        let me: JSONValue = ["agent": .string(ss[0].id.uuidString)]
        let r = try await h.handle("board.post", me.setting("title", "Sprint drift").setting("summary", "3 tickets stuck").setting("body", "## Tickets\n- DP-1"))
        let id = try #require(r["id"]?.stringValue)
        #expect(r["warnings"] == nil)
        #expect(store.board.count == 1 && store.unreadBoardCount == 1)
        #expect(store.board[0].agentTitle == "Poster" && store.board[0].kind == "fyi" && store.board[0].expiresAt != nil)

        let ls = try await h.handle("board.ls", me)
        #expect(ls.arrayValue?.first?["status"]?.stringValue == "unread")
        let read = try await h.handle("board.read", me.setting("id", .string(id)))
        #expect(read["body"]?.stringValue == "## Tickets\n- DP-1")

        // Posting doesn't archive: that is a separate call the agent makes.
        var archiveAsked = 0
        store.onArchiveWhenDone = { _ in archiveAsked += 1 }
        #expect(archiveAsked == 0)
        _ = try await h.handle("archive.later", me)
        #expect(archiveAsked == 1)
    }

    @Test func tickingABodyChecklistEditsTheEntryOnly() throws {
        let (store, ss, _) = boardStore()
        let (e, _) = try store.postBoard(from: ss[0], title: "T", summary: "s", body: "Todo\n- [ ] one\n- [x] two", kind: nil, key: nil, links: [], buttons: [], ttlDays: nil)
        store.toggleBoardLine(e.id, line: 1)
        store.toggleBoardLine(e.id, line: 2)
        store.toggleBoardLine(e.id, line: 0)  // not a box: no change
        #expect(store.board[0].body == "Todo\n- [x] one\n- [ ] two")
        #expect(store.board[0].replies.isEmpty)
    }

    @Test func badPostsAreRefusedAndWarned() async throws {
        let (store, ss, h) = boardStore()
        let me: JSONValue = ["agent": .string(ss[0].id.uuidString)]
        await #expect(throws: ControlError.self) { _ = try await h.handle("board.post", me.setting("title", "x").setting("body", "")) }
        await #expect(throws: ControlError.self) { _ = try await h.handle("board.post", me.setting("title", "x").setting("body", "y").setting("kind", "loud")) }
        let long = String(repeating: "a", count: 200)
        let r = try await h.handle("board.post", me.setting("title", "x").setting("body", "y").setting("summary", .string(long)))
        #expect(r["warnings"]?.arrayValue?.count == 1)
        #expect(store.board[0].summary.count == BoardLimits.summaryLength)
        let none = try await h.handle("board.post", me.setting("title", "d").setting("body", "y").setting("summary", "s").setting("kind", "decision"))
        #expect(none["warnings"]?.arrayValue?.count == 1)
    }

    @Test func keyReplacesAndTheDailyCapHolds() throws {
        let (store, ss, _) = boardStore()
        try store.postBoard(from: ss[0], title: "Report 1", summary: "s", body: "b", kind: "result", key: "daily", links: [], buttons: [], ttlDays: nil)
        try store.postBoard(from: ss[0], title: "Report 2", summary: "s", body: "b", kind: "result", key: "daily", links: [], buttons: [], ttlDays: nil)
        #expect(store.board.map(\.title) == ["Report 2"])
        for i in 0..<(BoardLimits.postsPerAgentPerDay - 1) {
            try store.postBoard(from: ss[0], title: "p\(i)", summary: "s", body: "b", kind: "result", key: nil, links: [], buttons: [], ttlDays: nil)
        }
        #expect(throws: ControlError.self) {
            try store.postBoard(from: ss[0], title: "one too many", summary: "s", body: "b", kind: "result", key: nil, links: [], buttons: [], ttlDays: nil)
        }
    }

    @Test func listIsScopedToTheCallersSource() async throws {
        let (store, ss, h) = boardStore(["A", "B"])
        try store.postBoard(from: ss[0], title: "from A", summary: "s", body: "b", kind: nil, key: nil, links: [], buttons: [], ttlDays: nil)
        try store.postBoard(from: ss[1], title: "from B", summary: "s", body: "b", kind: nil, key: nil, links: [], buttons: [], ttlDays: nil)
        let a: JSONValue = ["agent": .string(ss[0].id.uuidString)]
        #expect(try await h.handle("board.ls", a).arrayValue?.count == 1)
        #expect(try await h.handle("board.ls", a.setting("all", true)).arrayValue?.count == 2)
        // Another source's entry can't be retracted.
        let bId = store.board.first { $0.title == "from B" }!.shortId
        await #expect(throws: ControlError.self) { _ = try await h.handle("board.rm", a.setting("id", .string(bId))) }
    }

    @Test func userReplyWakesTheAgentAndTheAnswerLandsInTheThread() async throws {
        let (store, ss, h) = boardStore()
        let s = ss[0]
        let (e, _) = try store.postBoard(from: s, title: "T", summary: "s", body: "b", kind: nil, key: nil, links: [], buttons: [], ttlDays: nil)
        store.markBoard(e.id, unread: false)
        #expect(store.unreadBoardCount == 0)

        #expect(store.replyToBoard(e.id, text: "  more on item 2? ") == nil)
        #expect(store.board[0].replies.map(\.text) == ["more on item 2?"] && store.board[0].replies[0].isUser)
        #expect(store.boardWakes[s.id] == e.id)

        let me: JSONValue = ["agent": .string(s.id.uuidString)]
        _ = try await h.handle("board.reply", me.setting("id", .string(e.shortId)).setting("text", "Item 2 is…"))
        #expect(store.board[0].replies.count == 2 && !store.board[0].replies[1].isUser)
        #expect(store.board[0].unread && store.boardWakes[s.id] == nil)
    }

    @Test func archivedPosterIsBroughtBackAndDeletedOneGetsAFollowUp() async throws {
        let (store, ss, _) = boardStore()
        let s = ss[0]
        let (e, _) = try store.postBoard(from: s, title: "T", summary: "s", body: "b", kind: nil, key: nil, links: [], buttons: [], ttlDays: nil)
        await store.archive(s, removeWorkspace: false)
        #expect(store.agent(s.id) == nil)
        #expect(store.replyToBoard(e.id, text: "hi") == nil)
        #expect(store.agent(s.id) != nil && store.archived.isEmpty)

        // The entry survives the poster being deleted.
        let s2 = try #require(store.agent(s.id))
        await store.archive(s2, removeWorkspace: false)
        await store.deleteArchived(s.id)
        #expect(store.board.count == 1 && store.agent(s.id) == nil)
        #expect(BoardEntry.self == type(of: store.board[0]))
        #expect(AgentStore.followUpPrompt(store.board[0], text: "go on").contains("go on"))
    }

    @Test func expiredEntriesAreDroppedAndOldStateStillLoads() throws {
        let (store, ss, _) = boardStore()
        let past = Date().addingTimeInterval(-40 * 86400)
        try store.postBoard(from: ss[0], title: "old", summary: "s", body: "b", kind: "fyi", key: nil, links: [], buttons: [], ttlDays: 1, now: past)
        try store.postBoard(from: ss[0], title: "new", summary: "s", body: "b", kind: "fyi", key: nil, links: [], buttons: [], ttlDays: nil)
        #expect(store.board.map(\.title) == ["new"])

        // A state file written before the board existed has no `board` key.
        let data = try JSONEncoder().encode(PersistedState())
        #expect(!String(decoding: data, as: UTF8.self).contains("\"board\""))
        #expect(try JSONDecoder().decode(PersistedState.self, from: data).board == nil)
    }

    @Test func cliSideCommandsReplyMarkAndDelete() async throws {
        let (store, ss, h) = boardStore()
        let (e, _) = try store.postBoard(from: ss[0], title: "T", summary: "s", body: "b", kind: nil, key: nil, links: [], buttons: [], ttlDays: nil)
        // No agent argument: the user's view lists everything.
        #expect(try await h.handle("board.ls", [:]).arrayValue?.count == 1)
        let r = try await h.handle("board.say", ["id": .string(e.shortId), "text": "go on"])
        #expect(r["woke"]?.stringValue == "agent" && store.board[0].replies.count == 1)
        await #expect(throws: ControlError.self) { _ = try await h.handle("board.say", ["id": .string(e.shortId), "text": ""]) }
        _ = try await h.handle("board.mark", ["id": .string(e.shortId), "done": true, "unread": false])
        #expect(store.board[0].done && !store.board[0].unread)
        _ = try await h.handle("board.delete", ["id": .string(e.shortId)])
        #expect(store.board.isEmpty)
        await #expect(throws: ControlError.self) { _ = try await h.handle("board.read", ["id": "zzzzzzzz"]) }
    }

    @Test func toolsAreListedAndMapped() throws {
        let names = MCPServer.tools.map(\.name)
        for n in ["board_post", "board_reply", "board_list", "board_read", "board_retract", "archive_when_done"] { #expect(names.contains(n)) }
        let server = MCPServer(agentId: "abc")
        #expect(try server.command("archive_when_done", [:]).0 == "archive.later")
        #expect(try server.command("board_post", ["title": "t", "body": "b"]).0 == "board.post")
    }
}
