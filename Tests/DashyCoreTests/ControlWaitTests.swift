import Foundation
import Testing
@testable import DashyCore

/// `wait` wakes on a state change instead of polling, and dies with its client.
@Suite(.serialized) @MainActor struct ControlWaitTests {
    final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var value: String?
        func set(_ v: String) { lock.withLock { value = v } }
        var get: String? { lock.withLock { value } }
    }

    func needsYou() -> (AgentStore, AgentSession) {
        let store = AgentStore(persistence: nil)
        let s = AgentSession(record: AgentRecord(title: "Asks", cwd: "/tmp/x", projectPath: "/tmp/x"))
        store.load(fixtures: [s])
        s.addFixturePending(.permission(RequestPermissionRequest(
            sessionId: "s", toolCall: ToolCallFields(toolCallId: "t", title: "Run ls"),
            options: [PermissionOption(optionId: "yes", name: "Yes", kind: .allowOnce)])))
        return (store, s)
    }

    @Test func waitWakesOnTheStateChange() async throws {
        let (store, _) = needsYou()
        let h = ControlHandler(store: store)
        // Push the backstop timer out of reach: only the Observation hook can end this wait in time.
        let cap = ControlHandler.changeCap
        ControlHandler.changeCap = 300
        defer { ControlHandler.changeCap = cap }
        let waiter = Task { try await h.handle("wait", ["agent": "asks", "attention": false, "timeout": 0]) }
        try await Task.sleep(for: .milliseconds(50))
        let start = ContinuousClock.now
        _ = try await h.handle("approve", ["agent": "asks"])
        let r = try await waiter.value
        #expect(r["reason"]?.stringValue == "idle")
        #expect(ContinuousClock.now - start < .seconds(60))
    }

    @Test func aCancelledWaitStopsAtOnce() async throws {
        let (store, _) = needsYou()
        let h = ControlHandler(store: store)
        let waiter = Task { try await h.handle("wait", ["agent": "asks", "attention": false, "timeout": 0]) }
        try await Task.sleep(for: .milliseconds(50))
        let start = ContinuousClock.now
        waiter.cancel()
        await #expect(throws: CancellationError.self) { _ = try await waiter.value }
        #expect(ContinuousClock.now - start < .seconds(10))
    }

    @Test func aClosedPeerCancelsItsCommand() async throws {
        let path = "/tmp/dashy-ctl-\(UUID().uuidString.prefix(8)).sock"
        let outcome = Box()
        let server = ControlServer(path: path) { _, _ in
            do {
                try await Task.sleep(for: .seconds(30))
                outcome.set("finished")
            } catch {
                outcome.set("cancelled")
            }
            return [:]
        }
        try server.start()
        defer { server.stop() }

        // A client that sends its request and goes away without reading the reply (a killed `dashy-cli wait`).
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(fd >= 0)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutablePointer(to: &addr.sun_path) {
            $0.withMemoryRebound(to: CChar.self, capacity: 104) { p in
                for (i, b) in Array(path.utf8CString).enumerated() { p[i] = b }
            }
        }
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        try #require(rc == 0)
        let line = Array(#"{"cmd":"wait","args":{}}"#.utf8) + [10]
        _ = line.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(outcome.get == nil)
        close(fd)
        for _ in 0..<200 where outcome.get == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(outcome.get == "cancelled")
    }
}
