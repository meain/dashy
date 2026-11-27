import Foundation
import Testing
@testable import DashyCore

/// The phone publisher without a socket: a sink channel, fixture agents and direct `tick()` calls.
@Suite(.serialized) @MainActor struct RemotePublishTests {
    final class Frames: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [JSONValue] = []
        func add(_ s: String) { if let v = try? JSONValue.parse(Data(s.utf8)) { lock.withLock { list.append(v) } } }
        var all: [JSONValue] { lock.withLock { list } }
        var count: Int { lock.withLock { list.count } }
        func events(_ name: String) -> [JSONValue] { all.filter { $0["event"]?.stringValue == name }.compactMap { $0["data"] } }
    }

    struct Phone {
        let host: RemoteHost
        let channel: RemoteChannel
        let frames: Frames
        var nextId = 1

        /// Send a command and wait for its reply.
        mutating func call(_ cmd: String, _ args: JSONValue = [:]) async throws -> JSONValue {
            let id = nextId
            nextId += 1
            channel.deliver(JSONValue.object(["id": .int(id), "cmd": .string(cmd), "args": args]).compactString)
            // Generous: other suites share the main actor when the whole run is in parallel.
            for _ in 0..<3000 {
                if let r = frames.all.first(where: { $0["id"]?.intValue == id }) {
                    guard r["ok"]?.boolValue == true else { throw ControlError(r["error"]?.stringValue ?? "failed") }
                    return r["result"] ?? .null
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            throw ControlError("no reply to \(cmd)")
        }
    }

    /// A host (not started: the test drives `tick()`) with a paired phone.
    func makePhone(_ sessions: [AgentSession]) async throws -> Phone {
        let store = AgentStore(persistence: nil)
        store.load(fixtures: sessions)
        let host = RemoteHost(store: store, devices: RemoteDevices(url: nil))
        let frames = Frames()
        let ch = RemoteChannel(sink: { frames.add($0) })
        host.attach(ch)
        host.newPairCode()
        var phone = Phone(host: host, channel: ch, frames: frames)
        _ = try await phone.call("pair", ["code": .string(host.pairCode!.code), "name": "P"])
        for _ in 0..<3000 where frames.events("agents").isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!frames.events("agents").isEmpty)
        return phone
    }

    static func plain(_ n: Int) -> [AgentSession] {
        (0..<n).map { AgentSession(record: AgentRecord(title: "Agent \($0)", cwd: "/tmp/x", projectPath: "/tmp/x")) }
    }

    /// An agent with `turns` turns, each a long command output, an edit and a reply.
    static func long(turns: Int) -> AgentSession {
        var updates: [SessionUpdate] = []
        let output = String(repeating: "line of build output\n", count: 300)
        let old = (0..<60).map { "old \($0)" }.joined(separator: "\n")
        let new = (0..<60).map { $0 % 3 == 0 ? "new \($0)" : "old \($0)" }.joined(separator: "\n")
        for k in 0..<turns {
            updates.append(.toolCall(ToolCallFields(toolCallId: "run\(k)", title: "make test", kind: .execute, status: .completed,
                                                    content: [.content(.text(output))], rawInput: ["command": "make test"])))
            updates.append(.toolCall(ToolCallFields(toolCallId: "edit\(k)", title: "Edit", kind: .edit, status: .completed,
                                                    content: [.diff(path: "/tmp/x/f\(k % 7).swift", oldText: old, newText: new)])))
            updates.append(.agentMessageChunk(.text("Reply \(k): fixed it and the tests pass."), messageId: "m\(k)"))
        }
        return AgentSession.fixture(record: AgentRecord(title: "Long", cwd: "/tmp/x", projectPath: "/tmp/x"), updates: updates,
                                    prompts: ["Start"])
    }

    @Test func anIdleTickSendsNothingAndBuildsNoCard() async throws {
        let sessions = Self.plain(15)
        var phone = try await makePhone(sessions)
        _ = try await phone.call("open", ["agent": .string(sessions[0].id.uuidString)])
        phone.host.tick()  // settles anything the open itself changed
        let before = phone.frames.count
        phone.host.stats = .init()
        for _ in 0..<20 { phone.host.tick() }
        #expect(phone.host.stats.cardBuilds == 0)
        #expect(phone.host.stats.threadBuilds == 0)
        #expect(phone.frames.count == before)
    }

    @Test func aChangeReachesThePhoneAndRebuildsOnlyItsCard() async throws {
        let sessions = Self.plain(15)
        var phone = try await makePhone(sessions)
        _ = try await phone.call("open", ["agent": .string(sessions[4].id.uuidString)])
        phone.host.tick()
        phone.host.stats = .init()
        let lists = phone.frames.events("agents").count

        sessions[4].addFixtureEntry(TranscriptEntry(kind: .agent, text: "fresh reply", turn: 1))
        phone.host.tick()
        #expect(phone.host.stats.cardBuilds == 1)
        let list = try #require(phone.frames.events("agents").dropFirst(lists).first)
        let card = list["agents"]?.arrayValue?.first { $0["id"]?.stringValue == sessions[4].id.uuidString }
        #expect(card?["lastMessage"]?.stringValue == "fresh reply")
        #expect(list["agents"]?.arrayValue?.count == 15)
        let thread = try #require(phone.frames.events("thread").last)
        #expect(thread["entries"]?.arrayValue?.map { $0["text"]?.stringValue } == ["fresh reply"])
        #expect(thread["total"]?.intValue == 1)

        // Another agent changing doesn't touch the open thread.
        phone.host.stats = .init()
        sessions[9].record.title = "Renamed"
        phone.host.tick()
        #expect(phone.host.stats.cardBuilds == 1 && phone.host.stats.threadBuilds == 0)
        #expect(phone.frames.events("agents").last?["agents"]?.arrayValue?.contains { $0["title"]?.stringValue == "Renamed" } == true)

        // A new agent, then a removed one, change the list.
        phone.host.store.load(fixtures: Array(sessions.prefix(3)))
        phone.host.tick()
        #expect(phone.frames.events("agents").last?["agents"]?.arrayValue?.count == 3)
    }

    @Test func theThreadSendsTheSameAsAFullRebuild() async throws {
        let s = Self.long(turns: 40)
        var phone = try await makePhone([s])
        let opened = try await phone.call("open", ["agent": .string(s.id.uuidString)])
        let total = try #require(opened["total"]?.intValue)
        phone.host.tick()
        let threads = phone.frames.events("thread").count
        s.addFixtureEntry(TranscriptEntry(kind: .agent, text: "tail", turn: 2))
        phone.host.tick()
        let t = try #require(phone.frames.events("thread").dropFirst(threads).first)
        #expect(t["entries"]?.arrayValue?.count == 1)
        // Byte-for-byte what a fresh encode of that entry gives.
        let encoded = try #require(RemoteJSON.entries(s, from: total, to: total + 1).first)
        #expect(t["entries"]?[0] == (try JSONValue.parse(Data(encoded.compactString.utf8))))
        #expect(t["total"]?.intValue == total + 1)
        // Through the wire format, as the phone sees it (0.0 comes back as 0).
        let fresh = try JSONValue.parse(Data(RemoteJSON.meta(s, handler: phone.host.handler).compactString.utf8))
        if let sent = t["meta"], sent != fresh {
            let keys = (fresh.objectValue ?? [:]).keys.filter { sent[$0] != fresh[$0] }
            Issue.record("meta differs in \(keys): sent \(keys.map { sent[$0] ?? .null }) fresh \(keys.map { fresh[$0] ?? .null })")
        }
        // A resync with nothing changed sends nothing.
        let n = phone.frames.count
        phone.host.tick()
        #expect(phone.frames.count == n)
    }

    /// Timing harness: 15 agents, one with a long transcript open on the phone. Prints the per-tick cost of
    /// the old publisher (rebuild every card and the open thread's window and meta, then compare) next to the
    /// new one, idle and while one agent streams.
    @Test func tickTiming() async throws {
        let long = Self.long(turns: 300)
        let sessions = [long] + Self.plain(14)
        var phone = try await makePhone(sessions)
        _ = try await phone.call("open", ["agent": .string(long.id.uuidString)])
        phone.host.tick()
        let h = phone.host
        let rounds = 40

        func ms(_ body: () -> Void) -> Double {
            let start = ContinuousClock.now
            for _ in 0..<rounds { body() }
            let d = ContinuousClock.now - start
            return Double(d.components.attoseconds) / 1e15 / Double(rounds) + Double(d.components.seconds) * 1000 / Double(rounds)
        }
        var lastList: JSONValue = .null
        var lastMeta: JSONValue = .null
        let old = ms {
            // The old tick, verbatim in effect.
            let list = JSONValue.array(h.store.agents.filter { !$0.isSubagent }.map { RemoteJSON.card($0, handler: h.handler) })
            if list != lastList { lastList = list }
            let total = long.entries.count
            _ = RemoteJSON.entries(long, from: max(0, total - 60), to: total)
            let meta = RemoteJSON.meta(long, handler: h.handler)
            if meta != lastMeta { lastMeta = meta }
        }
        h.stats = .init()
        let idle = ms { h.tick() }
        let idleBuilds = h.stats.cardBuilds
        var k = 0
        let streaming = ms {
            k += 1
            long.addFixtureEntry(TranscriptEntry(kind: .agent, text: "chunk \(k)", turn: 2))
            h.tick()
        }
        print(String(format: "remote-bench: entries=%d old tick %.3f ms, new idle tick %.4f ms (card builds %d), new streaming tick %.3f ms",
                     long.entries.count, old, idle, idleBuilds, streaming))
        #expect(idleBuilds == 0)
        #expect(idle < old)
    }

    @Test func aVersionSwitchResendsTheThreadAndKeepsWatching() async throws {
        let first = Self.long(turns: 3)
        let id = first.id
        first.record.recordBranch(from: "s1", to: "s2", kind: .rewind, leavingTurns: 3)
        var rec = first.record
        rec.sessionId = "s2"
        let second = AgentSession(record: rec)
        second.addFixtureEntry(TranscriptEntry(kind: .agent, text: "the other version", turn: 1))
        var phone = try await makePhone([first])
        _ = try await phone.call("open", ["agent": .string(id.uuidString)])
        phone.host.tick()
        let before = phone.frames.events("thread").count

        phone.host.store.putOnScreen(second, replacing: first, keepOutgoing: false)
        phone.host.tick()
        let t = try #require(phone.frames.events("thread").dropFirst(before).first)
        #expect(t["reset"]?.boolValue == true)
        #expect(t["entries"]?.arrayValue?.map { $0["text"]?.stringValue } == ["the other version"])
        #expect(t["meta"]?["versionCount"]?.intValue == 2)

        // The new session is the one being watched now.
        let n = phone.frames.events("thread").count
        second.addFixtureEntry(TranscriptEntry(kind: .agent, text: "and more", turn: 1))
        phone.host.tick()
        let next = try #require(phone.frames.events("thread").dropFirst(n).first)
        #expect(next["entries"]?.arrayValue?.map { $0["text"]?.stringValue } == ["and more"])
    }
}
