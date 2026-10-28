import Foundation
import Testing
@testable import DashyCore

@Suite struct RemoteUnitTests {
    @Test func websocketFramesRoundTrip() throws {
        for size in [0, 5, 125, 126, 70_000] {
            let payload = Data(repeating: 0x61, count: size)
            var wire = WS.encode(payload)
            let f = try #require(try WS.decode(&wire, maxSize: 1 << 20))
            #expect(f.opcode == 1 && f.fin && f.payload == payload)
            #expect(wire.isEmpty)
        }
    }

    @Test func decodesMaskedClientFramesAndWaitsForMoreBytes() throws {
        let mask: [UInt8] = [1, 2, 3, 4]
        let text = Array("hello".utf8)
        var frame = Data([0x81, 0x80 | UInt8(text.count)] + mask)
        frame.append(contentsOf: text.enumerated().map { $0.element ^ mask[$0.offset % 4] })
        var partial = frame.prefix(frame.count - 2)
        #expect(try WS.decode(&partial, maxSize: 100) == nil)
        var whole = frame
        let f = try #require(try WS.decode(&whole, maxSize: 100))
        #expect(String(decoding: f.payload, as: UTF8.self) == "hello")
    }

    @Test func handshakeKeyMatchesTheRFCExample() {
        #expect(WS.acceptKey("dGhlIHNhbXBsZSBub25jZQ==") == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
    }

    @Test func onlyPrivateAddressesPass() {
        #expect(PrivateNetwork.v4([192, 168, 1, 4]))
        #expect(PrivateNetwork.v4([10, 0, 0, 1]))
        #expect(PrivateNetwork.v4([172, 20, 0, 1]))
        #expect(PrivateNetwork.v4([100, 100, 1, 1]))
        #expect(PrivateNetwork.v4([127, 0, 0, 1]))
        #expect(!PrivateNetwork.v4([172, 32, 0, 1]))
        #expect(!PrivateNetwork.v4([100, 128, 0, 1]))
        #expect(!PrivateNetwork.v4([8, 8, 8, 8]))
    }

    @Test func pairingCodeIsSingleUseAndBurnsAfterFiveMisses() {
        let d = RemoteDevices(url: nil)
        let code = d.newPairCode()
        #expect(d.pair(code: "WRONG", name: "x") == nil)
        let ok = d.pair(code: code.lowercased(), name: " Pixel ")
        #expect(ok?.device.name == "Pixel")
        #expect(d.pair(code: code, name: "again") == nil)
        #expect(d.authenticate(token: ok!.token)?.id == ok!.device.id)
        #expect(d.authenticate(token: "nope") == nil)
        d.revoke(id: ok!.device.id)
        #expect(d.authenticate(token: ok!.token) == nil)

        let c2 = d.newPairCode()
        for _ in 0..<5 { _ = d.pair(code: "BAD", name: "x") }
        #expect(d.pair(code: c2, name: "late") == nil)
    }

    @Test func devicesPersistOnlyTheTokenHash() throws {
        let url = URL(fileURLWithPath: "/tmp/dashy-remote-\(UUID().uuidString.prefix(8)).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let d = RemoteDevices(url: url)
        let r = try #require(d.pair(code: d.newPairCode(), name: "Pixel"))
        let raw = try String(contentsOf: url, encoding: .utf8)
        #expect(!raw.contains(r.token))
        #expect(RemoteDevices(url: url).authenticate(token: r.token) != nil)
    }
}

/// A real loopback WebSocket against a RemoteHost on fixture agents.
@Suite(.serialized) @MainActor struct RemoteHostTests {
    final class Client: @unchecked Sendable {
        let task: URLSessionWebSocketTask
        var nextId = 1
        var events: [JSONValue] = []
        init(port: Int) {
            task = URLSession.shared.webSocketTask(with: URL(string: "ws://127.0.0.1:\(port)/ws")!)
            task.resume()
        }

        func read() async throws -> JSONValue {
            switch try await task.receive() {
            case .string(let s): return try JSONValue.parse(Data(s.utf8))
            case .data(let d): return try JSONValue.parse(d)
            @unknown default: throw ControlError("odd frame")
            }
        }

        func call(_ cmd: String, _ args: JSONValue = [:]) async throws -> JSONValue {
            let id = nextId
            nextId += 1
            try await task.send(.string(JSONValue.object(["id": .int(id), "cmd": .string(cmd), "args": args]).compactString))
            while true {
                let m = try await read()
                if m["id"]?.intValue == id {
                    if m["ok"]?.boolValue == true { return m["result"] ?? .null }
                    throw ControlError(m["error"]?.stringValue ?? "failed")
                }
                events.append(m)
            }
        }

        func event(_ name: String) async throws -> JSONValue {
            if let i = events.firstIndex(where: { $0["event"]?.stringValue == name }) { return events.remove(at: i)["data"] ?? .null }
            while true {
                let m = try await read()
                if m["event"]?.stringValue == name { return m["data"] ?? .null }
                events.append(m)
            }
        }
    }

    func makeHost(_ titles: [String]) async throws -> (RemoteHost, [AgentSession], Int) {
        let store = AgentStore(persistence: nil)
        let sessions = titles.map { AgentSession(record: AgentRecord(title: $0, cwd: "/tmp/x", projectPath: "/tmp/x")) }
        store.load(fixtures: sessions)
        let host = RemoteHost(store: store, devices: RemoteDevices(url: nil))
        let port = Int.random(in: 40000..<60000)
        host.start(port: port)
        for _ in 0..<50 where !host.isRunning { try await Task.sleep(for: .milliseconds(50)) }
        try #require(host.isRunning, "server didn't start: \(host.error ?? "")")
        return (host, sessions, port)
    }

    @Test func rejectsCommandsBeforeAuthAndWrongCodes() async throws {
        let (host, _, port) = try await makeHost(["A"])
        defer { host.stop() }
        let c = Client(port: port)
        await #expect(throws: ControlError.self) { _ = try await c.call("agents") }
        let c2 = Client(port: port)
        host.newPairCode()
        await #expect(throws: ControlError.self) { _ = try await c2.call("pair", ["code": "WRONGONE", "name": "x"]) }
    }

    @Test func pairsListsOpensAndApproves() async throws {
        let (host, sessions, port) = try await makeHost(["Fix login", "Write docs"])
        defer { host.stop() }
        sessions[0].addFixturePending(.permission(RequestPermissionRequest(
            sessionId: "s", toolCall: ToolCallFields(toolCallId: "t", title: "Run ls", rawInput: ["command": "rm -rf build"]),
            options: [PermissionOption(optionId: "no", name: "No", kind: .rejectOnce),
                      PermissionOption(optionId: "always", name: "Always", kind: .allowAlways),
                      PermissionOption(optionId: "yes", name: "Yes", kind: .allowOnce)])))

        host.newPairCode()
        let code = try #require(host.pairCode?.code)
        let c = Client(port: port)
        let paired = try await c.call("pair", ["code": .string(code), "name": "Pixel"])
        let token = try #require(paired["token"]?.stringValue)
        #expect(host.devices.all.count == 1)

        let first = try await c.event("agents")
        #expect(first["agents"]?.arrayValue?.count == 2)
        let fixing = first["agents"]?.arrayValue?.first { $0["title"]?.stringValue == "Fix login" }
        #expect(fixing?["state"]?.stringValue == "needs-you")
        #expect(fixing?["pendingRequests"]?[0]?["command"]?.stringValue == "rm -rf build")

        // A second connection can use the token.
        let c2 = Client(port: port)
        let hello = try await c2.call("hello", ["protocol": 1, "token": .string(token)])
        #expect(hello["device"]?["name"]?.stringValue == "Pixel")

        let id = try #require(fixing?["id"]?.stringValue)
        let opened = try await c2.call("open", ["agent": .string(id)])
        #expect(opened["agent"]?["title"]?.stringValue == "Fix login")
        #expect(opened["total"]?.intValue == 0)

        await #expect(throws: ControlError.self) { _ = try await c2.call("approve", ["agent": .string(id), "option": "always"]) }
        await #expect(throws: ControlError.self) { _ = try await c2.call("delete", ["agent": .string(id)]) }
        await #expect(throws: ControlError.self) { _ = try await c2.call("start", ["project": "/etc", "prompt": "x"]) }

        _ = try await c2.call("approve", ["agent": .string(id)])
        #expect(sessions[0].allPending.isEmpty)
        var cleared = false
        for _ in 0..<10 {
            let ev = try await c2.event("agents")
            if ev["agents"]?.arrayValue?.first(where: { $0["id"]?.stringValue == id })?["pending"]?.intValue == 0 { cleared = true; break }
        }
        #expect(cleared)

        host.revoke(host.devices.all[0].id)
        await #expect(throws: (any Error).self) { _ = try await Client(port: port).call("hello", ["protocol": 1, "token": .string(token)]) }
    }

    @Test func extraScreensHaveData() async throws {
        let (host, sessions, port) = try await makeHost(["Alpha"])
        defer { host.stop() }
        host.newPairCode()
        let c = Client(port: port)
        _ = try await c.call("pair", ["code": .string(host.pairCode!.code), "name": "P"])
        let id = sessions[0].id.uuidString

        let archived = try await c.call("agents", ["archived": true])
        #expect(archived["agents"]?.arrayValue?.isEmpty == true)
        let replies = try await c.call("quick-replies")
        #expect(replies["replies"]?.arrayValue?.count == ChipPrompt.allCases.count)
        let schedules = try await c.call("schedules")
        #expect(schedules["schedules"]?.arrayValue?.isEmpty == true)
        let files = try await c.call("files", ["agent": .string(id)])
        #expect(files["files"]?.arrayValue?.isEmpty == true)
        let diff = try await c.call("diff", ["agent": .string(id), "path": "x.swift"])
        #expect(diff["lines"]?.arrayValue?.isEmpty == true)
        let opened = try await c.call("open", ["agent": .string(id)])
        #expect(opened["meta"]?["config"]?.arrayValue != nil)
        #expect(opened["meta"]?["links"]?.arrayValue != nil)
        await #expect(throws: ControlError.self) { _ = try await c.call("set", ["agent": .string(id), "option": "mode", "value": "x"]) }
        await #expect(throws: ControlError.self) { _ = try await c.call("schedule", ["name": "none", "action": "delete"]) }
    }

    @Test func servesTheWebClientAndStreamsThreadUpdates() async throws {
        let (host, sessions, port) = try await makeHost(["Chatty"])
        defer { host.stop() }
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/")!)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let (body, resp) = try await URLSession.shared.data(for: req)
        #expect((resp as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: body, as: UTF8.self).contains("<html"))

        host.newPairCode()
        let c = Client(port: port)
        _ = try await c.call("pair", ["code": .string(host.pairCode!.code), "name": "P"])
        let id = sessions[0].id.uuidString
        _ = try await c.call("open", ["agent": .string(id)])
        sessions[0].addFixtureEntry(TranscriptEntry(kind: .agent, text: "hello from the agent", turn: 1))
        var seen = false
        for _ in 0..<20 {
            let t = try await c.event("thread")
            if t["entries"]?.arrayValue?.contains(where: { $0["text"]?.stringValue == "hello from the agent" }) == true { seen = true; break }
        }
        #expect(seen)
    }
}
