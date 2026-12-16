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
        // A repost is a fresh post: its age restarts instead of inheriting the replaced entry's.
        let later = Date().addingTimeInterval(35 * 86400)
        let (e3, _) = try store.postBoard(from: ss[0], title: "Report 3", summary: "s", body: "b", kind: "result", key: "daily", links: [], buttons: [], ttlDays: nil, now: later)
        #expect(e3.createdAt == later)
        for i in 0..<(BoardLimits.postsPerAgentPerDay - 1) {
            try store.postBoard(from: ss[0], title: "p\(i)", summary: "s", body: "b", kind: "result", key: nil, links: [], buttons: [], ttlDays: nil)
        }
        #expect(throws: ControlError.self) {
            try store.postBoard(from: ss[0], title: "one too many", summary: "s", body: "b", kind: "result", key: nil, links: [], buttons: [], ttlDays: nil)
        }
    }

    @Test func updateEditsInPlaceAndKeepsTheThread() async throws {
        let (store, ss, h) = boardStore(["A", "B"])
        let (e, _) = try store.postBoard(from: ss[0], title: "T", summary: "s", body: "old", kind: "result", key: "k", links: [], buttons: [], ttlDays: nil)
        try store.replyBoard(e.shortId, from: ss[0], text: "note")
        store.markBoard(e.id, unread: false, done: true)
        let a: JSONValue = ["agent": .string(ss[0].id.uuidString)]
        let r = try await h.handle("board.update", a.setting("id", .string(e.shortId)).setting("body", "new").setting("summary", "fresh"))
        #expect(r["id"]?.stringValue == e.shortId && r["replies"]?.intValue == 1)
        #expect(store.board.count == 1 && store.board[0].id == e.id)
        #expect(store.board[0].body == "new" && store.board[0].summary == "fresh" && store.board[0].title == "T")
        #expect(store.board[0].unread && !store.board[0].done && store.board[0].createdAt == e.createdAt)
        // Another source can't edit it, and bad input is refused.
        let b: JSONValue = ["agent": .string(ss[1].id.uuidString)]
        await #expect(throws: ControlError.self) { _ = try await h.handle("board.update", b.setting("id", .string(e.shortId)).setting("body", "x")) }
        await #expect(throws: ControlError.self) { _ = try await h.handle("board.update", a.setting("id", .string(e.shortId)).setting("kind", "loud")) }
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

    @Test func entriesLiveInOneFileEachAndComeBackOnRestore() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("board-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let persistence = Persistence(url: dir.appendingPathComponent("state.json"))
        let store = AgentStore(persistence: persistence)
        let s = AgentSession(record: AgentRecord(title: "Poster", cwd: "/tmp", projectPath: "/tmp"))
        store.load(fixtures: [s])
        let (a, _) = try store.postBoard(from: s, title: "A", summary: "s", body: "b", kind: "result", key: nil, links: [], buttons: [], ttlDays: nil)
        let (b, _) = try store.postBoard(from: s, title: "B", summary: "s", body: "b", kind: "result", key: nil, links: [], buttons: [], ttlDays: nil)
        store.markBoard(a.id, unread: false, done: true)
        store.removeBoard(b.id)
        store.boardFiles?.flush()

        let files = try #require(store.boardFiles)
        let live = FileManager.default.enumerator(at: files.entriesDirectory, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }.filter { $0.pathExtension == "json" } ?? []
        #expect(live.count == 1 && live[0].lastPathComponent == "\(a.id.uuidString.lowercased()).json")

        let back = AgentStore(persistence: persistence)
        back.restore()
        #expect(back.board.map(\.title) == ["A"] && back.board[0].done)
    }

    @Test func expiredEntriesMoveToTheArchiveFolder() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("board-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AgentStore(persistence: Persistence(url: dir.appendingPathComponent("state.json")))
        let s = AgentSession(record: AgentRecord(title: "Poster", cwd: "/tmp", projectPath: "/tmp"))
        store.load(fixtures: [s])
        let past = Date().addingTimeInterval(-40 * 86400)
        let (old, _) = try store.postBoard(from: s, title: "old", summary: "s", body: "b", kind: "fyi", key: nil, links: [], buttons: [], ttlDays: 1, now: past)
        try store.postBoard(from: s, title: "new", summary: "s", body: "b", kind: "fyi", key: nil, links: [], buttons: [], ttlDays: nil)
        store.boardFiles?.flush()
        let files = try #require(store.boardFiles)
        #expect(store.board.map(\.title) == ["new"])
        let archived = files.url(old.id, createdAt: old.createdAt, in: files.archiveDirectory)
        #expect(FileManager.default.fileExists(atPath: archived.path))
        #expect(!FileManager.default.fileExists(atPath: files.url(old.id, createdAt: old.createdAt, in: files.entriesDirectory).path))
    }

    @Test func expiredEntriesAreDroppedAndBoardIsNotInStateJson() throws {
        let (store, ss, _) = boardStore()
        let past = Date().addingTimeInterval(-40 * 86400)
        try store.postBoard(from: ss[0], title: "old", summary: "s", body: "b", kind: "fyi", key: nil, links: [], buttons: [], ttlDays: 1, now: past)
        try store.postBoard(from: ss[0], title: "new", summary: "s", body: "b", kind: "fyi", key: nil, links: [], buttons: [], ttlDays: nil)
        #expect(store.board.map(\.title) == ["new"])

        // Entries are files of their own; a leftover `board` key in an old state.json is ignored.
        let data = try JSONEncoder().encode(PersistedState())
        #expect(!String(decoding: data, as: UTF8.self).contains("\"board\""))
        var withOld = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        withOld["board"] = [["junk": 1]]
        _ = try JSONDecoder().decode(PersistedState.self, from: JSONSerialization.data(withJSONObject: withOld))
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
        for n in ["board_post", "board_update", "board_reply", "board_list", "board_read", "board_retract", "archive_when_done"] { #expect(names.contains(n)) }
        let server = MCPServer(agentId: "abc")
        #expect(try server.command("archive_when_done", [:]).0 == "archive.later")
        #expect(try server.command("board_post", ["title": "t", "body": "b"]).0 == "board.post")
    }
}
