import Foundation
import Testing
@testable import DashyCore

@MainActor
@Suite struct ProviderRuntimeTests {
    private func fakeRuntime() async -> AgentRuntime {
        let fake = FakeOptionsAdapter()
        fake.run()
        let rt = AgentRuntime(testConnection: Connection(input: fake.agent.toClient.fileHandleForReading,
                                                         output: fake.agent.fromClient.fileHandleForWriting))
        await rt.connectForTests()
        return rt
    }

    @Test func eachProviderGetsItsOwnRuntime() async throws {
        let store = AgentStore(persistence: nil)
        let claude = await fakeRuntime()
        let other = await fakeRuntime()
        store.settings.updateConfig(.opencode) { $0.enabled = true }
        store.useRuntimeForTests(claude)
        store.useRuntimeForTests(other, provider: .opencode)
        #expect(try await store.ensureHost(.claude) === claude)
        #expect(try await store.ensureHost(.opencode) === other)
        #expect(other.provider.id == .opencode && other.provider.features.subagentFallback == false)
        #expect(claude.provider.id == .claude)
    }

    @Test func aProviderThatIsOffCannotStart() async {
        let store = AgentStore(persistence: nil)
        await #expect(throws: ACPError.self) { _ = try await store.ensureHost(.opencode) }
        await #expect(throws: ACPError.self) { _ = try await store.ensureHost("nope") }
    }
}
